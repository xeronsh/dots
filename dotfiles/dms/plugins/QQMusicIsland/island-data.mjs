#!/usr/bin/env node
// Persistent real-time WebSocket + O(1) Kairos JSONL worker for DMS Dynamic Island.
// - Primary ticker: Real-time Binance Futures combined WebSocket stream
//   (`wss://fstream.binance.com/stream?streams=<sym>@miniTicker/...`) over local HTTP CONNECT proxy
//   (127.0.0.1:7898), zero polling forks, sub-second price updates with full decimal precision!
// - Fallback ticker: Real-time OKX SWAP WebSocket (`wss://ws.okx.com:8443/ws/v5/public`) for symbols
//   not on Binance or when Binance proxy is unreachable.
// - Kairos monitor: O(1) byte-safe tail reads (open -> fstat -> bytesRead -> byte-level newline trim)
//   with per-tick freshness validation.

import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import tls from "node:tls";

const KAIROS_DIR = path.join(os.homedir(), ".local/share/kairos");
const PROXY_HOST = process.env.ISLAND_BINANCE_PROXY_HOST || "127.0.0.1";
const PROXY_PORT = Number(process.env.ISLAND_BINANCE_PROXY_PORT || 7898);
const TAIL_BYTES = 32768;
const STALE_SNAPSHOT_MS = 180000;
const EMIT_THROTTLE_MS = 350;

let state = {
  tickerEnabled: true,
  kairosEnabled: true,
  symbols: ["BTCUSDT", "ETHUSDT"],
  kairosIntervalMs: 4000,
};

let booted = false;
let configGen = 0;
let kairosTimer = null;
let bootFallbackTimer = null;
let emitTimer = null;
let emitPending = false;

// Live prices map: { BTCUSDT: { price: 59525.4, raw: "59525.40", source: "binance-ws", ts: ms } }
let livePrices = {};
const fileCache = new Map();

// Synthesize two crisp, warm glassy notification chimes once into RAM ($XDG_RUNTIME_DIR) — zero SSD writes, zero repo blobs!
function writeWavFile(filePath, notes, durationSec, gain = 0.28) {
  const sr = 44100;
  const totalSamples = Math.floor(sr * durationSec);
  const dataBytes = totalSamples * 2;
  const buf = Buffer.alloc(44 + dataBytes);
  buf.write("RIFF", 0);
  buf.writeUInt32LE(36 + dataBytes, 4);
  buf.write("WAVE", 8);
  buf.write("fmt ", 12);
  buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(1, 20);
  buf.writeUInt16LE(1, 22);
  buf.writeUInt32LE(sr, 24);
  buf.writeUInt32LE(sr * 2, 28);
  buf.writeUInt16LE(2, 32);
  buf.writeUInt16LE(16, 34);
  buf.write("data", 36);
  buf.writeUInt32LE(dataBytes, 40);

  for (let i = 0; i < totalSamples; i++) {
    const t = i / sr;
    let sample = 0;
    for (const n of notes) {
      const dt = t - n.start;
      if (dt < 0 || dt > n.len) continue;
      const attack = Math.min(1, dt / 0.008);
      const decay = Math.exp(-dt * n.decay);
      const env = attack * decay;
      const s1 = Math.sin(2 * Math.PI * n.freq * dt);
      const s2 = 0.28 * Math.sin(2 * Math.PI * n.freq * 2.0 * dt);
      const s3 = 0.08 * Math.sin(2 * Math.PI * n.freq * 3.0 * dt);
      sample += (s1 + s2 + s3) * env * (n.amp || 1.0);
    }
    const clamped = Math.max(-0.98, Math.min(0.98, sample * gain));
    buf.writeInt16LE(Math.round(clamped * 32767), 44 + i * 2);
  }
  fs.writeFileSync(filePath, buf);
}

