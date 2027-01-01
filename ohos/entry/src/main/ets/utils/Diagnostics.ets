export const CRASH_PREFIX = '[CRASH';
export const DIAG_LINE_MAX = 160;

export interface CrashSummary {
  crashCount: number;
  latestLine: string;
  timestampMs: number;
  hasTimestamp: boolean;
}

export function sanitizeDiagnosticLine(
  line: string,
  maxLength: number = DIAG_LINE_MAX,
): string {
  let value = line.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
  value = value.replace(/\/[^\s"']+/g, '<path>');
  if (value.length > maxLength) {
    value = value.substring(0, maxLength);
  }
  return value;
}

export function parseCrashTimestampMs(line: string): number | null {
  const match = line.match(/\bts=(\d+)\b/);
  if (match === null) {
    return null;
  }
  const value = Number(match[1]);
  if (!Number.isFinite(value) || value <= 0) {
    return null;
  }
  return value;
}

export function latestCrashInfo(
  lines: string[],
  fallbackTimestampMs: number,
): CrashSummary {
  let crashCount = 0;
  let latestLine = '';
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.indexOf(CRASH_PREFIX) !== 0) {
      continue;
    }
    crashCount++;
    latestLine = line;
  }
  if (crashCount === 0) {
    return {
      crashCount: 0,
      latestLine: '',
      timestampMs: 0,
      hasTimestamp: false,
    };
  }
  const parsed = parseCrashTimestampMs(latestLine);
  if (parsed !== null) {
    return {
      crashCount: crashCount,
      latestLine: latestLine,
      timestampMs: parsed,
      hasTimestamp: true,
    };
  }
  return {
    crashCount: crashCount,
    latestLine: latestLine,
    timestampMs: fallbackTimestampMs,
    hasTimestamp: false,
  };
}

export class FreshCrashTracker {
  private readonly startedAtMs: number;
  private reportedSignature: string = '';

  constructor(startedAtMs: number) {
    this.startedAtMs = startedAtMs;
  }

  report(
    lines: string[],
    fallbackTimestampMs: number,
    maxLines: number = 1,
  ): string {
    const summary = latestCrashInfo(lines, fallbackTimestampMs);
    if (summary.crashCount === 0 || summary.latestLine.length === 0) {
      return '';
    }
    if (summary.timestampMs <= 0 || summary.timestampMs < this.startedAtMs) {
      return '';
    }
    const signature = `${summary.crashCount}\n${summary.latestLine}`;
    if (signature === this.reportedSignature) {
      return '';
    }
    this.reportedSignature = signature;
    const tails: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].indexOf(CRASH_PREFIX) === 0) {
        tails.push(sanitizeDiagnosticLine(lines[i]));
      }
    }
    if (tails.length > maxLines) {
      tails.splice(0, tails.length - maxLines);
    }
    return tails.join(' | ');
  }
}
