import { useCallback, useEffect, useMemo, useState } from "react";
import { invoke } from "@tauri-apps/api/core";

type ToolSummary = {
  key: string;
  events: number;
  input: number;
  output: number;
  reasoning: number;
  cache_read: number;
  cache_write: number;
  total: number;
  cost_usd: number;
};

type ToolInfo = {
  id: string;
  name: string;
  accuracy: string;
  found: boolean;
  paths: string[];
};

type Dashboard = {
  today: number;
  range_total: number;
  tools: ToolSummary[];
  providers: ToolSummary[];
  models: ToolSummary[];
  daily: [number, number][];
  detected: ToolInfo[];
  scanned_at_ms: number;
};

const RANGES = [
  { id: "today", label: "Today" },
  { id: "7d", label: "7 days" },
  { id: "30d", label: "30 days" },
  { id: "all", label: "All" },
];

const TOOL_NAMES: Record<string, string> = {
  opencode: "OpenCode",
  "claude-code": "Claude Code",
  codex: "Codex CLI",
};

function fmt(n: number): string {
  if (n >= 1_000_000_000) return (n / 1_000_000_000).toFixed(1) + "B";
  if (n >= 1_000_000) return (n / 1_000_000).toFixed(1) + "M";
  if (n >= 1_000) return (n / 1_000).toFixed(1) + "K";
  return String(Math.round(n));
}

function fmtCost(n: number): string {
  if (!n) return "";
  if (n < 0.01) return "<$0.01";
  return "$" + n.toFixed(2);
}

function Section({
  title,
  items,
  max,
  renderLabel,
}: {
  title: string;
  items: ToolSummary[];
  max: number;
  renderLabel: (key: string) => string;
}) {
  if (!items.length) return null;
  return (
    <section className="list">
      <div className="list-head">
        <span>{title}</span>
        <span>{fmt(items.reduce((a, b) => a + b.total, 0))}</span>
      </div>
      {items.slice(0, 12).map((t) => (
        <div className="row" key={t.key}>
          <div className="row-top">
            <span className="tool">{renderLabel(t.key)}</span>
            <span className="num">
              {fmt(t.total)} {fmtCost(t.cost_usd)}
            </span>
          </div>
          <div className="bar">
            <div className="fill" style={{ width: `${Math.max(1, (t.total / Math.max(1, max)) * 100)}%` }} />
          </div>
          <div className="row-meta">
            <span>
              in {fmt(t.input)} · out {fmt(t.output)}
              {t.reasoning ? ` · think ${fmt(t.reasoning)}` : ""}
              {t.cache_read ? ` · cache ${fmt(t.cache_read)}` : ""}
            </span>
            <span>{t.events}</span>
          </div>
        </div>
      ))}
    </section>
  );
}

export default function App() {
  const [range, setRange] = useState("7d");
  const [data, setData] = useState<Dashboard | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  const load = useCallback(async (r: string) => {
    setLoading(true);
    try {
      const result = await invoke<Dashboard>("dashboard", { range: r });
      setData(result);
      setError(null);
    } catch (e) {
      setError(String(e));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load(range);
  }, [range, load]);

  const maxTool = Math.max(1, ...(data?.tools.map((t) => t.total) ?? []));
  const maxProvider = Math.max(1, ...(data?.providers.map((t) => t.total) ?? []));
  const maxModel = Math.max(1, ...(data?.models.map((t) => t.total) ?? []));

  const dailyMax = useMemo(
    () => Math.max(1, ...(data?.daily.map((d) => d[1]) ?? [])),
    [data],
  );

  const prettyProvider = (key: string) => {
    const [tool, provider] = key.split("/");
    return `${TOOL_NAMES[tool] ?? tool} · ${provider ?? ""}`;
  };
  const prettyModel = (key: string) => {
    const parts = key.split("/");
    return parts.slice(1).join(" / ") || key;
  };

  return (
    <main>
      <header>
        <div>
          <h1>Token Usage</h1>
          <p className="sub">Local AI usage across your coding tools</p>
        </div>
        <button onClick={() => load(range)} disabled={loading} title="Refresh">
          {loading ? "…" : "↻"}
        </button>
      </header>

      <section className="hero">
        <span className="hero-label">Today</span>
        <span className="hero-value">{fmt(data?.today ?? 0)}</span>
        <span className="hero-unit">tokens</span>
      </section>

      <nav className="ranges">
        {RANGES.map((r) => (
          <button key={r.id} className={r.id === range ? "on" : ""} onClick={() => setRange(r.id)}>
            {r.label}
          </button>
        ))}
      </nav>

      {data && data.daily.length > 0 && (
        <section className="chart" aria-label="Daily usage last 14 days">
          <div className="chart-head">
            <span>Last 14 days</span>
            <span>{fmt(data.daily.reduce((a, d) => a + d[1], 0))}</span>
          </div>
          <div className="chart-bars">
            {data.daily.map(([ts, v]) => (
              <div
                key={ts}
                className="chart-bar"
                title={`${new Date(ts).toLocaleDateString()}: ${fmt(v)}`}
                style={{ height: `${Math.max(4, (v / dailyMax) * 100)}%` }}
              />
            ))}
          </div>
        </section>
      )}

      <Section
        title="Tools"
        items={data?.tools ?? []}
        max={maxTool}
        renderLabel={(k) => TOOL_NAMES[k] ?? k}
      />
      <Section title="Providers" items={data?.providers ?? []} max={maxProvider} renderLabel={prettyProvider} />
      <Section title="Models" items={data?.models ?? []} max={maxModel} renderLabel={prettyModel} />

      {data && (
        <section className="detected">
          <div className="list-head">
            <span>Detected on this machine</span>
          </div>
          {data.detected.map((t) => (
            <div className="detected-row" key={t.id}>
              <span className={t.found ? "dot on-dot" : "dot"} />
              <span className="detected-name">
                {t.name} <em>({t.accuracy})</em>
              </span>
              <span className="detected-state">{t.found ? "found" : "not found"}</span>
            </div>
          ))}
        </section>
      )}

      {error && <p className="error">{error}</p>}

      <footer>
        Everything is read from local logs. Nothing leaves your machine.
        {data && <span> · updated {new Date(data.scanned_at_ms).toLocaleTimeString()}</span>}
      </footer>
    </main>
  );
}
