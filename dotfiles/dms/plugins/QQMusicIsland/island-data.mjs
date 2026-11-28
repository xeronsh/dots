#!/usr/bin/env node
// Persistent, hardened data worker for DMS Dynamic Island.
// - O(1) byte-safe tail reads (open -> fstat -> bytesRead -> byte-level newline trim -> UTF-8 decode)
// - Validates every JSON record as a plain object and checks snapshot freshness on every tick
// - Live minimal ticker prices via Binance Futures (through local kairos-proxy 127.0.0.1:7898)
//   with per-symbol OKX SWAP perpetual fallback, positive-price validation, generation fencing,
//   and child process cancellation on shutdown/config disable.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import readline from "node:readline";

const KAIROS_DIR = path.join(os.homedir(), ".local/share/kairos");
const PROXY_URL = process.env.ISLAND_BINANCE_PROXY || "http://127.0.0.1:7898";
const TAIL_BYTES = 32768;
const STALE_SNAPSHOT_MS = 180000;

let state = {
  tickerEnabled: true,
  kairosEnabled: true,
  symbols: ["BTCUSDT", "ETHUSDT"],
  tickerIntervalMs: 5000,
  kairosIntervalMs: 4000,
};

let booted = false;
let configGen = 0;
let tickerTimer = null;
let kairosTimer = null;
let bootFallbackTimer = null;
let tickerInFlight = false;
let tickerDirty = false;
let tickerBackoff = 0;

// Active child curl processes for clean cancellation
const activeChildren = new Set();

// Cached file signatures so we don't re-read unchanged files, while still checking freshness every tick
const fileCache = new Map();

function emit(obj) {
  try {
    process.stdout.write(JSON.stringify(obj) + "\n");
  } catch (_) {}
}

function isPlainObject(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v);
}

function normalizeSymbol(raw) {
  if (typeof raw !== "string") return "";
  const s = raw.trim().toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (!s) return "";
  if (s.endsWith("USDT") || s.endsWith("USDC")) return s;
  return s + "USDT";
}

function readTailObjects(filePath, maxItems) {
  let fd;
  try {
    fd = fs.openSync(filePath, "r");
    const st = fs.fstatSync(fd);
    const sig = `${st.mtimeMs}:${st.size}`;
    const prev = fileCache.get(filePath);
    if (prev && prev.sig === sig) {
      return { changed: false, items: prev.items };
    }
    const start = Math.max(0, st.size - TAIL_BYTES);
    const len = st.size - start;
    if (len <= 0) {
      fileCache.set(filePath, { sig, items: [] });
      return { changed: true, items: [] };
    }
    const buf = Buffer.allocUnsafe(len);
    const bytesRead = fs.readSync(fd, buf, 0, len, start);
    let sliceBuf = buf.subarray(0, bytesRead);
    // Drop partial leading line at the BYTE level before UTF-8 decoding (prevents split multi-byte chars)
    if (start > 0) {
      const nlIdx = sliceBuf.indexOf(0x0a);
      sliceBuf = nlIdx >= 0 ? sliceBuf.subarray(nlIdx + 1) : Buffer.alloc(0);
    }
    const lines = sliceBuf.toString("utf8").split("\n");
    const items = [];
    for (let i = lines.length - 1; i >= 0 && items.length < maxItems; i--) {
      const l = lines[i].trim();
      if (!l) continue;
      try {
        const parsed = JSON.parse(l);
        if (isPlainObject(parsed)) items.push(parsed);
      } catch (_) {}
    }
    items.reverse();
    fileCache.set(filePath, { sig, items });
    return { changed: true, items };
  } catch (_) {
    const hadPrev = fileCache.has(filePath);
    fileCache.delete(filePath);
    return { changed: hadPrev, items: [] };
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch (_) {}
    }
  }
}

function hhmm(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
}

function num(v, fallback = 0) {
  const n = Number(v);
  return Number.isFinite(n) ? n : fallback;
}

let lastKairosPayloadHash = "";

