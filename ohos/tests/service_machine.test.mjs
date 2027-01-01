import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

const machine = await loadEts('ohos/entry/src/main/ets/service/ServiceMachine.ets', {
  '@kit.BasicServicesKit': `
    export class BusinessError extends Error {}
    export const commonEventManager = {
      Support: {},
      createSubscriber: () => Promise.resolve({}),
      subscribe() {},
      unsubscribe() {},
    };
    export const power = { isActive: () => true };
  `,
  '@kit.CoreFileKit': `
    export const fileIo = {
      OpenMode: { CREATE: 0o100, WRITE_ONLY: 0o1, APPEND: 0o2000 },
      accessSync: () => false,
      statSync: () => ({ size: 0, mtime: 0 }),
      readTextSync: () => '',
      openSync: () => ({ fd: 0 }),
      writeSync: () => 0,
      closeSync() {},
    };
  `,
  '@kit.NetworkKit': `
    export const vpnExtension = {};
  `,
  'core': `
    export function closeSession() {}
    export function initDiagnostics() { return 0; }
    export function openSession() { return 0; }
    export function send() { return false; }
    export function start() { return 0; }
  `,
  '../core/CoreOperations': `
    export class CoreOperations {
      constructor() {}
    }
  `,
  '../core/CoreClient': `
    export class WatchHandle {
      close() {}
    }
  `,
  '../models/State': `
    export class RunId {
      constructor(generation, serial) {
        this.generation = generation;
        this.serial = serial;
      }
      equals(other) {
        return other !== null && other.generation === this.generation && other.serial === this.serial;
      }
    }
    export class RunObservation {
      constructor(options, startedAt) {
        this.options = options;
        this.startedAt = startedAt;
      }
    }
    export class SharedState {
      constructor() {}
    }
    export class VpnOptions {
      constructor() {}
    }
  `,
  './TunConfig': `
    export function buildVpnConfig() { return { config: {}, addresses: {} }; }
    export function tunMtuOf() { return 1400; }
  `,
  './NetworkObserver': `
    export class NetworkObserver {
      constructor() {}
      start() {}
      stop() {}
    }
  `,
  './TrafficNotifier': `
    export class TrafficNotifier {
      constructor() {}
    }
  `,
  '../utils/Protocol': `
    export const ACTION_DISCONNECT_VPN = 'com.follow.clash.action.DISCONNECT_VPN';
    export const PACKAGE_NAME = 'com.follow.clash';
  `,
  '../utils/Log': `
    export function logInfo() {}
    export function logWarn() {}
    export function logError() {}
    export function errorMessage(error) {
      return error instanceof Error ? error.message : String(error);
    }
  `,
  '../utils/Files': `
    export function closeDescriptor() {}
    export function fileExists() { return false; }
    export function listFiles() { return []; }
    export function makeDirectory() {}
    export function readTextFile() { return ''; }
    export function removeDirectory() {}
    export function removeFile() {}
    export function renameFile() {}
    export function writeTextFile() {}
  `,
});

const { serviceStateOf, serviceSettled, commandOwner } = machine;

test('serviceStateOf derives STARTED, STARTING, STOPPING, STOPPED and lets a transition win', () => {
  assert.equal(serviceStateOf('STARTING', false, false, false), 'STARTING');
  assert.equal(serviceStateOf('STOPPING', true, true, true), 'STOPPING');
  assert.equal(serviceStateOf(null, true, false, true), 'STARTED');
  assert.equal(serviceStateOf(null, false, true, true), 'STARTING');
  assert.equal(serviceStateOf(null, false, true, false), 'STARTING');
  assert.equal(serviceStateOf(null, false, false, true), 'STOPPING');
  assert.equal(serviceStateOf(null, false, false, false), 'STOPPED');
  assert.equal(serviceStateOf(null, true, true, false), 'STARTED');
});

test('serviceSettled only settles a live STARTED run or a fully idle STOPPED one', () => {
  assert.equal(serviceSettled('STARTED', true, true, null, 2), true);
  assert.equal(serviceSettled('STARTED', false, true, null, 2), false);
  assert.equal(serviceSettled('STOPPED', false, false, null, 0), true);
  assert.equal(serviceSettled('STOPPED', false, false, null, 1), false);
  assert.equal(serviceSettled('STOPPED', false, true, null, 0), false);
  assert.equal(serviceSettled('STOPPED', false, false, 'STOPPING', 0), false);
  assert.equal(serviceSettled('STARTING', true, true, null, 0), false);
  assert.equal(serviceSettled('STOPPING', false, false, null, 0), false);
});

test('commandOwner ignores offered or detached commands and prefers control', () => {
  assert.equal(commandOwner('offered', true, 1, 2), null);
  assert.equal(commandOwner('submitted', false, 1, 2), null);
  assert.equal(commandOwner('preparing', false, null, 4), null);
  assert.equal(commandOwner('submitted', true, 7, 2), 7);
  assert.equal(commandOwner('preparing', true, 0, 2), 0);
  assert.equal(commandOwner('submitted', true, null, 3), 3);
  assert.equal(commandOwner('preparing', true, null, 4), 4);
});

test('state transitions cover start, live, pause and stop without overlapping settle states', () => {
  const flow = [
    { transition: null, live: false, requested: false, runtime: false, expected: 'STOPPED' },
    { transition: 'STARTING', live: false, requested: true, runtime: false, expected: 'STARTING' },
    { transition: null, live: true, requested: true, runtime: true, expected: 'STARTED' },
    { transition: 'STOPPING', live: true, requested: false, runtime: true, expected: 'STOPPING' },
    { transition: null, live: false, requested: false, runtime: true, expected: 'STOPPING' },
    { transition: null, live: false, requested: false, runtime: false, expected: 'STOPPED' },
  ];
  for (const step of flow) {
    const state = serviceStateOf(step.transition, step.live, step.requested, step.runtime);
    assert.equal(state, step.expected);
    const settled = serviceSettled(state, step.live, step.runtime, step.transition, 0);
    assert.equal(settled, state === 'STOPPED' || (state === 'STARTED' && step.live));
  }
});