function ensureIslandSounds() {
  try {
    const dir = process.env.XDG_RUNTIME_DIR || os.tmpdir();
    const notifyPath = path.join(dir, "island-notify.wav");
    const alertPath = path.join(dir, "island-alert.wav");
    if (!fs.existsSync(notifyPath)) {
      // Gentle Apple-like two-note glassy chime (E5 -> B5)
      writeWavFile(notifyPath, [
        { start: 0.0, len: 0.20, freq: 659.25, decay: 14, amp: 0.9 },
        { start: 0.075, len: 0.26, freq: 987.77, decay: 11, amp: 1.0 },
      ], 0.36, 0.30);
    }
    if (!fs.existsSync(alertPath)) {
      // Crisp urgent double-chime for critical / market impulse alerts (G5 -> C6 -> E6)
      writeWavFile(alertPath, [
        { start: 0.0, len: 0.16, freq: 783.99, decay: 15, amp: 0.9 },
        { start: 0.085, len: 0.18, freq: 1046.50, decay: 13, amp: 1.0 },
        { start: 0.175, len: 0.26, freq: 1318.51, decay: 10, amp: 0.95 },
      ], 0.45, 0.34);
    }
  } catch (_) {}
}
ensureIslandSounds();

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

function hhmm(isoOrMs) {
  if (!isoOrMs) return "";
  const d = new Date(isoOrMs);
  if (Number.isNaN(d.getTime())) return "";
  return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
}

function num(v, fallback = 0) {
  const n = Number(v);
  return Number.isFinite(n) ? n : fallback;
}

// ==================== MINIMAL ZERO-DEP RFC-6455 WEBSOCKET CLIENT ====================
// Supports direct TLS (`wss://`) AND TLS tunneled through an HTTP CONNECT proxy.
class MiniWS {
  constructor({ host, port, path: reqPath, proxyHost, proxyPort, onOpen, onMessage, onClose }) {
    this.host = host;
    this.port = port || 443;
    this.reqPath = reqPath || "/";
    this.proxyHost = proxyHost || "";
    this.proxyPort = proxyPort || 0;
    this.onOpen = onOpen;
    this.onMessage = onMessage;
    this.onClose = onClose;
    this.socket = null;
    this.rawSocket = null;
    this.closed = false;
    this.upgraded = false;
    this.buf = Buffer.alloc(0);
    this.pingTimer = null;
    this.lastActivity = Date.now();
  }

  connect() {
    if (this.closed) return;
    if (this.proxyHost && this.proxyPort) {
      const raw = net.connect({ host: this.proxyHost, port: this.proxyPort });
      this.rawSocket = raw;
      raw.setTimeout(8000);
      raw.on("timeout", () => this.close("proxy-timeout"));
      raw.on("error", () => this.close("proxy-error"));
      raw.on("connect", () => {
        raw.write(
          `CONNECT ${this.host}:${this.port} HTTP/1.1\r\n` +
          `Host: ${this.host}:${this.port}\r\n` +
          `Proxy-Connection: Keep-Alive\r\n\r\n`
        );
      });
      let hdrBuf = Buffer.alloc(0);
      const onProxyData = (chunk) => {
        hdrBuf = Buffer.concat([hdrBuf, chunk]);
        const idx = hdrBuf.indexOf("\r\n\r\n");
        if (idx === -1) {
          if (hdrBuf.length > 8192) this.close("proxy-header-too-large");
          return;
        }
        raw.removeListener("data", onProxyData);
        raw.setTimeout(0);
        const statusLine = hdrBuf.subarray(0, idx).toString("latin1").split("\r\n")[0] || "";
        if (!/^HTTP\/1\.[01]\s+200\b/.test(statusLine)) {
          this.close("proxy-reject");
          return;
        }
        const tlsSock = tls.connect({
          socket: raw,
          servername: this.host,
        });
        this._attachTls(tlsSock);
      };
      raw.on("data", onProxyData);
    } else {
      const tlsSock = tls.connect({
        host: this.host,
        port: this.port,
        servername: this.host,
      });
      this._attachTls(tlsSock);
    }
  }

