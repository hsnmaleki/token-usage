//! Shared data model for Token Usage.
//!
//! Every adapter (OpenCode, Claude Code, Codex, Cursor, ...) turns its own local
//! log format into [`UsageEvent`]s. Everything above that is format-agnostic.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Bump when the event shape changes in a way that invalidates cached scans.
pub const SCHEMA_VERSION: u32 = 1;

/// One billable model interaction, normalised across tools.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UsageEvent {
    /// Adapter id, e.g. `opencode`, `claude-code`, `codex`.
    pub tool: String,
    /// Provider id, e.g. `anthropic`, `openai`, `oxy`, `fm`.
    pub provider: String,
    pub model: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    /// Unix epoch milliseconds.
    pub timestamp_ms: i64,
    #[serde(default)]
    pub input: u64,
    #[serde(default)]
    pub output: u64,
    /// Reasoning tokens. Adapters whose API already counts reasoning inside
    /// `output` must leave this at 0 to avoid double counting.
    #[serde(default)]
    pub reasoning: u64,
    #[serde(default)]
    pub cache_read: u64,
    #[serde(default)]
    pub cache_write: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cost_usd: Option<f64>,
    /// Stable identity of the source record. Repeated scans of the same
    /// record must produce the same key so it can be deduplicated.
    pub source_key: String,
}

impl UsageEvent {
    /// Billable tokens: cache reads/writes are reported separately, not added.
    pub fn total(&self) -> u64 {
        self.input + self.output + self.reasoning
    }
}

/// Aggregated numbers for one group (tool, provider or model).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct UsageSummary {
    pub key: String,
    pub events: u64,
    pub input: u64,
    pub output: u64,
    pub reasoning: u64,
    pub cache_read: u64,
    pub cache_write: u64,
    pub total: u64,
    pub cost_usd: f64,
}

impl UsageSummary {
    fn add(&mut self, e: &UsageEvent) {
        self.events += 1;
        self.input += e.input;
        self.output += e.output;
        self.reasoning += e.reasoning;
        self.cache_read += e.cache_read;
        self.cache_write += e.cache_write;
        self.total += e.total();
        self.cost_usd += e.cost_usd.unwrap_or(0.0);
    }
}

fn summarize_by(events: &[UsageEvent], key: impl Fn(&UsageEvent) -> String) -> Vec<UsageSummary> {
    let mut map: BTreeMap<String, UsageSummary> = BTreeMap::new();
    for e in events {
        let k = key(e);
        map.entry(k.clone())
            .or_insert_with(|| UsageSummary { key: k, ..Default::default() })
            .add(e);
    }
    let mut out: Vec<_> = map.into_values().collect();
    out.sort_by(|a, b| b.total.cmp(&a.total).then_with(|| a.key.cmp(&b.key)));
    out
}

pub fn summarize_by_tool(events: &[UsageEvent]) -> Vec<UsageSummary> {
    summarize_by(events, |e| e.tool.clone())
}

pub fn summarize_by_provider(events: &[UsageEvent]) -> Vec<UsageSummary> {
    summarize_by(events, |e| format!("{}/{}", e.tool, e.provider))
}

pub fn summarize_by_model(events: &[UsageEvent]) -> Vec<UsageSummary> {
    summarize_by(events, |e| format!("{}/{}/{}", e.tool, e.provider, e.model))
}

/// Local-midnight start of the day containing `ts_ms`.
pub fn day_start_ms(ts_ms: i64) -> i64 {
    use chrono::{Local, TimeZone};
    let Some(dt) = Local.timestamp_millis_opt(ts_ms).single() else {
        return ts_ms - ts_ms.rem_euclid(86_400_000);
    };
    let start = dt.date_naive().and_hms_opt(0, 0, 0).expect("valid midnight");
    Local
        .from_local_datetime(&start)
        .single()
        .map(|d| d.timestamp_millis())
        .unwrap_or(ts_ms)
}

pub fn total_between(events: &[UsageEvent], from_ms: i64, to_ms: i64) -> u64 {
    events
        .iter()
        .filter(|e| e.timestamp_ms >= from_ms && e.timestamp_ms < to_ms)
        .map(UsageEvent::total)
        .sum()
}

