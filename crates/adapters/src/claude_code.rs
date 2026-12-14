//! Claude Code: one JSONL transcript per session under `~/.claude/projects`.

use crate::{files_with_ext, rfc3339_to_ms, scan_jsonl_cached, Accuracy, ScanContext, UsageAdapter};
use anyhow::Result;
use std::collections::HashSet;
use std::path::PathBuf;
use token_usage_core::UsageEvent;

pub struct ClaudeCodeAdapter;

impl UsageAdapter for ClaudeCodeAdapter {
    fn id(&self) -> &'static str {
        "claude-code"
    }

    fn name(&self) -> &'static str {
        "Claude Code"
    }

    fn accuracy(&self) -> Accuracy {
        Accuracy::Exact
    }

    fn discover(&self) -> Vec<PathBuf> {
        dirs::home_dir()
            .map(|h| h.join(".claude/projects"))
            .filter(|p| p.exists())
            .into_iter()
            .collect()
    }

    fn scan(&self, ctx: &mut ScanContext) -> Result<Vec<UsageEvent>> {
        let mut out = Vec::new();
        for root in ctx.paths {
            for file in files_with_ext(root, &["jsonl"]) {
                let fallback_ts = std::fs::metadata(&file)
                    .ok()
                    .and_then(|m| m.modified().ok())
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_millis() as i64)
                    .unwrap_or(0);
                let mut seen_ids: HashSet<String> = HashSet::new();
                let session = file
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or("session")
                    .to_owned();

                let mut events = scan_jsonl_cached(&file, ctx.cache, |line, idx| {
                    let value: serde_json::Value = serde_json::from_str(line).ok()?;
                    if value.get("type").and_then(|t| t.as_str()) != Some("assistant") {
                        return None;
                    }
                    let message = value.get("message")?;
                    let usage = message.get("usage")?;
                    if !usage.is_object() {
                        return None;
                    }
                    let id = message
                        .get("id")
                        .and_then(|v| v.as_str())
                        .map(str::to_owned)
                        .unwrap_or_else(|| format!("line{idx}"));
                    if !seen_ids.insert(id.clone()) {
                        return None;
                    }
                    let model = message
                        .get("model")
                        .and_then(|v| v.as_str())
                        .unwrap_or("unknown")
                        .to_owned();
                    let ts = value
                        .get("timestamp")
                        .and_then(|v| v.as_str())
                        .and_then(rfc3339_to_ms)
                        .unwrap_or(fallback_ts);
                    Some(UsageEvent {
                        tool: "claude-code".into(),
                        provider: provider_for(&model),
                        model,
                        session_id: Some(session.clone()),
                        timestamp_ms: ts,
                        input: u64_of(usage, "input_tokens"),
                        output: u64_of(usage, "output_tokens"),
                        // Anthropic reports reasoning inside output already.
                        reasoning: 0,
                        cache_read: u64_of(usage, "cache_read_input_tokens"),
                        cache_write: u64_of(usage, "cache_creation_input_tokens"),
                        cost_usd: value
                            .get("costUSD")
                            .and_then(|v| v.as_f64())
                            .or_else(|| message.get("cost").and_then(|v| v.as_f64())),
                        source_key: format!("claude:{}:{id}", file.display()),
                    })
                });
                events.retain(|e| ctx.since_ms.map_or(true, |s| e.timestamp_ms >= s));
                out.append(&mut events);
            }
        }
        Ok(out)
    }
}

fn u64_of(value: &serde_json::Value, key: &str) -> u64 {
    value.get(key).and_then(|v| v.as_u64()).unwrap_or(0)
}

fn provider_for(model: &str) -> String {
    let m = model.to_ascii_lowercase();
    if m.contains("gpt") || m.contains("o1") || m.contains("o3") || m.contains("codex") {
        "openai".into()
    } else if m.contains("gemini") {
        "google".into()
    } else {
        "anthropic".into()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ScanCache;

    #[test]
    fn reads_fixture_and_dedupes() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/claude/projects");
        let mut cache = ScanCache::default();
        let mut ctx = ScanContext { paths: &[root], since_ms: None, cache: &mut cache };
        let events = ClaudeCodeAdapter.scan(&mut ctx).unwrap();
        assert_eq!(events.len(), 2);
        assert_eq!(events.iter().map(|e| e.total()).sum::<u64>(), 350);
        assert_eq!(events.iter().map(|e| e.cache_read).sum::<u64>(), 1000);
        // second run hits the cache
        let again = ClaudeCodeAdapter
            .scan(&mut ScanContext { paths: &[std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/claude/projects")], since_ms: None, cache: &mut cache })
            .unwrap();
        assert_eq!(again.len(), 2);
    }
}
