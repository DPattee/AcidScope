import { wrapKeyTitle } from "./formatting.js";

function escapeXml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function toDataUri(svg: string): string {
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

export interface NowPlayingSvgOptions {
  title: string;
  subtitle?: string;
  jpegBase64?: string | null;
  isLocked: boolean;
  isPaused: boolean;
  ndiEnabled: boolean;
  connected: boolean;
  statusLabel?: string;
}

export function renderNowPlayingSvg(options: NowPlayingSvgOptions): string {
  const lines = wrapKeyTitle(options.title || "AcidScope", 12, 2).split("\n");
  const borderColor = !options.connected
    ? "#FB4F78"
    : options.isLocked
      ? "#FBBF24"
      : options.ndiEnabled
        ? "#F472B6"
        : "#18DCE2";

  const backgroundLayer = options.jpegBase64
    ? `<image href="data:image/jpeg;base64,${options.jpegBase64}" x="0" y="0" width="144" height="144" preserveAspectRatio="xMidYMid slice"/>
       <rect x="0" y="0" width="144" height="144" fill="url(#scrim)"/>`
    : `<rect x="0" y="0" width="144" height="144" fill="url(#bg)"/>
       <path d="M12 72 Q 36 32, 60 72 T 108 72 T 132 72" fill="none" stroke="#18DCE2" stroke-opacity="0.22" stroke-width="4" stroke-linecap="round"/>
       <path d="M12 80 Q 36 112, 60 80 T 108 80 T 132 80" fill="none" stroke="#A970FF" stroke-opacity="0.22" stroke-width="3" stroke-linecap="round"/>`;

  const statusDots: string[] = [];
  let dotX = 126;
  if (!options.connected) {
    statusDots.push(`<circle cx="${dotX}" cy="18" r="6" fill="#FB4F78" stroke="#0F0E1A" stroke-width="2"/>`);
  } else {
    if (options.ndiEnabled) {
      statusDots.push(`<circle cx="${dotX}" cy="18" r="6" fill="#F472B6" stroke="#0F0E1A" stroke-width="2"/>`);
      dotX -= 16;
    }
    if (options.isLocked) {
      statusDots.push(`<circle cx="${dotX}" cy="18" r="6" fill="#FBBF24" stroke="#0F0E1A" stroke-width="2"/>`);
      dotX -= 16;
    }
    if (options.isPaused) {
      statusDots.push(`<circle cx="${dotX}" cy="18" r="6" fill="#A970FF" stroke="#0F0E1A" stroke-width="2"/>`);
    }
  }

  const badgeText = options.statusLabel ?? (!options.connected ? "OFFLINE" : options.isPaused ? "PAUSED" : options.isLocked ? "LOCKED" : "LIVE");
  const badgeColor = !options.connected ? "#FB4F78" : options.isLocked ? "#FBBF24" : options.isPaused ? "#A970FF" : "#18DCE2";

  const titleStartY = lines.length === 1 ? 120 : 106;
  const titleElements = lines
    .map(
      (line, idx) =>
        `<text x="12" y="${titleStartY + idx * 19}" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif" font-size="16" font-weight="700" fill="#F2F6FA">${escapeXml(line)}</text>`,
    )
    .join("");

  const subtitleEl = options.subtitle
    ? `<text x="12" y="88" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif" font-size="11" font-weight="600" fill="#A19EC9">${escapeXml(options.subtitle.slice(0, 18))}</text>`
    : "";

  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" viewBox="0 0 144 144">
    <defs>
      <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0%" stop-color="#171628"/>
        <stop offset="100%" stop-color="#0A141D"/>
      </linearGradient>
      <linearGradient id="scrim" x1="0" y1="0" x2="0" y2="1">
        <stop offset="0%" stop-color="#0F0E1A" stop-opacity="0.45"/>
        <stop offset="45%" stop-color="#0F0E1A" stop-opacity="0.18"/>
        <stop offset="100%" stop-color="#0F0E1A" stop-opacity="0.90"/>
      </linearGradient>
    </defs>
    ${backgroundLayer}
    <rect x="2" y="2" width="140" height="140" rx="14" fill="none" stroke="${borderColor}" stroke-opacity="0.72" stroke-width="3"/>
    <rect x="10" y="10" width="56" height="18" rx="9" fill="#0F0E1A" fill-opacity="0.78" stroke="${badgeColor}" stroke-opacity="0.6" stroke-width="1"/>
    <text x="38" y="22.5" text-anchor="middle" font-family="'SF Mono', Menlo, Consolas, monospace" font-size="10" font-weight="700" fill="${badgeColor}">${escapeXml(badgeText)}</text>
    ${statusDots.join("")}
    ${subtitleEl}
    ${titleElements}
  </svg>`;

  return toDataUri(svg);
}

export interface NdiBadgeSvgOptions {
  enabled: boolean;
  receiverCount: number;
  connected: boolean;
}

export function renderNdiBadgeSvg(options: NdiBadgeSvgOptions): string {
  const safeCount = Math.max(0, Math.round(options.receiverCount));
  const active = options.enabled && options.connected;
  const accent = !options.connected ? "#FB4F78" : active ? "#18DCE2" : "#A19EC9";
  const ringOpacity = active ? "0.85" : "0.35";
  const pillFill = active ? (safeCount > 0 ? "#18DCE2" : "#A970FF") : "#333258";
  const pillText = active ? (safeCount > 0 ? "#091920" : "#F2F6FA") : "#A19EC9";
  const statusText = !options.connected ? "OFFLINE" : active ? "LIVE" : "OFF";
  const rxLabel = `${safeCount} RX`;

  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" viewBox="0 0 144 144">
    <defs>
      <linearGradient id="ndiBg" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0%" stop-color="${active ? "#0E2934" : "#171628"}"/>
        <stop offset="100%" stop-color="#0F0E1A"/>
      </linearGradient>
    </defs>
    <rect x="0" y="0" width="144" height="144" fill="url(#ndiBg)"/>
    <rect x="2" y="2" width="140" height="140" rx="14" fill="none" stroke="${accent}" stroke-opacity="${ringOpacity}" stroke-width="3"/>
    <g transform="translate(72, 46)" fill="none" stroke="${accent}" stroke-width="4" stroke-linecap="round">
      <circle cx="0" cy="0" r="6" fill="${accent}" stroke="none"/>
      <path d="M-16 -12 A 20 20 0 0 0 -16 12" stroke-opacity="${active ? "0.95" : "0.45"}"/>
      <path d="M16 -12 A 20 20 0 0 1 16 12" stroke-opacity="${active ? "0.95" : "0.45"}"/>
      <path d="M-26 -20 A 32 32 0 0 0 -26 20" stroke-opacity="${active ? "0.6" : "0.25"}"/>
      <path d="M26 -20 A 32 32 0 0 1 26 20" stroke-opacity="${active ? "0.6" : "0.25"}"/>
    </g>
    <text x="72" y="88" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif" font-size="22" font-weight="800" fill="#F2F6FA" letter-spacing="1.5">NDI</text>
    <text x="72" y="106" text-anchor="middle" font-family="'SF Mono', Menlo, Consolas, monospace" font-size="11" font-weight="700" fill="${accent}">${escapeXml(statusText)}</text>
    <rect x="30" y="114" width="84" height="20" rx="10" fill="${pillFill}"/>
    <text x="72" y="128" text-anchor="middle" font-family="'SF Mono', Menlo, Consolas, monospace" font-size="11" font-weight="800" fill="${pillText}">${escapeXml(rxLabel)}</text>
  </svg>`;

  return toDataUri(svg);
}

export interface DialStepperSvgOptions {
  label: string;
  valueText: string;
  percent: number;
  accentColor: string;
  mode: "increase" | "decrease" | "reset";
}

export function renderDialStepperSvg(options: DialStepperSvgOptions): string {
  const symbol = options.mode === "increase" ? "+" : options.mode === "decrease" ? "−" : "↺";
  const barWidth = Math.max(0, Math.min(108, Math.round((options.percent / 100) * 108)));

  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" viewBox="0 0 144 144">
    <rect x="0" y="0" width="144" height="144" fill="#171628"/>
    <rect x="2" y="2" width="140" height="140" rx="14" fill="none" stroke="${options.accentColor}" stroke-opacity="0.65" stroke-width="3"/>
    <text x="72" y="28" text-anchor="middle" font-family="'SF Mono', Menlo, Consolas, monospace" font-size="12" font-weight="700" fill="#A19EC9">${escapeXml(options.label.toUpperCase())}</text>
    <text x="72" y="68" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif" font-size="38" font-weight="800" fill="${options.accentColor}">${escapeXml(symbol)}</text>
    <text x="72" y="102" text-anchor="middle" font-family="'SF Mono', Menlo, Consolas, monospace" font-size="22" font-weight="700" fill="#F2F6FA">${escapeXml(options.valueText)}</text>
    <rect x="18" y="118" width="108" height="10" rx="5" fill="#333258"/>
    <rect x="18" y="118" width="${barWidth}" height="10" rx="5" fill="${options.accentColor}"/>
  </svg>`;

  return toDataUri(svg);
}
