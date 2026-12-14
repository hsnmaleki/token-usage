<div align="center">

# Token Usage

**Local token usage across all your AI coding tools — in one tiny tray app.**

![license](https://img.shields.io/badge/license-MIT-blue)
![platforms](https://img.shields.io/badge/macOS%20%7C%20Windows-supported-green)
![privacy](https://img.shields.io/badge/100%25-local%20%2F%20offline-brightgreen)

Reads only local logs already on your machine. No network. No chat content.
No account. No telemetry.

</div>

---

## What it does

Token Usage shows how many tokens your coding tools have used — **per tool, per provider, per model** — with today / 7d / 30d / all ranges and a 14-day chart.

| Tool | Where data is read | Accuracy |
|------|-------------------|----------|
| **OpenCode** | `~/.local/share/opencode/opencode.db` (SQLite) | exact |
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | exact |
| **Codex CLI** | `~/.codex/sessions/**/rollout-*.jsonl` (cumulative totals) | exact |

Accuracy is labelled honestly in the app (`exact` / `estimated` / `unavailable`).
Tools that do not persist token counts locally are never shown with made-up numbers.

### Privacy

- Only **token counts, model names and timestamps** are read — never message text.
- Scans are cached locally (`scan_cache.json`) for speed; delete it any time.
- The app makes **zero network requests**.

## Install (one line)

**macOS**

```bash
curl -fsSL https://raw.githubusercontent.com/hsnmaleki/token-usage/main/scripts/install.sh | sh
```

**Windows (PowerShell)**

```powershell
irm https://raw.githubusercontent.com/hsnmaleki/token-usage/main/scripts/install.ps1 | iex
```

Or download the installer from [Releases](https://github.com/hsnmaleki/token-usage/releases):
`.dmg` for macOS, `.msi` / `.exe` (NSIS) for Windows.

> Unsigned builds: on first launch macOS may warn — right-click the app → **Open**.
> On Windows, click **More info → Run anyway** if SmartScreen appears.

## CLI

```bash
cargo run -p token-usage-cli -- doctor   # what is detected on this machine
cargo run -p token-usage-cli -- scan --since 7d
cargo run -p token-usage-cli -- today
```

## Development

```bash
# Rust core + adapters + tests
cargo test -p token-usage-core -p token-usage-adapters

# Desktop app (Tauri 2 + React)
cd apps/desktop
npm ci
npm run tauri dev      # dev
npm run tauri build    # production bundles
```

### Layout

```
crates/core      shared event model + aggregation (tool/provider/model, daily)
crates/adapters  one adapter per tool (OpenCode, Claude Code, Codex)
crates/cli       `token-usage` command line (doctor / scan / today)
apps/desktop     Tauri 2 app (src-tauri Rust backend + React frontend)
apps/macos-swift original native Swift menu-bar prototype (reference)
fixtures         sample logs used by tests
```

## Releasing

Push a `v*` tag — GitHub Actions builds macOS (arm64 + x64) and Windows installers with `tauri-action` and attaches them to a draft release:

```bash
git tag v0.1.0 && git push origin v0.1.0
```

## License

MIT — see [LICENSE](LICENSE).

---

<div align="right" dir="rtl">

## فارسی

**Token Usage** مصرف توکن ابزارهای برنامه‌نویسی هوش مصنوعی روی سیستم شما را به‌صورت محلی و بدون ارسال هیچ داده‌ای به شبکه نشان می‌دهد؛ به تفکیک ابزار، پروایدر و مدل، همراه با نمودار ۱۴ روز اخیر.

- پشتیبانی فعلی: OpenCode (دیتابیس SQLite)، Claude Code و Codex CLI (فایل‌های JSONL)
- فقط تعداد توکن و زمان خوانده می‌شود؛ متن گفتگو هرگز ذخیره یا ارسال نمی‌شود
- نصب یک‌خطی برای macOS و Windows در بخش Install بالا آمده است
- مجوز: MIT

</div>