  _attachTls(sock) {
    if (this.closed) {
      try { sock.destroy(); } catch (_) {}
      return;
    }
    this.socket = sock;
    sock.setTimeout(12000);
    sock.on("timeout", () => this.close("tls-timeout"));
    sock.on("error", () => this.close("tls-error"));
    sock.on("close", () => this.close("socket-close"));
    sock.on("secureConnect", () => {
      if (this.closed) return;
      sock.setTimeout(0);
      const key = crypto.randomBytes(16).toString("base64");
      sock.write(
        `GET ${this.reqPath} HTTP/1.1\r\n` +
        `Host: ${this.host}\r\n` +
        `Upgrade: websocket\r\n` +
        `Connection: Upgrade\r\n` +
        `Sec-WebSocket-Key: ${key}\r\n` +
        `Sec-WebSocket-Version: 13\r\n\r\n`
      );
    });
    sock.on("data", (chunk) => this._onData(chunk));
  }

  _onData(chunk) {
    if (this.closed) return;
    this.lastActivity = Date.now();
    this.buf = Buffer.concat([this.buf, chunk]);
    if (!this.upgraded) {
      const idx = this.buf.indexOf("\r\n\r\n");
      if (idx === -1) {
        if (this.buf.length > 16384) this.close("ws-header-too-large");
        return;
      }
      const head = this.buf.subarray(0, idx).toString("latin1");
      if (!/^HTTP\/1\.1\s+101\b/.test(head.split("\r\n")[0] || "")) {
        this.close("ws-upgrade-failed");
        return;
      }
      this.buf = this.buf.subarray(idx + 4);
      this.upgraded = true;
      this._startHeartbeat();
      if (this.onOpen) this.onOpen();
    }
    this._drainFrames();
  }

  _drainFrames() {
    while (!this.closed && this.buf.length >= 2) {
      const b0 = this.buf[0];
      const b1 = this.buf[1];
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let offset = 2;
      if (len === 126) {
        if (this.buf.length < 4) return;
        len = this.buf.readUInt16BE(2);
        offset = 4;
      } else if (len === 127) {
        if (this.buf.length < 10) return;
        const hi = this.buf.readUInt32BE(2);
        const lo = this.buf.readUInt32BE(6);
        if (hi > 0 || lo > 2 * 1024 * 1024) {
          this.close("frame-too-large");
          return;
        }
        len = lo;
        offset = 10;
      }
      const maskBytes = masked ? 4 : 0;
      if (this.buf.length < offset + maskBytes + len) return;
      let payload = this.buf.subarray(offset + maskBytes, offset + maskBytes + len);
      if (masked) {
        const mask = this.buf.subarray(offset, offset + 4);
        const out = Buffer.allocUnsafe(len);
        for (let i = 0; i < len; i++) out[i] = payload[i] ^ mask[i & 3];
        payload = out;
      }
      this.buf = this.buf.subarray(offset + maskBytes + len);

      if (opcode === 0x08) {
        this.close("remote-close");
        return;
      } else if (opcode === 0x09) {
        this._sendFrame(0x0a, payload); // Pong
      } else if (opcode === 0x0a) {
        // Pong received
      } else if (opcode === 0x01) {
        if (this.onMessage) this.onMessage(payload.toString("utf8"));
      }
    }
  }

  _sendFrame(opcode, payloadBuf) {
    if (this.closed || !this.socket || !this.upgraded) return;
    const len = payloadBuf.length;
    const mask = crypto.randomBytes(4);
    let header;
    if (len < 126) {
      header = Buffer.alloc(6);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | len;
      mask.copy(header, 2);
    } else if (len < 65536) {
      header = Buffer.alloc(8);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | 126;
      header.writeUInt16BE(len, 2);
      mask.copy(header, 4);
    } else {
      return;
    }
    const masked = Buffer.allocUnsafe(len);
    for (let i = 0; i < len; i++) masked[i] = payloadBuf[i] ^ mask[i & 3];
    try {
      this.socket.write(Buffer.concat([header, masked]));
    } catch (_) {}
  }

  sendText(str) {
    this._sendFrame(0x01, Buffer.from(str, "utf8"));
  }