function pollKairos(force = false) {
  if (!state.kairosEnabled && !force) return;
  const snapRes = readTailObjects(path.join(KAIROS_DIR, "market-pulse-snapshots.jsonl"), 1);
  const evRes = readTailObjects(path.join(KAIROS_DIR, "market-pulse-events.jsonl"), 8);
  const noticeRes = readTailObjects(path.join(KAIROS_DIR, "notice-journal.jsonl"), 8);

  const snap = snapRes.items.length > 0 ? snapRes.items[snapRes.items.length - 1] : null;
  const snapTs = snap && typeof snap.recorded_at === "string" ? Date.parse(snap.recorded_at) : NaN;
  const stale = !snap || !Number.isFinite(snapTs) || (Date.now() - snapTs > STALE_SNAPSHOT_MS);

  const events = evRes.items.slice().reverse().map((e) => {
    const dir = String(e.direction || "").toUpperCase();
    const p = isPlainObject(e.payload) ? e.payload : {};
    const rawLeaders = dir === "DOWN" ? p.laggards : p.leaders;
    const leaders = Array.isArray(rawLeaders)
      ? rawLeaders
          .slice(0, 3)
          .map((x) => (isPlainObject(x) ? String(x.symbol || "") : ""))
          .map((s) => s.replace(/[:/].*$/, "").replace(/USDT$/, ""))
          .filter(Boolean)
      : [];
    return {
      ts: hhmm(e.recorded_at),
      rawTs: String(e.recorded_at || ""),
      direction: dir,
      ret60: num(e.median_return_60s, 0),
      z60: num(e.median_z_60s, 0),
      btc: num(p.btc_return_pct, 0),
      eth: num(p.eth_return_pct, 0),
      leaders,
    };
  });

  const notices = noticeRes.items.slice().reverse().map((n) => {
    const p = isPlainObject(n.payload) ? n.payload : {};
    const tf = isPlainObject(p.trigger_facts) ? p.trigger_facts : {};
    return {
      id: String(n.id || n.at || ""),
      ts: hhmm(n.at),
      symbol: String(p.symbol || "").replace(/:USDT$/, "").replace("/USDT", "USDT"),
      summary: String(tf.fact_summary || ""),
      pct: num(tf.price_change_pct, 0),
    };
  });

  const payload = {
    type: "kairos",
    state: stale ? "OFFLINE" : String(snap.state || "QUIET"),
    ret60: snap ? num(snap.median_return_60s, 0) : 0,
    ret300: snap ? num(snap.median_return_300s, 0) : 0,
    z60: snap ? num(snap.median_z_60s, 0) : 0,
    upBreadth: snap ? num(snap.up_breadth_60s, 0) : 0,
    downBreadth: snap ? num(snap.down_breadth_60s, 0) : 0,
    symbols: snap ? num(snap.valid_symbols, 0) : 0,
    updatedAt: snap ? hhmm(snap.recorded_at) : "",
    events,
    notices,
  };

  // Freshness transitions (QUIET -> OFFLINE) naturally change payload hash even when file mtime didn't change
  const hash = JSON.stringify(payload);
  if (force || hash !== lastKairosPayloadHash) {
    lastKairosPayloadHash = hash;
    emit(payload);
  }
}

function killActiveChildren() {
  for (const child of activeChildren) {
    try { child.kill("SIGTERM"); } catch (_) {}
  }
  activeChildren.clear();
}

function curlJson(url, useProxy) {
  return new Promise((resolve, reject) => {
    const args = ["-sS", "--fail", "--max-time", "4", "--compressed"];
    if (useProxy && PROXY_URL) {
      args.push("-x", PROXY_URL);
    }
    args.push(url);
    const env = Object.assign({}, process.env);
    delete env.LD_LIBRARY_PATH;
    const child = execFile("curl", args, { env, maxBuffer: 2 * 1024 * 1024, timeout: 5500 }, (err, stdout) => {
      activeChildren.delete(child);
      if (err) return reject(err);
      try {
        resolve(JSON.parse(stdout));
      } catch (e) {
        reject(e);
      }
    });
    activeChildren.add(child);
  });
}

async function fetchBinancePrices(syms) {
  const out = {};
  if (syms.length === 1) {
    const target = syms[0];
    const data = await curlJson(
      `https://fapi.binance.com/fapi/v1/ticker/price?symbol=${encodeURIComponent(target)}`,
      true
    );
    if (isPlainObject(data) && data.symbol === target) {
      const p = Number(data.price);
      if (Number.isFinite(p) && p > 0) {
        out[target] = p;
        return out;
      }
    }
    return out;
  }
  const all = await curlJson("https://fapi.binance.com/fapi/v1/ticker/price", true);
  if (!Array.isArray(all)) throw new Error("invalid binance array");
  const want = new Set(syms);
  for (const row of all) {
    if (isPlainObject(row) && want.has(row.symbol)) {
      const p = Number(row.price);
      if (Number.isFinite(p) && p > 0) out[row.symbol] = p;
    }
  }
  return out;
}

async function fetchOkxSwapPrices(syms) {
  const out = {};
  await Promise.all(syms.map(async (sym) => {
    const base = sym.replace(/(USDT|USDC)$/, "");
    const quote = sym.endsWith("USDC") ? "USDC" : "USDT";
    // Prefer USDT-M SWAP perpetual to match Binance Futures contracts
    for (const inst of [`${base}-${quote}-SWAP`, `${base}-${quote}`]) {
      try {
        const res = await curlJson(
          `https://www.okx.com/api/v5/market/ticker?instId=${encodeURIComponent(inst)}`,
          false
        );
        const row = isPlainObject(res) && Array.isArray(res.data) ? res.data[0] : null;
        const p = isPlainObject(row) ? Number(row.last) : NaN;
        if (Number.isFinite(p) && p > 0) {
          out[sym] = p;
          return;
        }
      } catch (_) {}
    }
  }));
  return out;
}

