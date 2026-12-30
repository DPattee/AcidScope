// Pure Node.js PNG icon generator (zero native deps) for AcidScope Stream Deck plugin.
// Renders anti-aliased SDF shapes in the AcidScope Jazz palette at 1x and @2x resolutions.

import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { deflateSync } from "node:zlib";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const IMGS_DIR = path.resolve(__dirname, "..", "com.acidscope.streamdeck.sdPlugin", "imgs");

const PALETTE = {
  bgDark: [0x0f, 0x0e, 0x1a, 0xff],
  bgSurface: [0x17, 0x16, 0x28, 0xff],
  bezel: [0x33, 0x32, 0x58, 0xff],
  teal: [0x18, 0xdc, 0xe2, 0xff],
  purple: [0xa9, 0x70, 0xff, 0xff],
  pink: [0xf4, 0x72, 0xb6, 0xff],
  amber: [0xfb, 0xbf, 0x24, 0xff],
  danger: [0xfb, 0x4f, 0x78, 0xff],
  light: [0xf2, 0xf6, 0xfa, 0xff],
  muted: [0xa1, 0x9e, 0xc9, 0xff],
  transparent: [0, 0, 0, 0],
};

function clamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

function mix(a, b, t) {
  return [
    a[0] + (b[0] - a[0]) * t,
    a[1] + (b[1] - a[1]) * t,
    a[2] + (b[2] - a[2]) * t,
    a[3] + (b[3] - a[3]) * t,
  ];
}

function blendOver(dst, src, alpha = 1) {
  const sa = clamp((src[3] / 255) * alpha, 0, 1);
  if (sa <= 0) return dst;
  const da = dst[3] / 255;
  const oa = sa + da * (1 - sa);
  if (oa <= 0) return [0, 0, 0, 0];
  return [
    (src[0] * sa + dst[0] * da * (1 - sa)) / oa,
    (src[1] * sa + dst[1] * da * (1 - sa)) / oa,
    (src[2] * sa + dst[2] * da * (1 - sa)) / oa,
    oa * 255,
  ];
}

// Signed distance functions in normalized [0..1] coordinate space.
function sdRoundedBox(px, py, cx, cy, hw, hh, r) {
  const qx = Math.abs(px - cx) - hw + r;
  const qy = Math.abs(py - cy) - hh + r;
  return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
}

function sdCircle(px, py, cx, cy, r) {
  return Math.hypot(px - cx, py - cy) - r;
}

function sdSegment(px, py, ax, ay, bx, by) {
  const pax = px - ax;
  const pay = py - ay;
  const bax = bx - ax;
  const bay = by - ay;
  const h = clamp((pax * bax + pay * bay) / (bax * bax + bay * bay || 1), 0, 1);
  return Math.hypot(pax - bax * h, pay - bay * h);
}

function sdTriangle(px, py, ax, ay, bx, by, cx, cy) {
  const e0x = bx - ax, e0y = by - ay;
  const e1x = cx - bx, e1y = cy - by;
  const e2x = ax - cx, e2y = ay - cy;
  const v0x = px - ax, v0y = py - ay;
  const v1x = px - bx, v1y = py - by;
  const v2x = px - cx, v2y = py - cy;
  const pq0t = clamp((v0x * e0x + v0y * e0y) / (e0x * e0x + e0y * e0y), 0, 1);
  const pq1t = clamp((v1x * e1x + v1y * e1y) / (e1x * e1x + e1y * e1y), 0, 1);
  const pq2t = clamp((v2x * e2x + v2y * e2y) / (e2x * e2x + e2y * e2y), 0, 1);
  const d0 = Math.hypot(v0x - e0x * pq0t, v0y - e0y * pq0t);
  const d1 = Math.hypot(v1x - e1x * pq1t, v1y - e1y * pq1t);
  const d2 = Math.hypot(v2x - e2x * pq2t, v2y - e2y * pq2t);
  const s = Math.sign(e0x * e2y - e0y * e2x);
  const c0 = s * (v0x * e0y - v0y * e0x);
  const c1 = s * (v1x * e1y - v1y * e1x);
  const c2 = s * (v2x * e2y - v2y * e2x);
  const d = Math.min(d0, d1, d2);
  return c0 > 0 && c1 > 0 && c2 > 0 ? -d : d;
}