  _startHeartbeat() {
    if (this.pingTimer) clearInterval(this.pingTimer);
    this.pingTimer = setInterval(() => {
      if (this.closed) return;
      if (Date.now() - this.lastActivity > 35000) {
        this.close("stale-heartbeat");
        return;
      }
      this._sendFrame(0x09, Buffer.alloc(0));
    }, 15000);
  }

  close(reason) {
    if (this.closed) return;
    this.closed = true;
    if (this.pingTimer) { clearInterval(this.pingTimer); this.pingTimer = null; }
    try { if (this.socket) this.socket.destroy(); } catch (_) {}
    try { if (this.rawSocket) this.rawSocket.destroy(); } catch (_) {}
    this.socket = null;
    this.rawSocket = null;
    if (this.onClose) this.onClose(reason || "closed");
  }
}

// ==================== REAL-TIME TICKER WEBSOCKET MANAGER ====================
let binanceWs = null;
let okxWs = null;
let binanceReconnectTimer = null;
let okxReconnectTimer = null;
let binanceBackoff = 0;
let okxBackoff = 0;
let binanceConnected = false;
let okxConnected = false;

function scheduleTickerEmit(immediate = false) {
  if (!state.tickerEnabled) return;
  if (immediate) {
    if (emitTimer) { clearTimeout(emitTimer); emitTimer = null; }
    emitPending = false;
    flushTickerEmit();
    return;
  }
  emitPending = true;
  if (emitTimer) return;
  emitTimer = setTimeout(() => {
    emitTimer = null;
    if (emitPending) {
      emitPending = false;
      flushTickerEmit();
    }
  }, EMIT_THROTTLE_MS);
}

function flushTickerEmit() {
  const syms = state.symbols;
  if (!syms || syms.length === 0) {
    emit({ type: "ticker", ok: true, source: "none", prices: {}, rawPrices: {}, updatedAt: "" });
    return;
  }
  const now = Date.now();
  const prices = {};
  const rawPrices = {};
  let hasBinance = false;
  let hasOkx = false;
  for (const s of syms) {
    const entry = livePrices[s];
    if (entry && Number.isFinite(entry.price) && entry.price > 0 && (now - entry.ts < 60000)) {
      prices[s] = entry.price;
      rawPrices[s] = entry.raw;
      if (entry.source === "binance-ws") hasBinance = true;
      else if (entry.source === "okx-ws") hasOkx = true;
    }
  }
  const ok = Object.keys(prices).length > 0;
  const source = hasBinance && hasOkx
    ? "binance+okx ws"
    : (hasBinance ? "binance ws" : (hasOkx ? "okx ws" : (binanceConnected || okxConnected ? "ws" : "offline")));
  emit({
    type: "ticker",
    ok,
    source,
    prices,
    rawPrices,
    updatedAt: ok ? hhmm(now) : "",
  });
}

function teardownTickerStreams() {
  if (binanceReconnectTimer) { clearTimeout(binanceReconnectTimer); binanceReconnectTimer = null; }
  if (okxReconnectTimer) { clearTimeout(okxReconnectTimer); okxReconnectTimer = null; }
  if (emitTimer) { clearTimeout(emitTimer); emitTimer = null; }
  emitPending = false;
  if (binanceWs) { const ws = binanceWs; binanceWs = null; ws.onClose = null; ws.close("reconfigure"); }
  if (okxWs) { const ws = okxWs; okxWs = null; ws.onClose = null; ws.close("reconfigure"); }
  binanceConnected = false;
  okxConnected = false;
}

