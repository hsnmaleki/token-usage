//! Token Usage desktop app.
//!
//! The Rust backend scans local logs of coding tools via `token-usage-adapters`
//! and exposes aggregated summaries to the frontend. Nothing leaves the machine.

use std::path::PathBuf;
use std::sync::Mutex;
use serde::Serialize;
use tauri::{
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    Manager, State,
};
use token_usage_adapters::{all_adapters, ScanCache, ScanContext};
use token_usage_core::{
    daily_totals, summarize_by_model, summarize_by_provider, summarize_by_tool,
    today_total, UsageSummary,
};

struct AppState {
    cache: Mutex<ScanCache>,
}

#[derive(Serialize)]
struct ToolInfo {
    id: String,
    name: String,
    accuracy: String,
    found: bool,
    paths: Vec<String>,
}

#[derive(Serialize)]
struct Dashboard {
    today: u64,
    range_total: u64,
    tools: Vec<UsageSummary>,
    providers: Vec<UsageSummary>,
    models: Vec<UsageSummary>,
    daily: Vec<(i64, u64)>,
    detected: Vec<ToolInfo>,
    scanned_at_ms: i64,
}

fn cache_path() -> PathBuf {
    dirs::cache_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join("token-usage/scan_cache.json")
}

fn range_since_ms(range: &str, now_ms: i64) -> Option<i64> {
    match range {
        "all" => None,
        "today" => Some(token_usage_core::day_start_ms(now_ms)),
        "30d" => Some(now_ms - 30 * 86_400_000),
        _ => Some(now_ms - 7 * 86_400_000), // "7d" default
    }
}

fn collect(cache: &mut ScanCache, since: Option<i64>) -> (Vec<token_usage_core::UsageEvent>, Vec<ToolInfo>) {
    let adapters = all_adapters();
    let mut detected = Vec::new();
    let mut events = Vec::new();
    for adapter in &adapters {
        let paths = adapter.discover();
        detected.push(ToolInfo {
            id: adapter.id().to_string(),
            name: adapter.name().to_string(),
            accuracy: adapter.accuracy().label().to_string(),
            found: !paths.is_empty(),
            paths: paths.iter().map(|p| p.display().to_string()).collect(),
        });
        if paths.is_empty() {
            continue;
        }
        let mut ctx = ScanContext {
            paths: &paths,
            since_ms: since,
            cache,
        };
        match adapter.scan(&mut ctx) {
            Ok(mut found) => events.append(&mut found),
            Err(e) => eprintln!("{}: {e}", adapter.name()),
        }
    }
    (events, detected)
}

#[tauri::command]
fn dashboard(range: String, state: State<'_, AppState>) -> Result<Dashboard, String> {
    let now_ms = chrono::Local::now().timestamp_millis();
    let since = range_since_ms(&range, now_ms);
    let mut cache = state.cache.lock().map_err(|e| e.to_string())?;
    let (events, detected) = collect(&mut cache, since);
    cache.prune();
    cache.save(&cache_path());

    let tools = summarize_by_tool(&events);
    let range_total: u64 = tools.iter().map(|t| t.total).sum();
    Ok(Dashboard {
        today: today_total(&events, now_ms),
        range_total,
        tools,
        providers: summarize_by_provider(&events),
        models: summarize_by_model(&events),
        daily: daily_totals(&events, now_ms, 14),
        detected,
        scanned_at_ms: now_ms,
    })
}

#[tauri::command]
fn doctor(state: State<'_, AppState>) -> Result<Vec<ToolInfo>, String> {
    let _ = state;
    Ok(all_adapters()
        .iter()
        .map(|a| {
            let paths = a.discover();
            ToolInfo {
                id: a.id().to_string(),
                name: a.name().to_string(),
                accuracy: a.accuracy().label().to_string(),
                found: !paths.is_empty(),
                paths: paths.iter().map(|p| p.display().to_string()).collect(),
            }
        })
        .collect())
}

pub fn run() {
    let cache = ScanCache::load(&cache_path());
    tauri::Builder::default()
        .manage(AppState {
            cache: Mutex::new(cache),
        })
        .invoke_handler(tauri::generate_handler![dashboard, doctor])
        .setup(|app| {
            let show = MenuItem::with_id(app, "show", "Open Dashboard", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit Token Usage", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&show, &quit])?;
            let _tray = TrayIconBuilder::with_id("main-tray")
                .tooltip("Token Usage")
                .menu(&menu)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "quit" => app.exit(0),
                    "show" => {
                        if let Some(win) = app.get_webview_window("main") {
                            let _ = win.show();
                            let _ = win.set_focus();
                        }
                    }
                    _ => {}
                })
                .build(app)?;
            if let Some(win) = app.get_webview_window("main") {
                let _ = win.show();
            }
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("error while running token-usage");
}
