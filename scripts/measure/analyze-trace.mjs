#!/usr/bin/env node
// Summarize the LAST gateway start from a log that contains OpenClaw's startup phase lines
// ("startup phase|trace: ..."), for example the output of `journalctl -u <unit> -o short-iso`.
// Per-plugin load lines are logged automatically when they take >= 250 ms; set
// OPENCLAW_GATEWAY_STARTUP_TRACE=1 to log all of them. No dependencies: runs with the Node that OpenClaw uses.
//
// Usage: node analyze-trace.mjs <gateway.log>

import { readFileSync } from "node:fs";

const [logPath] = process.argv.slice(2);
if (!logPath) {
  console.error("usage: analyze-trace.mjs <gateway.log>");
  process.exit(2);
}

// Strip ANSI colors so the regexes do not depend on terminal formatting.
const ANSI = /\u001B\[[0-9;]*m/g;
const allLines = readFileSync(logPath, "utf8").replace(ANSI, "").split("\n");

// A journal can hold several starts. The first phase of every start is "entry.run-main-import starting":
// keep only the last one.
const START_MARK = /startup phase: entry\.run-main-import starting/;
let startIdx = -1;
allLines.forEach((l, i) => {
  if (START_MARK.test(l)) startIdx = i;
});
const lines = startIdx >= 0 ? allLines.slice(startIdx) : allLines;

// Timestamp at the start of the line (journalctl -o short-iso: 2026-11-29T03:38:19-0500).
const TS = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:[.,]\d+)?)(Z|[+-]\d{2}:?\d{2})?/;
const toMs = (line) => {
  const m = TS.exec(line);
  if (!m) return undefined;
  const tz = m[2] && m[2] !== "Z" && !m[2].includes(":") ? `${m[2].slice(0, 3)}:${m[2].slice(3)}` : (m[2] ?? "");
  const t = Date.parse(`${m[1].replace(",", ".")}${tz}`);
  return Number.isNaN(t) ? undefined : t;
};

// Formats seen in OpenClaw v2026.11.10:
//   [gateway] startup phase: <name> <ms>ms total=<ms>ms start=<ms>ms ... rssMb=.. heapUsedMb=.. workers=..
//   startup trace: <name> <ms>ms total=<ms>ms <metrics> rssMb=..
// "... starting total=" lines carry no duration and do not match.
const PHASE = /startup (phase|trace): (\S+) ([\d.]+)ms total=([\d.]+)ms(.*)$/;
const num = (text, key) => {
  const m = new RegExp(`${key}=([\\d.]+)`).exec(text);
  return m ? Number(m[1]) : undefined;
};

const phases = [];
for (const line of lines) {
  const m = PHASE.exec(line);
  if (!m) continue;
  const rest = m[5];
  phases.push({
    name: m[2],
    durationMs: Number(m[3]),
    totalMs: Number(m[4]),
    rssMb: num(rest, "rssMb"),
    workers: num(rest, "workers"),
    workerHeapMb: num(rest, "workerHeapMb"),
  });
}

const fmtMs = (ms) => (ms >= 1000 ? `${(ms / 1000).toFixed(1)}s` : `${ms.toFixed(0)}ms`);
const out = [];
const say = (s = "") => out.push(s);

say(`Log: ${logPath}`);
say(`Recognized phase/trace lines: ${phases.length}`);
if (phases.length === 0) {
  say("");
  say("No 'startup phase|trace' line was recognized. Check that the log really contains a gateway start.");
}

if (phases.length > 0) {
  say("");
  say("== Slowest phases (a parent's time includes its children: do not add them up) ==");
  for (const p of [...phases].sort((a, b) => b.durationMs - a.durationMs).slice(0, 15)) {
    say(`  ${fmtMs(p.durationMs).padStart(8)}  ${p.name}${p.rssMb ? `  (rss ${p.rssMb} MiB)` : ""}`);
  }

  const withRss = phases.filter((p) => p.rssMb !== undefined);
  const growth = [];
  for (let i = 1; i < withRss.length; i += 1) {
    growth.push({ name: withRss[i].name, deltaMb: withRss[i].rssMb - withRss[i - 1].rssMb });
  }
  if (growth.length > 0) {
    say("");
    say("== Largest RSS growth between consecutive phases (approximate) ==");
    for (const g of growth.sort((a, b) => b.deltaMb - a.deltaMb).slice(0, 10)) {
      if (g.deltaMb <= 0) break;
      say(`  +${g.deltaMb.toFixed(0).padStart(5)} MiB  ${g.name}`);
    }
    const maxRss = Math.max(...withRss.map((p) => p.rssMb));
    say("");
    say(`Max RSS in the trace: ${maxRss} MiB; last reading: ${withRss.at(-1).rssMb} MiB`);
    say(`Live workers (max): ${Math.max(0, ...phases.map((p) => p.workers ?? 0))}; sampled worker heap (max): ${Math.max(0, ...phases.map((p) => p.workerHeapMb ?? 0))} MiB`);
  }
  say("");
  say(`Last recorded phase: ${phases.at(-1).name} at ${fmtMs(phases.at(-1).totalMs)}`);
}

// Per-plugin load. Real format (src/gateway/server-startup-trace.ts + src/plugins/loader-shared.ts):
//   startup trace: plugins.gateway-load.plugin.<id> loadMs=.. modulePreparationMs=.. registerMs=.. loadAndRegisterMs=..
// It has no "Nms total=", which is why the phase regex does not catch it.
const pluginLoads = [];
for (const line of lines) {
  const id = /plugins\.gateway-load\.plugin\.([^\s]+)/.exec(line)?.[1];
  if (!id || !/modulePreparationMs=/.test(line)) continue;
  pluginLoads.push({ id, prepMs: num(line, "modulePreparationMs"), loadMs: num(line, "loadMs"), totalMs: num(line, "loadAndRegisterMs") });
}
if (pluginLoads.length > 0) {
  say("");
  say("== Per-plugin load: module preparation / total load, largest preparation first ==");
  for (const p of pluginLoads.sort((a, b) => (b.prepMs ?? 0) - (a.prepMs ?? 0)).slice(0, 20)) {
    say(`  prep ${fmtMs(p.prepMs ?? 0).padStart(8)}   total ${fmtMs(p.totalMs ?? p.loadMs ?? 0).padStart(8)}   ${p.id}`);
  }
}

// Milestones: time from the first timestamped line to each key event.
const MILESTONES = [
  [/http server listening/i, "gateway HTTP listening"],
  [/Listening for WhatsApp inbound/i, "WhatsApp listening for messages"],
];
const t0 = lines.map(toMs).find((t) => t !== undefined);
if (t0 !== undefined) {
  const found = [];
  for (const [re, label] of MILESTONES) {
    const line = lines.find((l) => re.test(l));
    const t = line ? toMs(line) : undefined;
    if (t !== undefined) found.push([label, (t - t0) / 1000]);
  }
  if (found.length > 0) {
    say("");
    say("== Milestones since the start of the run (from log timestamps) ==");
    for (const [label, s] of found) say(`  ${`${Math.floor(s / 60)}m ${(s % 60).toFixed(0)}s`.padStart(9)}  ${label}`);
  }
}

const live = lines.filter((l) => /liveness warning/.test(l));
if (live.length > 0) {
  say("");
  say(`Liveness warnings (CPU / event loop saturated): ${live.length}. First:`);
  say(`  ${live[0].trim().slice(0, 240)}`);
}

console.log(out.join("\n"));