function startBinanceWs(myGen) {
  if (myGen !== configGen || !state.tickerEnabled || state.symbols.length === 0) return;
  if (binanceWs) { const ws = binanceWs; binanceWs = null; ws.onClose = null; ws.close("restart"); }

  const params = [];
  for (const s of state.symbols) {
    const low = s.toLowerCase();
    params.push(`${low}@aggTrade`, `${low}@miniTicker`);
  }
  const ws = new MiniWS({
    host: "fstream.binance.com",
    port: 443,
    path: "/ws",
    proxyHost: PROXY_HOST,
    proxyPort: PROXY_PORT,
    onOpen: () => {
      if (myGen !== configGen) { ws.close("stale-gen"); return; }
      binanceConnected = true;
      binanceBackoff = 0;
      ws.sendText(JSON.stringify({ method: "SUBSCRIBE", params, id: myGen + 1 }));
    },
    onMessage: (text) => {
      if (myGen !== configGen || !state.tickerEnabled) return;
      try {
        const msg = JSON.parse(text);
        const d = isPlainObject(msg) && isPlainObject(msg.data) ? msg.data : msg;
        if (!isPlainObject(d) || typeof d.s !== "string") return;
        const sym = d.s.toUpperCase();
        // aggTrade uses `p` (trade price), miniTicker uses `c` (close/last price)
        const rawVal = d.p !== undefined ? d.p : d.c;
        const raw = typeof rawVal === "string" ? rawVal : String(rawVal || "");
        const p = Number(raw);
        if (Number.isFinite(p) && p > 0) {
          livePrices[sym] = { price: p, raw, source: "binance-ws", ts: Date.now() };
          scheduleTickerEmit(false);
        }
      } catch (_) {}
    },
    onClose: () => {
      binanceConnected = false;
      if (binanceWs === ws) binanceWs = null;
      if (myGen !== configGen || !state.tickerEnabled || state.symbols.length === 0) return;
      // Ensure OKX fallback WS is active while Binance reconnects
      if (!okxWs && !okxReconnectTimer) startOkxWs(myGen);
      const delay = Math.min(15000, 1000 * Math.pow(2, binanceBackoff));
      binanceBackoff = Math.min(4, binanceBackoff + 1);
      binanceReconnectTimer = setTimeout(() => {
        binanceReconnectTimer = null;
        startBinanceWs(myGen);
      }, delay);
    },
  });
  binanceWs = ws;
  ws.connect();
}

function startOkxWs(myGen) {
  if (myGen !== configGen || !state.tickerEnabled || state.symbols.length === 0) return;
  if (okxWs) { const ws = okxWs; okxWs = null; ws.onClose = null; ws.close("restart"); }

  const instToSym = new Map();
  const args = [];
  for (const sym of state.symbols) {
    const base = sym.replace(/(USDT|USDC)$/, "");
    const quote = sym.endsWith("USDC") ? "USDC" : "USDT";
    const swapId = `${base}-${quote}-SWAP`;
    instToSym.set(swapId, sym);
    args.push({ channel: "tickers", instId: swapId });
  }

  const ws = new MiniWS({
    host: "ws.okx.com",
    port: 8443,
    path: "/ws/v5/public",
    onOpen: () => {
      if (myGen !== configGen) { ws.close("stale-gen"); return; }
      okxConnected = true;
      okxBackoff = 0;
      ws.sendText(JSON.stringify({ op: "subscribe", args }));
    },
    onMessage: (text) => {
      if (myGen !== configGen || !state.tickerEnabled) return;
      try {
        const msg = JSON.parse(text);
        if (!isPlainObject(msg) || !Array.isArray(msg.data)) return;
        for (const row of msg.data) {
          if (!isPlainObject(row) || typeof row.instId !== "string") continue;
          const sym = instToSym.get(row.instId);
          if (!sym) continue;
          // Prefer fresh Binance price if updated in the last 10s
          const cur = livePrices[sym];
          if (cur && cur.source === "binance-ws" && (Date.now() - cur.ts < 10000)) continue;
          const raw = typeof row.last === "string" ? row.last : String(row.last || "");
          const p = Number(raw);
          if (Number.isFinite(p) && p > 0) {
            livePrices[sym] = { price: p, raw, source: "okx-ws", ts: Date.now() };
            scheduleTickerEmit(false);
          }
        }
      } catch (_) {}
    },
    onClose: () => {
      okxConnected = false;
      if (okxWs === ws) okxWs = null;
      if (myGen !== configGen || !state.tickerEnabled || state.symbols.length === 0) return;
      // Only keep OKX reconnecting if Binance is down or some symbols lack fresh Binance ticks
      const needOkx = !binanceConnected || state.symbols.some((s) => {
        const cur = livePrices[s];
        return !cur || cur.source !== "binance-ws" || (Date.now() - cur.ts > 15000);
      });
      if (!needOkx) return;
      const delay = Math.min(20000, 2000 * Math.pow(2, okxBackoff));
      okxBackoff = Math.min(4, okxBackoff + 1);
      okxReconnectTimer = setTimeout(() => {
        okxReconnectTimer = null;
        startOkxWs(myGen);
      }, delay);
    },
  });
  okxWs = ws;
  ws.connect();
}

