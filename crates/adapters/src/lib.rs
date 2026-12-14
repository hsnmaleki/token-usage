//! Local-log adapters. Each tool keeps its history in a different place; an
//! adapter knows where and how to read it. No network access, no shell hooks.

use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use token_usage_core::{UsageEvent, SCHEMA_VERSION};

pub mod claude_code;
pub mod codex;
pub mod opencode;

/// How much we trust the numbers coming from a tool's local data.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Accuracy {
    /// Token counts are stored verbatim by the tool.
    Exact,
    /// Derived from logs or prices; good enough for trends, not billing.
    Estimated,
    /// The tool does not persist token counts locally.
    Unavailable,
}

impl Accuracy {
    pub fn label(self) -> &'static str {
        match self {
            Accuracy::Exact => "exact",
            Accuracy::Estimated => "estimated",
            Accuracy::Unavailable => "unavailable",
        }
    }
}

/// Per-run state shared with adapters.
pub struct ScanContext<'a> {
    pub paths: &'a [PathBuf],
    pub since_ms: Option<i64>,
    pub cache: &'a mut ScanCache,
}

pub trait UsageAdapter: Send + Sync {
    fn id(&self) -> &'static str;
    fn name(&self) -> &'static str;
    fn accuracy(&self) -> Accuracy;
    /// Existing data sources for this tool on this machine.
    fn discover(&self) -> Vec<PathBuf>;
    fn scan(&self, ctx: &mut ScanContext) -> Result<Vec<UsageEvent>>;
}

/// Every adapter compiled into this build.
pub fn all_adapters() -> Vec<Box<dyn UsageAdapter>> {
    vec![
        Box::new(opencode::OpenCodeAdapter),
        Box::new(claude_code::ClaudeCodeAdapter),
        Box::new(codex::CodexAdapter),
    ]
}

// MARK: - Incremental scan cache

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CachedFile {
    pub size: u64,
    pub mtime_ms: i64,
    pub events: Vec<UsageEvent>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScanCache {
    pub schema_version: u32,
    pub files: BTreeMap<String, CachedFile>,
}

impl Default for ScanCache {
    fn default() -> Self {
        Self { schema_version: SCHEMA_VERSION, files: BTreeMap::new() }
    }
}

impl ScanCache {
    pub fn load(path: &Path) -> Self {
        std::fs::read(path)
            .ok()
            .and_then(|d| serde_json::from_slice::<ScanCache>(&d).ok())
            .filter(|c| c.schema_version == SCHEMA_VERSION)
            .unwrap_or_default()
    }

    pub fn save(&self, path: &Path) {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if let Ok(data) = serde_json::to_vec(self) {
            let _ = std::fs::write(path, data);
        }
    }

    /// Drop entries whose source file no longer exists.
    pub fn prune(&mut self) {
        self.files.retain(|k, _| Path::new(k).exists());
    }
}

pub(crate) fn file_stamp(path: &Path) -> Option<(u64, i64)> {
    let meta = std::fs::metadata(path).ok()?;
    let mtime = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    Some((meta.len(), mtime))
}

/// Read a JSONL file, reusing cached events when size and mtime are unchanged.
pub fn scan_jsonl_cached<F>(path: &Path, cache: &mut ScanCache, mut parse: F) -> Vec<UsageEvent>
where
    F: FnMut(&str, usize) -> Option<UsageEvent>,
{
    let Some((size, mtime)) = file_stamp(path) else { return Vec::new() };
    let key = path.to_string_lossy().to_string();
    if let Some(c) = cache.files.get(&key) {
        if c.size == size && c.mtime_ms == mtime {
            return c.events.clone();
        }
    }
    let mut events = Vec::new();
    if let Ok(file) = std::fs::File::open(path) {
        use std::io::{BufRead, BufReader};
        for (idx, line) in BufReader::new(file).lines().enumerate() {
            if let Ok(line) = line {
                if let Some(e) = parse(&line, idx) {
                    events.push(e);
                }
            }
        }
    }
    cache
        .files
        .insert(key, CachedFile { size, mtime_ms: mtime, events: events.clone() });
    events
}

/// Recursively collect files with one of `extensions` under `root`.
pub fn files_with_ext(root: &Path, extensions: &[&str]) -> Vec<PathBuf> {
    if !root.exists() {
        return Vec::new();
    }
    walkdir::WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_file())
        .map(|e| e.into_path())
        .filter(|p| {
            p.extension()
                .and_then(|x| x.to_str())
                .map(|x| extensions.iter().any(|want| want.eq_ignore_ascii_case(x)))
                .unwrap_or(false)
        })
        .collect()
}

pub(crate) fn rfc3339_to_ms(ts: &str) -> Option<i64> {
    chrono::DateTime::parse_from_rfc3339(ts)
        .ok()
        .map(|d| d.timestamp_millis())
}

pub(crate) fn json_u64(v: &serde_json::Value, path: &str) -> u64 {
    path.split('.')
        .try_fold(v, |acc, part| acc.get(part))
        .and_then(serde_json::Value::as_u64)
        .unwrap_or(0)
}

pub(crate) fn json_str(v: &serde_json::Value, path: &str) -> Option<String> {
    path.split('.')
        .try_fold(v, |acc, part| acc.get(part))
        .and_then(serde_json::Value::as_str)
        .map(str::to_owned)
}