async function pollTicker(force = false) {
  if (!state.tickerEnabled && !force) return;
  const syms = state.symbols.slice();
  if (!syms || syms.length === 0) {
    emit({ type: "ticker", ok: true, source: "none", prices: {}, updatedAt: "" });
    return;
  }
  if (tickerInFlight) {
    tickerDirty = true;
    return;
  }
  const myGen = configGen;
  tickerInFlight = true;
  tickerDirty = false;
  try {
    let prices = {};
    let usedBinance = false;
    let usedOkx = false;

    try {
      prices = await fetchBinancePrices(syms);
      if (Object.keys(prices).length > 0) usedBinance = true;
    } catch (_) {
      prices = {};
    }

    // Per-symbol fallback ONLY for symbols missing from Binance
    const missing = syms.filter((s) => !(Number.isFinite(prices[s]) && prices[s] > 0));
    if (missing.length > 0 && myGen === configGen && state.tickerEnabled) {
      try {
        const fb = await fetchOkxSwapPrices(missing);
        for (const [k, v] of Object.entries(fb)) {
          if (Number.isFinite(v) && v > 0) {
            prices[k] = v;
            usedOkx = true;
          }
        }
      } catch (_) {}
    }

    // Discard stale response if config changed or ticker was disabled mid-flight
    if (myGen !== configGen || !state.tickerEnabled) return;

    const hitCount = Object.keys(prices).length;
    if (hitCount === 0) {
      throw new Error("no live prices available");
    }

    tickerBackoff = 0;
    const source = usedBinance && usedOkx ? "binance+okx" : (usedBinance ? "binance" : "okx");
    emit({
      type: "ticker",
      ok: true,
      source,
      prices,
      updatedAt: hhmm(new Date().toISOString()),
    });
  } catch (err) {
    if (myGen !== configGen || !state.tickerEnabled) return;
    tickerBackoff = Math.min(4, tickerBackoff + 1);
    // Do NOT emit cached prices as fresh live prices on total outage
    emit({
      type: "ticker",
      ok: false,
      source: "offline",
      prices: {},
      error: String((err && err.message) || "fetch failed"),
    });
  } finally {
    tickerInFlight = false;
    if (tickerDirty && state.tickerEnabled) {
      tickerDirty = false;
      setImmediate(() => pollTicker(true));
    } else {
      tickerDirty = false;
      scheduleTicker();
    }
  }
}

function scheduleTicker() {
  if (tickerTimer) clearTimeout(tickerTimer);
  tickerTimer = null;
  if (!state.tickerEnabled || state.symbols.length === 0) return;
  const delay = Math.min(30000, state.tickerIntervalMs * Math.pow(2, tickerBackoff));
  tickerTimer = setTimeout(() => pollTicker(false), delay);
}

function scheduleKairos() {
  if (kairosTimer) clearInterval(kairosTimer);
  kairosTimer = null;
  if (!state.kairosEnabled) return;
  kairosTimer = setInterval(() => pollKairos(false), state.kairosIntervalMs);
}

function startPolling() {
  booted = true;
  if (bootFallbackTimer) {
    clearTimeout(bootFallbackTimer);
    bootFallbackTimer = null;
  }
  scheduleKairos();
  if (state.kairosEnabled) pollKairos(true);
  if (state.tickerEnabled) pollTicker(true);
  else scheduleTicker();
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  try {
    const msg = JSON.parse(trimmed);
    if (!isPlainObject(msg)) return;
    if (msg.cmd === "config") {
      configGen += 1;
      if (Array.isArray(msg.symbols)) {
        const clean = [];
        for (const s of msg.symbols) {
          const n = normalizeSymbol(s);
          if (n && !clean.includes(n) && clean.length < 8) clean.push(n);
        }
        state.symbols = clean;
      }
      if (typeof msg.tickerEnabled === "boolean") state.tickerEnabled = msg.tickerEnabled;
      if (typeof msg.kairosEnabled === "boolean") state.kairosEnabled = msg.kairosEnabled;
      tickerBackoff = 0;
      if (!state.tickerEnabled) {
        tickerDirty = false;
        if (tickerTimer) { clearTimeout(tickerTimer); tickerTimer = null; }
        killActiveChildren();
      }
      startPolling();
    } else if (msg.cmd === "refresh") {
      tickerBackoff = 0;
      if (state.kairosEnabled) pollKairos(true);
      if (state.tickerEnabled) pollTicker(true);
    }
  } catch (_) {}
});

function shutdown() {
  if (tickerTimer) clearTimeout(tickerTimer);
  if (kairosTimer) clearInterval(kairosTimer);
  if (bootFallbackTimer) clearTimeout(bootFallbackTimer);
  killActiveChildren();
  process.exit(0);
}

rl.on("close", shutdown);
process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

// Wait briefly for initial config from QML so we don't fetch wrong default symbols first
bootFallbackTimer = setTimeout(() => {
  if (!booted) startPolling();
}, 300);