function startTickerStreams() {
  teardownTickerStreams();
  if (!state.tickerEnabled || state.symbols.length === 0) {
    flushTickerEmit();
    return;
  }
  const myGen = configGen;
  binanceBackoff = 0;
  okxBackoff = 0;
  startBinanceWs(myGen);
  // Start OKX SWAP WS as backup/fill-in after 3s if any symbol hasn't ticked on Binance yet
  okxReconnectTimer = setTimeout(() => {
    okxReconnectTimer = null;
    if (myGen !== configGen || !state.tickerEnabled) return;
    const missing = state.symbols.some((s) => {
      const cur = livePrices[s];
      return !cur || (Date.now() - cur.ts > 15000);
    });
    if (missing || !binanceConnected) startOkxWs(myGen);
  }, 3000);
}

// ==================== O(1) KAIROS JSONL MONITOR ====================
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

  const hash = JSON.stringify(payload);
  if (force || hash !== lastKairosPayloadHash) {
    lastKairosPayloadHash = hash;
    emit(payload);
  }
}

function scheduleKairos() {
  if (kairosTimer) clearInterval(kairosTimer);
  kairosTimer = null;
  if (!state.kairosEnabled) return;
  kairosTimer = setInterval(() => pollKairos(false), state.kairosIntervalMs);
}

// Periodic staleness sweep for ticker prices when WS goes silent > 60s
const tickerFreshTimer = setInterval(() => {
  if (!state.tickerEnabled || state.symbols.length === 0) return;
  const now = Date.now();
  let staleFound = false;
  for (const s of state.symbols) {
    const entry = livePrices[s];
    if (entry && (now - entry.ts >= 60000)) {
      delete livePrices[s];
      staleFound = true;
    }
  }
  if (staleFound) flushTickerEmit();
}, 15000);

function startAll() {
  booted = true;
  if (bootFallbackTimer) { clearTimeout(bootFallbackTimer); bootFallbackTimer = null; }
  scheduleKairos();
  if (state.kairosEnabled) pollKairos(true);
  startTickerStreams();
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  try {
    const msg = JSON.parse(trimmed);
    if (!isPlainObject(msg)) return;
    if (msg.cmd === "config") {
      const prevSymsKey = state.symbols.join(",");
      const prevTicker = state.tickerEnabled;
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

      const symsChanged = state.symbols.join(",") !== prevSymsKey;
      const tickerChanged = state.tickerEnabled !== prevTicker;
      scheduleKairos();
      if (state.kairosEnabled) pollKairos(true);

      if (!booted || symsChanged || tickerChanged) {
        configGen += 1;
        booted = true;
        if (bootFallbackTimer) { clearTimeout(bootFallbackTimer); bootFallbackTimer = null; }
        startTickerStreams();
      }
    } else if (msg.cmd === "refresh") {
      if (state.kairosEnabled) pollKairos(true);
      configGen += 1;
      startTickerStreams();
    }
  } catch (_) {}
});

function shutdown() {
  if (kairosTimer) clearInterval(kairosTimer);
  if (bootFallbackTimer) clearTimeout(bootFallbackTimer);
  clearInterval(tickerFreshTimer);
  teardownTickerStreams();
  process.exit(0);
}

rl.on("close", shutdown);
process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

bootFallbackTimer = setTimeout(() => {
  if (!booted) startAll();
}, 300);
