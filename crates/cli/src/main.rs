//! `token-usage` CLI: diagnose discovery and print usage without the desktop UI.

use anyhow::Result;
use std::path::PathBuf;
use token_usage_adapters::{all_adapters, ScanCache, ScanContext};
use token_usage_core::{format_tokens, summarize_by_provider, summarize_by_tool, today_total, UsageEvent};

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let cmd = args.first().map(String::as_str).unwrap_or("scan");
    match cmd {
        "doctor" => doctor(),
        "scan" => scan(&args[1..]),
        "today" => today(),
        "-h" | "--help" | "help" => {
            help();
            Ok(())
        }
        other => {
            eprintln!("unknown command: {other}\n");
            help();
            std::process::exit(2);
        }
    }
}

fn help() {
    println!(
        "token-usage {}\n\n\
         USAGE:\n  token-usage doctor          show discovered tools and paths\n  \
         token-usage scan [--json] [--since 7d|30d|today]   scan local logs\n  \
         token-usage today          today's total tokens\n",
        env!("CARGO_PKG_VERSION")
    );
}

fn cache_path() -> PathBuf {
    dirs::cache_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join("token-usage/scan_cache.json")
}

fn since_from_arg(arg: Option<&str>) -> Option<i64> {
    use chrono::{Local, TimeZone};
    let now = Local::now();
    match arg? {
        "today" => Some(
            now.date_naive()
                .and_hms_opt(0, 0, 0)
                .and_then(|d| Local.from_local_datetime(&d).single())
                .map(|d| d.timestamp_millis())
                .unwrap_or(0),
        ),
        d if d.ends_with('d') => {
            let days: i64 = d.trim_end_matches('d').parse().ok()?;
            Some((now - chrono::Duration::days(days)).timestamp_millis())
        }
        _ => None,
    }
}

fn collect(since_ms: Option<i64>) -> Result<Vec<UsageEvent>> {
    let mut cache = ScanCache::load(&cache_path());
    let adapters = all_adapters();
    let mut events = Vec::new();
    for adapter in &adapters {
        let paths = adapter.discover();
        if paths.is_empty() {
            continue;
        }
        let mut ctx = ScanContext { paths: &paths, since_ms, cache: &mut cache };
        match adapter.scan(&mut ctx) {
            Ok(mut found) => events.append(&mut found),
            Err(err) => eprintln!("{}: {err}", adapter.name()),
        }
    }
    cache.prune();
    cache.save(&cache_path());
    Ok(events)
}

fn doctor() -> Result<()> {
    for adapter in all_adapters() {
        let paths = adapter.discover();
        let state = if paths.is_empty() { "not found" } else { "found" };
        println!(
            "{:<12} {:<14} {:<11} {}",
            adapter.id(),
            adapter.name(),
            adapter.accuracy().label(),
            state
        );
        for p in &paths {
            println!("             {}", p.display());
        }
    }
    Ok(())
}

fn scan(args: &[String]) -> Result<()> {
    let json = args.iter().any(|a| a == "--json");
    let since = args
        .iter()
        .position(|a| a == "--since")
        .and_then(|i| args.get(i + 1))
        .map(String::as_str);
    let events = collect(since_from_arg(since))?;
    let by_tool = summarize_by_tool(&events);
    if json {
        println!("{}", serde_json::to_string_pretty(&by_tool)?);
        return Ok(());
    }
    if by_tool.is_empty() {
        println!("no usage data found. run `token-usage doctor` to see what is detected.");
        return Ok(());
    }
    println!("{:<14} {:>12} {:>10} {:>10} {:>8}", "TOOL", "TOTAL", "INPUT", "OUTPUT", "EVENTS");
    let mut grand = 0u64;
    for s in &by_tool {
        grand += s.total;
        println!(
            "{:<14} {:>12} {:>10} {:>10} {:>8}",
            s.key,
            format_tokens(s.total),
            format_tokens(s.input),
            format_tokens(s.output),
            s.events
        );
    }
    println!("{:<14} {:>12}", "ALL", format_tokens(grand));
    for p in summarize_by_provider(&events).iter().take(12) {
        println!("  {:<28} {:>10}", p.key, format_tokens(p.total));
    }
    Ok(())
}

fn today() -> Result<()> {
    let events = collect(None)?;
    let now = chrono::Local::now().timestamp_millis();
    println!("{}", format_tokens(today_total(&events, now)));
    Ok(())
}