function strokeAlpha(dist, halfWidth, aa) {
  return clamp((halfWidth - dist) / aa + 0.5, 0, 1);
}

function fillAlpha(dist, aa) {
  return clamp(-dist / aa + 0.5, 0, 1);
}

// CRC32 & PNG encoder
const crcTable = new Uint32Array(256);
for (let i = 0; i < 256; i++) {
  let c = i;
  for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  crcTable[i] = c >>> 0;
}

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = crcTable[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeBuf = Buffer.from(type, "ascii");
  const crcBuf = Buffer.alloc(4);
  crcBuf.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
  return Buffer.concat([len, typeBuf, data, crcBuf]);
}

function encodePng(width, height, rgba) {
  const raw = Buffer.alloc((width * 4 + 1) * height);
  for (let y = 0; y < height; y++) {
    const rowStart = y * (width * 4 + 1);
    raw[rowStart] = 0; // filter None
    rgba.copy(raw, rowStart + 1, y * width * 4, (y + 1) * width * 4);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", deflateSync(raw, { level: 9 })),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
}

function renderIcon(size, shader) {
  const out = Buffer.alloc(size * size * 4);
  const aa = 1.25 / size;
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const px = (x + 0.5) / size;
      const py = (y + 0.5) / size;
      const col = shader(px, py, aa);
      const idx = (y * size + x) * 4;
      out[idx] = Math.round(clamp(col[0], 0, 255));
      out[idx + 1] = Math.round(clamp(col[1], 0, 255));
      out[idx + 2] = Math.round(clamp(col[2], 0, 255));
      out[idx + 3] = Math.round(clamp(col[3], 0, 255));
    }
  }
  return encodePng(size, size, out);
}

function writePair(relPathNoExt, size1x, shader) {
  const full1 = path.join(IMGS_DIR, `${relPathNoExt}.png`);
  const full2 = path.join(IMGS_DIR, `${relPathNoExt}@2x.png`);
  mkdirSync(path.dirname(full1), { recursive: true });
  writeFileSync(full1, renderIcon(size1x, shader));
  writeFileSync(full2, renderIcon(size1x * 2, shader));
}

// Reusable background card for key icons.
function keyBackdrop(px, py, aa, accent, active = false) {
  let col = mix(PALETTE.bgSurface, PALETTE.bgDark, clamp(px * 0.4 + py * 0.6, 0, 1));
  if (active) {
    const glow = Math.max(0, 1 - Math.hypot(px - 0.5, py - 0.5) * 1.45);
    col = blendOver(col, accent, glow * 0.3);
  }
  const box = sdRoundedBox(px, py, 0.5, 0.5, 0.46, 0.46, 0.11);
  const border = strokeAlpha(Math.abs(box), 0.022, aa);
  col = blendOver(col, accent, border * (active ? 0.92 : 0.45));
  return col;
}

// Glyph drawers (in normalized 0..1 space, monochrome-ready).
function drawWaveform(px, py, aa, strokeWidth = 0.055) {
  const pts = [
    [0.12, 0.50], [0.24, 0.50], [0.33, 0.24], [0.46, 0.78],
    [0.57, 0.20], [0.69, 0.72], [0.78, 0.50], [0.88, 0.50],
  ];
  let d = Infinity;
  for (let i = 0; i < pts.length - 1; i++) {
    d = Math.min(d, sdSegment(px, py, pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1]));
  }
  return strokeAlpha(d, strokeWidth, aa);
}

