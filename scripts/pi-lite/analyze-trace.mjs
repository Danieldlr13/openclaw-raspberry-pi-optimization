#!/usr/bin/env node
// Resume un arranque del gateway a partir de:
//   1) el log con OPENCLAW_GATEWAY_STARTUP_TRACE=1 (líneas "startup phase|trace: ...")
//   2) el CSV de muestras que escribe bench.sh (elapsed_s,rss_kb,swap_kb,healthz,startupz,readyz)
// Sin dependencias: corre con el Node que ya tiene OpenClaw.
//
// Uso: node analyze-trace.mjs <gateway.log> [samples.csv]

import { readFileSync, existsSync } from "node:fs";

const [logPath, csvPath] = process.argv.slice(2);
if (!logPath) {
  console.error("uso: analyze-trace.mjs <gateway.log> [samples.csv]");
  process.exit(2);
}

// Quita colores ANSI para que las regex no dependan del formato de terminal.
const ANSI = /\u001B\[[0-9;]*m/g;
const allLines = readFileSync(logPath, "utf8").replace(ANSI, "").split("\n");

// Un journal puede traer varios arranques. La primera fase de cada arranque es
// "entry.run-main-import starting": nos quedamos solo con el último.
const START_MARK = /startup phase: entry\.run-main-import starting/;
let startIdx = -1;
allLines.forEach((l, i) => {
  if (START_MARK.test(l)) startIdx = i;
});
const lines = startIdx >= 0 ? allLines.slice(startIdx) : allLines;

// Marca de tiempo al inicio de la línea (journalctl -o short-iso: 2026-11-29T03:38:19-0500).
const TS = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:[.,]\d+)?)(Z|[+-]\d{2}:?\d{2})?/;
const toMs = (line) => {
  const m = TS.exec(line);
  if (!m) return undefined;
  const tz = m[2] && m[2] !== "Z" && !m[2].includes(":") ? `${m[2].slice(0, 3)}:${m[2].slice(3)}` : (m[2] ?? "");
  const t = Date.parse(`${m[1].replace(",", ".")}${tz}`);
  return Number.isNaN(t) ? undefined : t;
};

// Formatos observados en el código fuente:
//   [gateway] startup phase: <name> <ms>ms total=<ms>ms start=<ms>ms ... rssMb=.. heapUsedMb=.. workers=..
//   startup phase: <name> <ms>ms total=<ms>ms rssMb=.. heapUsedMb=.. workers=..
//   startup trace: <name> <ms>ms total=<ms>ms <métricas> rssMb=..
// Las líneas "... starting total=" no traen duración y no coinciden con esta regex.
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
    kind: m[1],
    name: m[2],
    durationMs: Number(m[3]),
    totalMs: Number(m[4]),
    rssMb: num(rest, "rssMb"),
    heapMb: num(rest, "heapUsedMb"),
    workers: num(rest, "workers"),
    workerHeapMb: num(rest, "workerHeapMb"),
  });
}

const fmtMs = (ms) => (ms >= 1000 ? `${(ms / 1000).toFixed(1)}s` : `${ms.toFixed(0)}ms`);
const out = [];
const say = (s = "") => out.push(s);

say(`Log: ${logPath}`);
say(`Líneas de fase/traza reconocidas: ${phases.length}`);
if (phases.length === 0) {
  say("");
  say("No se reconoció ninguna línea 'startup phase|trace'.");
  say("Comprueba que el gateway se lanzó con OPENCLAW_GATEWAY_STARTUP_TRACE=1 y revisa el log a mano.");
}

if (phases.length > 0) {
  say("");
  say("== Fases más lentas (los tiempos de padre incluyen a sus hijas: no se suman) ==");
  for (const p of [...phases].sort((a, b) => b.durationMs - a.durationMs).slice(0, 15)) {
    say(`  ${fmtMs(p.durationMs).padStart(8)}  ${p.name}${p.rssMb ? `  (rss ${p.rssMb} MiB)` : ""}`);
  }

  // Crecimiento de RSS entre líneas consecutivas, en el orden del log.
  const withRss = phases.filter((p) => p.rssMb !== undefined);
  const growth = [];
  for (let i = 1; i < withRss.length; i += 1) {
    growth.push({ name: withRss[i].name, deltaMb: withRss[i].rssMb - withRss[i - 1].rssMb });
  }
  if (growth.length > 0) {
    say("");
    say("== Mayor crecimiento de RSS entre fases consecutivas (aproximado) ==");
    for (const g of growth.sort((a, b) => b.deltaMb - a.deltaMb).slice(0, 10)) {
      if (g.deltaMb <= 0) break;
      say(`  +${g.deltaMb.toFixed(0).padStart(5)} MiB  ${g.name}`);
    }
    const last = withRss.at(-1);
    const maxRss = Math.max(...withRss.map((p) => p.rssMb));
    say("");
    say(`RSS máx. en trazas: ${maxRss} MiB; última lectura: ${last.rssMb} MiB`);
    const maxWorkers = Math.max(0, ...phases.map((p) => p.workers ?? 0));
    const maxWorkerHeap = Math.max(0, ...phases.map((p) => p.workerHeapMb ?? 0));
    say(`Workers vivos (máx.): ${maxWorkers}; heap de workers muestreado (máx.): ${maxWorkerHeap} MiB`);
  }

  const lastPhase = phases.at(-1);
  say("");
  say(`Última fase registrada: ${lastPhase.name} a los ${fmtMs(lastPhase.totalMs)}`);

}

