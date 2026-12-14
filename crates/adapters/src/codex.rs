//! Codex CLI: rollout JSONL files under `~/.codex/sessions`.
//!
//! Each rollout has `token_count` events whose `total_token_usage` is
//! cumulative for the session, so we keep only the last one per file.

use crate::{
    file_stamp, files_with_ext, json_u64, json_str, rfc3339_to_ms, Accuracy, CachedFile,
    ScanContext, UsageAdapter,
};
use anyhow::Result;
use std::path::{Path, PathBuf};
use token_usage_core::UsageEvent;

pub struct CodexAdapter;

impl UsageAdapter for CodexAdapter {
    fn id(&self) -> &'static str {
        "codex"
    }

    fn name(&self) -> &'static str {
        "Codex CLI"
    }

    fn accuracy(&self) -> Accuracy {
        Accuracy::Exact
    }

    fn discover(&self) -> Vec<PathBuf> {
        dirs::home_dir()
            .map(|h| h.join(".codex/sessions"))
            .filter(|p| p.exists())
            .into_iter()
            .collect()
    }

    fn scan(&self, ctx: &mut ScanContext) -> Result<Vec<UsageEvent>> {
        let mut out = Vec::new();
        for root in ctx.paths {
            for file in files_with_ext(root, &["jsonl"]) {
                for event in scan_file(&file, ctx.cache) {
                    if ctx.since_ms.map_or(true, |s| event.timestamp_ms >= s) {
                        out.push(event);
                    }
                }
            }
        }
        Ok(out)
    }
}

fn scan_file(path: &Path, cache: &mut crate::ScanCache) -> Vec<UsageEvent> {
    let Some((size, mtime)) = file_stamp(path) else { return Vec::new() };
    let key = path.to_string_lossy().to_string();
    if let Some(c) = cache.files.get(&key) {
        if c.size == size && c.mtime_ms == mtime {
            return c.events.clone();
        }
    }
    let events = parse_file(path);
    cache
        .files
        .insert(key, CachedFile { size, mtime_ms: mtime, events: events.clone() });
    events
}

fn parse_file(path: &Path) -> Vec<UsageEvent> {
    use std::io::{BufRead, BufReader};

    let Ok(file) = std::fs::File::open(path) else { return Vec::new() };
    let fallback_ts = std::fs::metadata(path)
        .ok()
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let mut total: Option<serde_json::Value> = None;
    let mut last_ts = 0i64;
    let mut model = "unknown".to_string();
    let mut provider = "openai".to_string();

    for line in BufReader::new(file).lines().map_while(std::result::Result::ok) {
        let Ok(value) = serde_json::from_str::<serde_json::Value>(&line) else { continue };
        let ts = value
            .get("timestamp")
            .and_then(|v| v.as_str())
            .and_then(rfc3339_to_ms)
            .unwrap_or(fallback_ts);
        match value.get("type").and_then(|v| v.as_str()) {
            Some("session_meta") => {
                if let Some(m) = json_str(&value, "payload.model") {
                    model = m;
                }
                if let Some(p) = json_str(&value, "payload.model_provider") {
                    provider = p;
                }
            }
            Some("turn_context") => {
                if let Some(m) = json_str(&value, "payload.model") {
                    model = m;
                }
            }
            Some("event_msg") => {
                if json_str(&value, "payload.type").as_deref() == Some("token_count") {
                    last_ts = ts;
                    if value.pointer("/payload/info/total_token_usage").is_some() {
                        total = value.pointer("/payload/info/total_token_usage").cloned();
                    } else if value.pointer("/payload/total_token_usage").is_some() {
                        total = value.pointer("/payload/total_token_usage").cloned();
                    }
                }
            }
            _ => {}
        }
    }

    let Some(total) = total else { return Vec::new() };
    vec![UsageEvent {
        tool: "codex".into(),
        provider,
        model,
        session_id: path.file_stem().and_then(|s| s.to_str()).map(str::to_owned),
        timestamp_ms: if last_ts > 0 { last_ts } else { fallback_ts },
        input: json_u64(&total, "input_tokens"),
        output: json_u64(&total, "output_tokens"),
        // reasoning_output_tokens is a subset of output_tokens.
        reasoning: 0,
        cache_read: json_u64(&total, "cached_input_tokens"),
        cache_write: 0,
        cost_usd: None,
        source_key: format!("codex:{}", path.display()),
    }]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ScanCache;

    #[test]
    fn keeps_last_cumulative_total() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/codex/sessions");
        let mut cache = ScanCache::default();
        let mut ctx = ScanContext { paths: &[root], since_ms: None, cache: &mut cache };
        let events = CodexAdapter.scan(&mut ctx).unwrap();
        assert_eq!(events.len(), 1);
        let e = &events[0];
        assert_eq!((e.input, e.output, e.cache_read), (300, 50, 120));
        assert_eq!(e.total(), 350);
        assert_eq!(e.model, "gpt-6-codex");
    }
}