function drawNext(px, py, aa) {
  const t = sdTriangle(px, py, 0.27, 0.26, 0.27, 0.74, 0.65, 0.50);
  const bar = sdRoundedBox(px, py, 0.71, 0.50, 0.045, 0.24, 0.02);
  return Math.max(fillAlpha(t, aa), fillAlpha(bar, aa));
}

function drawPrev(px, py, aa) {
  const t = sdTriangle(px, py, 0.73, 0.26, 0.73, 0.74, 0.35, 0.50);
  const bar = sdRoundedBox(px, py, 0.29, 0.50, 0.045, 0.24, 0.02);
  return Math.max(fillAlpha(t, aa), fillAlpha(bar, aa));
}

function drawRandom(px, py, aa) {
  const s1 = sdSegment(px, py, 0.20, 0.32, 0.78, 0.68);
  const s2 = sdSegment(px, py, 0.20, 0.68, 0.78, 0.32);
  const a1 = sdSegment(px, py, 0.68, 0.24, 0.80, 0.32);
  const a2 = sdSegment(px, py, 0.72, 0.44, 0.80, 0.32);
  const a3 = sdSegment(px, py, 0.68, 0.76, 0.80, 0.68);
  const a4 = sdSegment(px, py, 0.72, 0.56, 0.80, 0.68);
  return strokeAlpha(Math.min(s1, s2, a1, a2, a3, a4), 0.045, aa);
}

function drawPresetStar(px, py, aa) {
  const d1 = sdSegment(px, py, 0.50, 0.18, 0.50, 0.82);
  const d2 = sdSegment(px, py, 0.18, 0.50, 0.82, 0.50);
  const d3 = sdSegment(px, py, 0.28, 0.28, 0.72, 0.72);
  const d4 = sdSegment(px, py, 0.72, 0.28, 0.28, 0.72);
  const ring = Math.abs(sdCircle(px, py, 0.5, 0.5, 0.16)) - 0.02;
  return Math.max(strokeAlpha(Math.min(d1, d2, d3, d4), 0.036, aa), strokeAlpha(ring, 0.026, aa));
}

function drawLock(px, py, aa, locked = true) {
  const body = sdRoundedBox(px, py, 0.5, 0.58, 0.24, 0.19, 0.05);
  const shackleOuter = sdCircle(px, py, 0.5, 0.36, 0.15);
  let shackle = Math.abs(shackleOuter) - 0.038;
  if (py > 0.42) shackle = Infinity;
  const legL = sdSegment(px, py, 0.35, 0.36, 0.35, 0.44);
  const legR = sdSegment(px, py, 0.65, 0.36, 0.65, locked ? 0.44 : 0.31);
  return Math.max(fillAlpha(body, aa), strokeAlpha(Math.min(shackle, legL, legR), 0.038, aa));
}

function drawPlayPause(px, py, aa, paused = false) {
  if (paused) {
    const b1 = sdRoundedBox(px, py, 0.37, 0.50, 0.08, 0.24, 0.03);
    const b2 = sdRoundedBox(px, py, 0.63, 0.50, 0.08, 0.24, 0.03);
    return Math.max(fillAlpha(b1, aa), fillAlpha(b2, aa));
  }
  return fillAlpha(sdTriangle(px, py, 0.34, 0.24, 0.34, 0.76, 0.75, 0.50), aa);
}

function drawSpeaker(px, py, aa, muted = false) {
  const box = sdRoundedBox(px, py, 0.28, 0.50, 0.08, 0.12, 0.02);
  const cone = sdTriangle(px, py, 0.28, 0.50, 0.52, 0.26, 0.52, 0.74);
  let a = Math.max(fillAlpha(box, aa), fillAlpha(cone, aa));
  if (muted) {
    const x1 = sdSegment(px, py, 0.62, 0.38, 0.82, 0.62);
    const x2 = sdSegment(px, py, 0.82, 0.38, 0.62, 0.62);
    a = Math.max(a, strokeAlpha(Math.min(x1, x2), 0.036, aa));
  } else {
    const w1 = px > 0.56 ? Math.abs(sdCircle(px, py, 0.48, 0.50, 0.18)) : Infinity;
    const w2 = px > 0.62 ? Math.abs(sdCircle(px, py, 0.48, 0.50, 0.30)) : Infinity;
    a = Math.max(a, strokeAlpha(Math.min(w1, w2), 0.032, aa));
  }
  return a;
}

