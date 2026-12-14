//! OpenCode: a local SQLite database with message rows carrying token usage.

use crate::{json_u64, json_str, Accuracy, ScanContext, UsageAdapter};
use anyhow::Result;
use rusqlite::{Connection, OpenFlags};
use std::path::PathBuf;
use token_usage_core::UsageEvent;

pub struct OpenCodeAdapter;

impl UsageAdapter for OpenCodeAdapter {
    fn id(&self) -> &'static str {
        "opencode"
    }

    fn name(&self) -> &'static str {
        "OpenCode"
    }

    fn accuracy(&self) -> Accuracy {
        Accuracy::Exact
    }

    fn discover(&self) -> Vec<PathBuf> {
        let mut out = Vec::new();
        if let Some(home) = dirs::home_dir() {
            for p in [
                home.join(".local/share/opencode/opencode.db"),
                home.join("Library/Application Support/opencode/opencode.db"),
                home.join("AppData/Roaming/opencode/opencode.db"),
            ] {
                if p.exists() {
                    out.push(p);
                }
            }
            if let Some(data) = dirs::data_dir() {
                let p = data.join("opencode/opencode.db");
                if p.exists() && !out.contains(&p) {
                    out.push(p);
                }
            }
        }
        out
    }

    fn scan(&self, ctx: &mut ScanContext) -> Result<Vec<UsageEvent>> {
        let mut out = Vec::new();
        for db in ctx.paths {
            match scan_db(db, ctx.since_ms) {
                Ok(mut events) => out.append(&mut events),
                Err(err) => eprintln!("opencode: {}: {err}", db.display()),
            }
        }
        Ok(out)
    }
}

fn table_exists(conn: &Connection, name: &str) -> bool {
    conn.query_row(
        "SELECT count(*) FROM sqlite_master WHERE type='table' AND name=?1",
        [name],
        |r| r.get::<_, i64>(0),
    )
    .map(|n| n > 0)
    .unwrap_or(false)
}

fn scan_db(db: &PathBuf, since_ms: Option<i64>) -> Result<Vec<UsageEvent>> {
    let conn = Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY)?;

    // Older releases used `message`; current ones use `session_message`.
    let mut selects = Vec::new();
    if table_exists(&conn, "message") {
        selects.push(
            r#"SELECT 'msg:'||id AS id,
                coalesce(json_extract(data,'$.providerID'),'') provider,
                coalesce(json_extract(data,'$.modelID'),'') model,
                time_created,
                coalesce(json_extract(data,'$.tokens.input'),0) input,
                coalesce(json_extract(data,'$.tokens.output'),0) output,
                coalesce(json_extract(data,'$.tokens.reasoning'),0) reasoning,
                coalesce(json_extract(data,'$.tokens.cache.read'),0) cache_read,
                coalesce(json_extract(data,'$.tokens.cache.write'),0) cache_write,
                coalesce(json_extract(data,'$.cost'),0) cost
              FROM message WHERE data LIKE '%"tokens"%'"#,
        );
    }
    if table_exists(&conn, "session_message") {
        selects.push(
            r#"SELECT 'sm:'||id,
                coalesce(json_extract(data,'$.model.providerID'),''),
                coalesce(json_extract(data,'$.model.id'),''),
                time_created,
                coalesce(json_extract(data,'$.tokens.input'),0),
                coalesce(json_extract(data,'$.tokens.output'),0),
                coalesce(json_extract(data,'$.tokens.reasoning'),0),
                coalesce(json_extract(data,'$.tokens.cache.read'),0),
                coalesce(json_extract(data,'$.tokens.cache.write'),0),
                coalesce(json_extract(data,'$.cost'),0)
              FROM session_message WHERE data LIKE '%"tokens"%'"#,
        );
    }
    if selects.is_empty() {
        return Ok(Vec::new());
    }

    let sql = format!(
        "SELECT * FROM ({}) WHERE (?1 IS NULL OR time_created >= ?1)",
        selects.join(" UNION ALL ")
    );
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query([since_ms])?;
    let mut out = Vec::new();
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        let provider: String = row.get(1)?;
        let model: String = row.get(2)?;
        let ts: i64 = row.get(3)?;
        let input: i64 = row.get(4)?;
        let output: i64 = row.get(5)?;
        let reasoning: i64 = row.get(6)?;
        let cache_read: i64 = row.get(7)?;
        let cache_write: i64 = row.get(8)?;
        let cost: f64 = row.get(9)?;
        out.push(UsageEvent {
            tool: "opencode".into(),
            provider: if provider.is_empty() { "unknown".into() } else { provider },
            model: if model.is_empty() { "unknown".into() } else { model },
            session_id: None,
            timestamp_ms: ts,
            input: input.max(0) as u64,
            output: output.max(0) as u64,
            reasoning: reasoning.max(0) as u64,
            cache_read: cache_read.max(0) as u64,
            cache_write: cache_write.max(0) as u64,
            cost_usd: (cost > 0.0).then_some(cost),
            source_key: format!("opencode:{id}"),
        });
    }
    Ok(out)
}

/// Kept for callers that only have a raw JSON message.
#[allow(dead_code)]
fn provider_and_model(value: &serde_json::Value) -> (String, String) {
    (
        json_str(value, "providerID").unwrap_or_else(|| "unknown".into()),
        json_str(value, "modelID").unwrap_or_else(|| "unknown".into()),
    )
}

#[allow(dead_code)]
fn input_tokens(value: &serde_json::Value) -> u64 {
    json_u64(value, "tokens.input")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_both_tables_and_respects_since() {
        let dir = std::env::temp_dir().join(format!("token-usage-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("opencode.db");
        {
            let conn = Connection::open(&db).unwrap();
            conn.execute_batch(
                "CREATE TABLE message (id text primary key, time_created integer, data text);
                 CREATE TABLE session_message (id text primary key, time_created integer, data text);",
            )
            .unwrap();
            conn.execute(
                "INSERT INTO message VALUES ('m1', 1000, ?1)",
                [r#"{"providerID":"oxy","modelID":"Kimi-K3-Pro","tokens":{"input":10,"output":5,"reasoning":2},"cost":0.01}"#],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO session_message VALUES ('s1', 2000, ?1)",
                [r#"{"model":{"providerID":"fm","id":"gpt-6-luna"},"tokens":{"input":20,"output":7},"cost":0}"#],
            )
            .unwrap();
        }
        let all = scan_db(&db, None).unwrap();
        assert_eq!(all.len(), 2);
        assert_eq!(all.iter().map(|e| e.total()).sum::<u64>(), 44);
        let recent = scan_db(&db, Some(1500)).unwrap();
        assert_eq!(recent.len(), 1);
        assert_eq!(recent[0].provider, "fm");
        std::fs::remove_dir_all(&dir).ok();
    }
}