// Carga por plugin. Formato real (src/gateway/server-startup-trace.ts:264 + src/plugins/loader-shared.ts):
//   startup trace: plugins.gateway-load.plugin.<id> loadMs=.. modulePreparationMs=.. registerMs=.. loadAndRegisterMs=.. ...
// No lleva "Nms total=", por eso no lo recoge la regex de fases.
const pluginLoads = [];
for (const line of lines) {
  const id = /plugins\.gateway-load\.plugin\.([^\s]+)/.exec(line)?.[1];
  if (!id || !/modulePreparationMs=/.test(line)) continue;
  pluginLoads.push({
    id,
    prepMs: num(line, "modulePreparationMs"),
    loadMs: num(line, "loadMs"),
    registerMs: num(line, "registerMs"),
    totalMs: num(line, "loadAndRegisterMs"),
  });
}
if (pluginLoads.length > 0) {
  say("");
  say("== Carga por plugin: preparación del módulo / carga total (ms), de mayor a menor preparación ==");
  for (const p of pluginLoads.sort((a, b) => (b.prepMs ?? 0) - (a.prepMs ?? 0)).slice(0, 20)) {
    say(`  prep ${fmtMs(p.prepMs ?? 0).padStart(8)}   total ${fmtMs(p.totalMs ?? p.loadMs ?? 0).padStart(8)}   ${p.id}`);
  }
}

// Hitos: tiempo desde el primer instante con marca de tiempo hasta cada evento clave.
const MILESTONES = [
  [/http server listening/i, "HTTP del gateway escuchando"],
  [/Listening for WhatsApp inbound/i, "WhatsApp escuchando mensajes"],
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
    say("== Hitos desde el inicio del arranque (según marcas de tiempo del log) ==");
    for (const [label, s] of found) {
      say(`  ${`${Math.floor(s / 60)}m ${(s % 60).toFixed(0)}s`.padStart(9)}  ${label}`);
    }
  }
}

// Avisos de saturación del bucle de eventos (CPU al límite).
const live = lines.filter((l) => /liveness warning/.test(l));
if (live.length > 0) {
  say("");
  say(`Avisos de liveness (CPU/bucle de eventos saturados): ${live.length}. Primero:`);
  say(`  ${live[0].trim().slice(0, 240)}`);
}

// Heurística: el gateway espera hasta 5 minutos por bloqueos de estado y mantenimiento offline
// (docs/gateway/gateway-lock.md). Buscamos cualquier línea del log que hable de esperas.
const WAITS = /waiting|waits? up to|still waiting|heartbeat age|maintenance|ownership|lock|retry|timed? ?out/i;
const waitLines = lines.filter((l) => WAITS.test(l) && !PHASE.test(l)).slice(0, 20);
say("");
say("== Líneas que mencionan esperas/bloqueos/reintentos (heurística, primeras 20) ==");
if (waitLines.length === 0) {
  say("  (ninguna)");
} else {
  for (const l of waitLines) say(`  ${l.trim().slice(0, 220)}`);
}

// Muestras externas: tiempos hasta endpoints y picos de memoria del sistema.
if (csvPath && existsSync(csvPath)) {
  const rows = readFileSync(csvPath, "utf8")
    .trim()
    .split("\n")
    .slice(1)
    .map((r) => r.split(","))
    .map(([t, rss, swap, h, s, r]) => ({
      t: Number(t),
      rssKb: Number(rss),
      swapKb: Number(swap),
      healthz: h,
      startupz: s,
      readyz: r,
    }))
    .filter((r) => Number.isFinite(r.t));
  const firstOk = (key) => rows.find((r) => r[key] === "200")?.t;
  const peak = (key) => Math.max(0, ...rows.map((r) => r[key]));
  say("");
  say("== Mediciones externas (bench.sh) ==");
  const show = (label, v) => say(`  ${label.padEnd(26)} ${v === undefined ? "no alcanzado" : `${v}s`}`);
  show("hasta /healthz 200", firstOk("healthz"));
  show("hasta /startupz 200", firstOk("startupz"));
  show("hasta /readyz 200", firstOk("readyz"));
  say(`  ${"RSS pico (árbol)".padEnd(26)} ${(peak("rssKb") / 1024).toFixed(0)} MiB`);
  say(`  ${"swap pico".padEnd(26)} ${(peak("swapKb") / 1024).toFixed(0)} MiB`);
  const lastRow = rows.at(-1);
  if (lastRow) say(`  ${"RSS final (árbol)".padEnd(26)} ${(lastRow.rssKb / 1024).toFixed(0)} MiB`);
}

console.log(out.join("\n"));
