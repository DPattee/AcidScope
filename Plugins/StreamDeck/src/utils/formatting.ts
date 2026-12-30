export function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) return min;
  return Math.min(max, Math.max(min, value));
}

export function roundTo(value: number, decimals: number): number {
  const factor = Math.pow(10, decimals);
  return Math.round(value * factor) / factor;
}

export function toPercent(value: number, min: number, max: number): number {
  if (max <= min) return 0;
  return Math.round(clamp(((value - min) / (max - min)) * 100, 0, 100));
}

export function wrapKeyTitle(text: string, maxCharsPerLine = 10, maxLines = 2): string {
  const cleaned = text.trim().replace(/\s+/g, " ");
  if (!cleaned) {
    return "";
  }

  const words = cleaned.split(" ");
  const lines: string[] = [];
  let current = "";

  for (const word of words) {
    if (lines.length >= maxLines) {
      break;
    }
    const candidate = current ? `${current} ${word}` : word;
    if (candidate.length <= maxCharsPerLine) {
      current = candidate;
      continue;
    }

    if (current) {
      lines.push(current);
      current = "";
      if (lines.length >= maxLines) {
        break;
      }
    }

    if (word.length <= maxCharsPerLine) {
      current = word;
    } else {
      lines.push(`${word.slice(0, Math.max(1, maxCharsPerLine - 1))}…`);
      current = "";
    }
  }

  if (current && lines.length < maxLines) {
    lines.push(current);
  }

  // Add ellipsis if words remained unwrapped.
  const joinedCount = lines.join(" ").replace(/…/g, "").trim().split(/\s+/).filter(Boolean).length;
  if (lines.length === maxLines && joinedCount < words.length) {
    const last = lines[maxLines - 1];
    if (!last.endsWith("…")) {
      lines[maxLines - 1] =
        last.length >= maxCharsPerLine
          ? `${last.slice(0, Math.max(1, maxCharsPerLine - 1))}…`
          : `${last}…`;
    }
  }

  return lines.join("\n");
}

export function formatBeatSensitivity(value: number): string {
  return `${roundTo(clamp(value, 0, 5), 2).toFixed(1)}x`;
}

export function formatPresetDuration(seconds: number): string {
  const safe = Math.max(1, Math.round(seconds));
  if (safe >= 120 && safe % 60 === 0) {
    return `${safe / 60}m`;
  }
  if (safe >= 60) {
    const mins = Math.floor(safe / 60);
    const rem = safe % 60;
    return rem === 0 ? `${mins}m` : `${mins}m${rem}s`;
  }
  return `${safe}s`;
}

export function formatNdiTitle(enabled: boolean, receiverCount: number): string {
  if (!enabled) {
    return "NDI OFF";
  }
  const safeCount = Math.max(0, Math.round(receiverCount));
  return `NDI LIVE\n${safeCount} RX`;
}