function drawPower(px, py, aa) {
  const stem = sdSegment(px, py, 0.5, 0.20, 0.5, 0.46);
  const angle = Math.atan2(py - 0.52, px - 0.5);
  const inGap = angle > -Math.PI / 2 - 0.55 && angle < -Math.PI / 2 + 0.55;
  const ring = inGap ? Infinity : Math.abs(sdCircle(px, py, 0.5, 0.52, 0.25));
  return strokeAlpha(Math.min(stem, ring), 0.048, aa);
}

function drawDisplay(px, py, aa) {
  const frame = Math.abs(sdRoundedBox(px, py, 0.5, 0.46, 0.31, 0.21, 0.04));
  const stand = sdSegment(px, py, 0.5, 0.67, 0.5, 0.78);
  const base = sdSegment(px, py, 0.34, 0.78, 0.66, 0.78);
  return strokeAlpha(Math.min(frame, stand, base), 0.038, aa);
}

function drawBroadcast(px, py, aa) {
  const dot = sdCircle(px, py, 0.5, 0.5, 0.08);
  const inVert = Math.abs(px - 0.5) < 0.08;
  const r1 = inVert ? Infinity : Math.abs(sdCircle(px, py, 0.5, 0.5, 0.21));
  const r2 = inVert ? Infinity : Math.abs(sdCircle(px, py, 0.5, 0.5, 0.34));
  return Math.max(fillAlpha(dot, aa), strokeAlpha(Math.min(r1, r2), 0.034, aa));
}

function drawDial(px, py, aa, markerAngle = -0.6) {
  const ring = Math.abs(sdCircle(px, py, 0.5, 0.5, 0.28));
  const mx = 0.5 + Math.cos(markerAngle) * 0.16;
  const my = 0.5 + Math.sin(markerAngle) * 0.16;
  const needle = sdSegment(px, py, 0.5, 0.5, mx, my);
  const t1 = sdCircle(px, py, 0.22, 0.26, 0.035);
  const t2 = sdCircle(px, py, 0.50, 0.14, 0.035);
  const t3 = sdCircle(px, py, 0.78, 0.26, 0.035);
  return Math.max(
    strokeAlpha(Math.min(ring, needle), 0.042, aa),
    fillAlpha(Math.min(t1, t2, t3), aa),
  );
}

function drawClock(px, py, aa) {
  const ring = Math.abs(sdCircle(px, py, 0.5, 0.5, 0.30));
  const h1 = sdSegment(px, py, 0.5, 0.5, 0.5, 0.30);
  const h2 = sdSegment(px, py, 0.5, 0.5, 0.66, 0.56);
  return strokeAlpha(Math.min(ring, h1, h2), 0.04, aa);
}

function listIcon(glyph) {
  return (px, py, aa) => {
    const a = glyph(px, py, aa);
    return [PALETTE.light[0], PALETTE.light[1], PALETTE.light[2], a * 255];
  };
}

function keyIcon(glyph, accent, active = false) {
  return (px, py, aa) => {
    let col = keyBackdrop(px, py, aa, accent, active);
    const a = glyph(px, py, aa);
    const fg = active ? accent : PALETTE.light;
    col = blendOver(col, fg, a);
    return col;
  };
}