pub fn today_total(events: &[UsageEvent], now_ms: i64) -> u64 {
    let start = day_start_ms(now_ms);
    total_between(events, start, start + 86_400_000)
}

/// Daily buckets for the last `days` days ending today, oldest first.
pub fn daily_totals(events: &[UsageEvent], now_ms: i64, days: usize) -> Vec<(i64, u64)> {
    let today = day_start_ms(now_ms);
    (0..days)
        .rev()
        .map(|ago| {
            let start = today - (ago as i64) * 86_400_000;
            (start, total_between(events, start, start + 86_400_000))
        })
        .collect()
}

/// Rough list-price estimate, USD. Unknown models return `None` so the UI can
/// show "unavailable" instead of a made-up number.
pub fn estimate_cost(model: &str, input: u64, output: u64) -> Option<f64> {
    let m = model.to_ascii_lowercase();
    // (input, output) USD per 1M tokens.
    let (i, o) = if m.contains("opus") {
        (15.0, 75.0)
    } else if m.contains("sonnet") {
        (3.0, 15.0)
    } else if m.contains("haiku") {
        (0.8, 4.0)
    } else if m.contains("gpt-5") || m.contains("gpt-6") {
        (1.25, 10.0)
    } else if m.contains("gemini") {
        (1.25, 5.0)
    } else {
        return None;
    };
    Some((input as f64 * i + output as f64 * o) / 1_000_000.0)
}

/// Compact token count: `950`, `1.4K`, `2.3M`, `1.1B`.
pub fn format_tokens(n: u64) -> String {
    let f = n as f64;
    if n >= 1_000_000_000 {
        format!("{:.1}B", f / 1_000_000_000.0)
    } else if n >= 1_000_000 {
        format!("{:.1}M", f / 1_000_000.0)
    } else if n >= 1_000 {
        format!("{:.1}K", f / 1_000.0)
    } else {
        n.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ev(tool: &str, model: &str, ts: i64, input: u64, output: u64, reasoning: u64) -> UsageEvent {
        UsageEvent {
            tool: tool.into(),
            provider: "p".into(),
            model: model.into(),
            session_id: None,
            timestamp_ms: ts,
            input,
            output,
            reasoning,
            cache_read: 0,
            cache_write: 0,
            cost_usd: None,
            source_key: format!("{tool}:{model}:{ts}"),
        }
    }

    #[test]
    fn total_excludes_cache() {
        let mut e = ev("t", "m", 0, 10, 5, 2);
        e.cache_read = 1000;
        e.cache_write = 500;
        assert_eq!(e.total(), 17);
    }

    #[test]
    fn summary_sums_and_sorts() {
        let events = vec![
            ev("a", "m1", 1, 10, 1, 0),
            ev("a", "m2", 2, 20, 2, 0),
            ev("b", "m1", 3, 5, 0, 0),
        ];
        let s = summarize_by_tool(&events);
        assert_eq!(s.len(), 2);
        assert_eq!(s[0].key, "a");
        assert_eq!(s[0].total, 33);
        assert_eq!(s[0].events, 2);
        assert_eq!(s[1].key, "b");
        assert_eq!(s[1].total, 5);
    }

    #[test]
    fn today_and_daily_buckets() {
        let now = chrono::Local::now().timestamp_millis();
        let start = day_start_ms(now);
        let events = vec![
            ev("t", "m", start + 1000, 10, 0, 0),
            ev("t", "m", start - 1000, 99, 0, 0),
        ];
        assert_eq!(today_total(&events, now), 10);
        let days = daily_totals(&events, now, 2);
        assert_eq!(days.len(), 2);
        assert_eq!(days[1].1, 10);
        assert_eq!(days[0].1, 99);
    }

    #[test]
    fn formats() {
        assert_eq!(format_tokens(950), "950");
        assert_eq!(format_tokens(1_400), "1.4K");
        assert_eq!(format_tokens(2_300_000), "2.3M");
    }

    #[test]
    fn cost_is_optional() {
        assert!(estimate_cost("totally-unknown", 1, 1).is_none());
        assert!(estimate_cost("claude-opus-5", 1_000_000, 0).unwrap() > 0.0);
    }
}
