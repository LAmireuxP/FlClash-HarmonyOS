import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

const diagnostics = await loadEts(
  'ohos/entry/src/main/ets/utils/Diagnostics.ets',
  {},
);

const {
  FreshCrashTracker,
  latestCrashInfo,
  parseCrashTimestampMs,
  sanitizeDiagnosticLine,
} = diagnostics;

const crashLine = (ts, extra = '') =>
  `[CRASH] ts=${ts} signal=11 code=1 addr=0x0 pc=0x1234 lr=0x5678 comm=libconcord.so${extra}`;

test('parseCrashTimestampMs reads the ts field of a crash line', () => {
  assert.equal(parseCrashTimestampMs(crashLine(1767196800000)), 1767196800000);
  assert.equal(
    parseCrashTimestampMs('[CRASH] ts=42 signal=6 code=0 addr=0x0 pc=0x0 lr=0x0 comm=core'),
    42,
  );
  assert.equal(
    parseCrashTimestampMs('[CRASH] signal=11 code=1 addr=0x0 pc=0x0 lr=0x0 comm=core'),
    null,
  );
  assert.equal(parseCrashTimestampMs('[CRASH] ts=0 signal=11'), null);
  assert.equal(parseCrashTimestampMs('[VPN] tun failed ts=99'), 99);
  assert.equal(parseCrashTimestampMs('[VPN] tun failed'), null);
});

test('latestCrashInfo falls back to the given timestamp for legacy lines', () => {
  const lines = [
    '[VPN] starting',
    '[CRASH] signal=11 code=1 addr=0x0 pc=0x1 lr=0x2 comm=libconcord.so',
  ];
  const summary = latestCrashInfo(lines, 1700000000000);
  assert.equal(summary.crashCount, 1);
  assert.equal(summary.hasTimestamp, false);
  assert.equal(summary.timestampMs, 1700000000000);
  assert.equal(
    summary.latestLine,
    '[CRASH] signal=11 code=1 addr=0x0 pc=0x1 lr=0x2 comm=libconcord.so',
  );
});

test('latestCrashInfo uses the crash ts and ignores later [VPN] log lines', () => {
  const crashTs = 1767196800000;
  const lines = [
    crashLine(1767196700000),
    '[VPN] tun setup failed',
    crashLine(crashTs),
    '[VPN] extension stopped',
  ];
  const summary = latestCrashInfo(lines, 1999999999000);
  assert.equal(summary.crashCount, 2);
  assert.equal(summary.hasTimestamp, true);
  assert.equal(summary.timestampMs, crashTs);
  assert.equal(summary.latestLine, crashLine(crashTs));
  assert.equal(latestCrashInfo(['[VPN] only logs'], 1999999999000).crashCount, 0);
  assert.equal(latestCrashInfo(['[VPN] only logs'], 1999999999000).timestampMs, 0);
});

test('FreshCrashTracker filters crashes older than the current process start', () => {
  const startedAt = 1767196800000;
  const tracker = new FreshCrashTracker(startedAt);
  const oldLines = [
    crashLine(startedAt - 60000),
    '[VPN] tun setup failed',
  ];
  assert.equal(tracker.report(oldLines, startedAt + 1000), '');
  assert.equal(tracker.report(oldLines, startedAt + 1000), '');
});

test('FreshCrashTracker reports a new crash once and ignores repeated disconnects', () => {
  const startedAt = 1767196800000;
  const tracker = new FreshCrashTracker(startedAt);
  const crashTs = startedAt + 5000;
  const lines = [
    '[VPN] starting',
    crashLine(crashTs),
    '[VPN] tun setup failed',
  ];
  const first = tracker.report(lines, crashTs + 100);
  assert.equal(first, crashLine(crashTs));
  assert.equal(tracker.report(lines, crashTs + 200), '');
  assert.equal(tracker.report(lines, crashTs + 900), '');

  const secondTs = startedAt + 9000;
  const more = [...lines, crashLine(secondTs)];
  assert.equal(tracker.report(more, secondTs + 100), crashLine(secondTs));
  assert.equal(tracker.report(more, secondTs + 200), '');
});

test('FreshCrashTracker sanitizes paths and truncates long lines', () => {
  const startedAt = 1000;
  const tracker = new FreshCrashTracker(startedAt);
  const longComm = 'a'.repeat(60);
  const lines = [
    `[CRASH] ts=2000 signal=11 code=1 addr=0x0 pc=0x0 lr=0x0 comm=${longComm} /data/storage/el1/secret`,
  ];
  const tail = tracker.report(lines, 0);
  assert.ok(!tail.includes('/data/storage/el1/secret'));
  assert.ok(tail.includes('<path>'));
  assert.ok(tail.length <= 160);
  assert.equal(sanitizeDiagnosticLine('a /tmp/x y'), 'a <path> y');
});