// 1. Plugin icon (256 + 512)
writePair("plugin/icon", 256, (px, py, aa) => {
  const grad = mix(PALETTE.bgSurface, PALETTE.bgDark, py);
  const swoosh1 = sdSegment(px, py, -0.05, 0.80, 1.05, 0.58);
  const swoosh2 = sdSegment(px, py, -0.05, 0.90, 1.05, 0.68);
  let col = grad;
  col = blendOver(col, PALETTE.purple, strokeAlpha(swoosh1, 0.05, aa) * 0.55);
  col = blendOver(col, PALETTE.pink, strokeAlpha(swoosh2, 0.04, aa) * 0.45);
  const ring = Math.abs(sdCircle(px, py, 0.5, 0.48, 0.36));
  col = blendOver(col, PALETTE.teal, strokeAlpha(ring, 0.025, aa) * 0.75);
  const wave = drawWaveform(px, py, aa, 0.038);
  col = blendOver(col, PALETTE.teal, wave);
  return col;
});

// 2. Category icon (28 + 56)
writePair("plugin/category", 28, listIcon((px, py, aa) => drawWaveform(px, py, aa, 0.06)));

// 3. Action icons (list icon 20x20 + key icon(s) 72x72)
const actions = [
  { name: "preset-next", list: drawNext, key: drawNext, accent: PALETTE.teal },
  { name: "preset-prev", list: drawPrev, key: drawPrev, accent: PALETTE.teal },
  { name: "preset-random", list: drawRandom, key: drawRandom, accent: PALETTE.purple },
  { name: "preset-select", list: drawPresetStar, key: drawPresetStar, accent: PALETTE.teal, toggle: true, keyOn: drawPresetStar, accentOn: PALETTE.amber },
  { name: "now-playing", list: (px, py, aa) => drawWaveform(px, py, aa, 0.055), key: (px, py, aa) => drawWaveform(px, py, aa, 0.042), accent: PALETTE.teal },
  { name: "playback-lock", list: (px, py, aa) => drawLock(px, py, aa, true), key: (px, py, aa) => drawLock(px, py, aa, false), keyOn: (px, py, aa) => drawLock(px, py, aa, true), accent: PALETTE.muted, accentOn: PALETTE.amber, toggle: true },
  { name: "playback-pause", list: (px, py, aa) => drawPlayPause(px, py, aa, true), key: (px, py, aa) => drawPlayPause(px, py, aa, false), keyOn: (px, py, aa) => drawPlayPause(px, py, aa, true), accent: PALETTE.teal, accentOn: PALETTE.purple, toggle: true },
  { name: "audio-mute", list: (px, py, aa) => drawSpeaker(px, py, aa, true), key: (px, py, aa) => drawSpeaker(px, py, aa, false), keyOn: (px, py, aa) => drawSpeaker(px, py, aa, true), accent: PALETTE.teal, accentOn: PALETTE.danger, toggle: true },
  { name: "visualizer-power", list: drawPower, key: drawPower, keyOn: drawPower, accent: PALETTE.muted, accentOn: PALETTE.teal, toggle: true },
  { name: "output-local", list: drawDisplay, key: drawDisplay, keyOn: drawDisplay, accent: PALETTE.muted, accentOn: PALETTE.teal, toggle: true },
  { name: "output-ndi", list: drawBroadcast, key: drawBroadcast, keyOn: drawBroadcast, accent: PALETTE.muted, accentOn: PALETTE.pink, toggle: true },
  { name: "dial-beat-sensitivity", list: (px, py, aa) => drawDial(px, py, aa, -0.7), key: (px, py, aa) => drawDial(px, py, aa, -0.7), accent: PALETTE.pink },
  { name: "dial-preset-duration", list: drawClock, key: drawClock, accent: PALETTE.teal },
];

for (const a of actions) {
  writePair(`actions/${a.name}/icon`, 20, listIcon(a.list));
  if (a.toggle) {
    writePair(`actions/${a.name}/off`, 72, keyIcon(a.key, a.accent, false));
    writePair(`actions/${a.name}/on`, 72, keyIcon(a.keyOn ?? a.key, a.accentOn ?? a.accent, true));
  } else {
    writePair(`actions/${a.name}/key`, 72, keyIcon(a.key, a.accent, false));
  }
}

console.log(`Generated AcidScope Stream Deck icons in ${IMGS_DIR}`);
