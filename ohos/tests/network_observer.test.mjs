import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

let active = null;

const connectionStub = {
  NetBearType: {
    BEARER_CELLULAR: 0,
    BEARER_WIFI: 1,
    BEARER_BLUETOOTH: 2,
    BEARER_ETHERNET: 3,
    BEARER_VPN: 4,
  },
  NetCap: {
    NET_CAPABILITY_INTERNET: 12,
    NET_CAPABILITY_VALIDATED: 16,
  },
  createNetConnection() {
    return active.createNetConnection();
  },
  getNetCapabilitiesSync(handle) {
    return active.getNetCapabilitiesSync(handle);
  },
  getConnectionPropertiesSync(handle) {
    return active.getConnectionPropertiesSync(handle);
  },
  getAllNetsSync() {
    return active.getAllNetsSync();
  },
};
globalThis.__connectionStub = connectionStub;

const observerModule = await loadEts('ohos/entry/src/main/ets/service/NetworkObserver.ets', {
  '@kit.NetworkKit': `
    export const connection = globalThis.__connectionStub;
    export const vpnExtension = {};
  `,
  '../models/Network': `
    export class Network {
      constructor() {
        this.bearerTypes = [];
        this.networkCap = [];
        this.dnses = [];
      }
    }
  `,
  '../core/CoreOperations': `
    export class CoreOperations {
      constructor() {}
    }
  `,
  '../utils/Log': `
    export function logInfo() {}
    export function logWarn() {}
    export function logError() {}
    export function errorMessage(error) {
      return error instanceof Error ? error.message : String(error);
    }
  `,
});

const {
  NetworkObserver,
  UpdateCoalescer,
  BackoffRetry,
  unusableDnsAddress,
  sameDnsList,
  classifyNetworkChange,
  networkRankOf,
  UPDATE_WINDOW_MILLIS,
  UPDATE_MAX_WAIT_MILLIS,
  RETRY_DELAYS_MILLIS,
  CHANGE_NONE,
  CHANGE_DNS,
  CHANGE_INTERFACE,
  CHANGE_DISCONNECTED,
} = observerModule;

function createClock() {
  let now = 1000;
  let nextId = 1;
  const timers = new Map();
  return {
    now() {
      return now;
    },
    setTimeout(fn, delay) {
      const id = nextId++;
      const ms = typeof delay === 'number' && delay > 0 ? delay : 0;
      timers.set(id, { id, fn, delay: ms, at: now + ms });
      return id;
    },
    clearTimeout(id) {
      timers.delete(id);
    },
    advance(ms) {
      now += ms;
    },
    pending() {
      return [...timers.values()].sort((left, right) => left.at - right.at);
    },
    delays() {
      return [...timers.values()].map((timer) => timer.delay);
    },
    runNext() {
      const list = [...timers.values()].sort((left, right) => left.at - right.at);
      assert.ok(list.length > 0, 'expected a pending timer');
      const timer = list[0];
      timers.delete(timer.id);
      if (timer.at > now) {
        now = timer.at;
      }
      timer.fn();
    },
  };
}

function withClock(clock, run) {
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  const realNow = Date.now;
  globalThis.setTimeout = (fn, delay) => clock.setTimeout(fn, delay);
  globalThis.clearTimeout = (id) => clock.clearTimeout(id);
  Date.now = () => clock.now();
  try {
    run();
  } finally {
    globalThis.setTimeout = realSetTimeout;
    globalThis.clearTimeout = realClearTimeout;
    Date.now = realNow;
  }
}

function createHarness() {
  const nets = new Map();
  const connections = [];
  return {
    nets,
    connections,
    addNet(netId, config) {
      nets.set(netId, config);
      return { netId };
    },
    createNetConnection() {
      const conn = {
        listeners: new Map(),
        on(event, cb) {
          conn.listeners.set(event, cb);
        },
        emit(event, payload) {
          const cb = conn.listeners.get(event);
          if (cb) {
            cb(payload);
          }
        },
        register(cb) {
          conn.registerCallback = cb;
        },
        unregister(cb) {
          if (cb) {
            cb(undefined);
          }
        },
      };
      connections.push(conn);
      return conn;
    },
    getNetCapabilitiesSync(handle) {
      const net = nets.get(handle.netId);
      return {
        bearerTypes: net === undefined ? [] : net.bearerTypes,
        networkCap: net === undefined ? [] : net.networkCap,
      };
    },
    getConnectionPropertiesSync(handle) {
      const net = nets.get(handle.netId);
      return { dnses: net === undefined ? [] : net.dnses };
    },
    getAllNetsSync() {
      return [...nets.keys()].map((netId) => ({ netId }));
    },
  };
}

function startObserver(observer, harness) {
  observer.start();
  const conn = harness.connections[harness.connections.length - 1];
  conn.registerCallback(undefined);
  return conn;
}

test('unusableDnsAddress rejects empty, wildcard and TUN DNS only', () => {
  for (const address of ['', '0.0.0.0', '::', '198.18.0.2', 'fdfe:dcba:9876::2']) {
    assert.equal(unusableDnsAddress(address), true, address);
  }
  for (const address of ['8.8.8.8', '1.1.1.1', '2001:4860:4860::8888', '192.168.1.1']) {
    assert.equal(unusableDnsAddress(address), false, address);
  }
});

test('sameDnsList compares order and length', () => {
  assert.equal(sameDnsList([], []), true);
  assert.equal(sameDnsList(['a:53'], ['a:53']), true);
  assert.equal(sameDnsList(['a:53'], ['b:53']), false);
  assert.equal(sameDnsList(['a:53'], ['a:53', 'b:53']), false);
});

test('networkRankOf prefers validated internet, ethernet then wifi, and drops VPN bearers', () => {
  const { NetBearType, NetCap } = connectionStub;
  const validated = networkRankOf(
    [NetBearType.BEARER_WIFI],
    [NetCap.NET_CAPABILITY_INTERNET, NetCap.NET_CAPABILITY_VALIDATED],
  );
  const ethernet = networkRankOf([NetBearType.BEARER_ETHERNET], [NetCap.NET_CAPABILITY_INTERNET]);
  const wifi = networkRankOf([NetBearType.BEARER_WIFI], []);
  const cellular = networkRankOf([NetBearType.BEARER_CELLULAR], []);
  const bluetooth = networkRankOf([NetBearType.BEARER_BLUETOOTH], []);
  assert.equal(networkRankOf([NetBearType.BEARER_VPN], [NetCap.NET_CAPABILITY_VALIDATED]), -1);
  assert.equal(networkRankOf([NetBearType.BEARER_WIFI, NetBearType.BEARER_VPN], []), -1);
  assert.ok(validated > ethernet);
  assert.ok(ethernet > wifi);
  assert.ok(wifi > cellular);
  assert.ok(cellular > bluetooth);
  assert.equal(validated, 113);
  assert.equal(ethernet, 14);
});

test('classifyNetworkChange separates DNS-only, interface switch, disconnect and reconnect', () => {
  const dns = ['8.8.8.8:53'];
  assert.equal(classifyNetworkChange(1, dns, 1, dns, false), CHANGE_NONE);
  assert.equal(classifyNetworkChange(1, dns, 1, ['9.9.9.9:53'], false), CHANGE_DNS);
  assert.equal(classifyNetworkChange(1, dns, 2, dns, false), CHANGE_INTERFACE);
  assert.equal(classifyNetworkChange(1, dns, 1, dns, true), CHANGE_INTERFACE);
  assert.equal(classifyNetworkChange(1, dns, -1, [], false), CHANGE_DISCONNECTED);
  assert.equal(classifyNetworkChange(-1, [], -1, [], false), CHANGE_NONE);
  assert.equal(classifyNetworkChange(-1, [], 5, dns, false), CHANGE_DNS);
});

test('UpdateCoalescer merges for 500ms and forces a flush at 1500ms', () => {
  assert.equal(UPDATE_WINDOW_MILLIS, 500);
  assert.equal(UPDATE_MAX_WAIT_MILLIS, 1500);
  const coalescer = new UpdateCoalescer();
  assert.equal(coalescer.pending(), false);
  assert.equal(coalescer.dueAt(), -1);
  assert.equal(coalescer.dueNow(1000), false);

  assert.equal(coalescer.request(1000), 1500);
  assert.equal(coalescer.pending(), true);
  assert.equal(coalescer.dueNow(1499), false);
  assert.equal(coalescer.dueNow(1500), true);

  assert.equal(coalescer.request(1100), 1600);
  assert.equal(coalescer.request(1200), 1700);
  assert.equal(coalescer.request(2300), 2500);
  assert.equal(coalescer.request(2600), 2500);
  assert.equal(coalescer.dueNow(2500), true);

  coalescer.reset();
  assert.equal(coalescer.pending(), false);
  assert.equal(coalescer.request(5000), 5500);
});

test('BackoffRetry walks 1s, 3s, 10s, then stays exhausted until reset', () => {
  assert.deepEqual(RETRY_DELAYS_MILLIS, [1000, 3000, 10000]);
  const retry = new BackoffRetry();
  assert.equal(retry.exhausted(), false);
  assert.equal(retry.next(), 1000);
  assert.equal(retry.exhausted(), false);
  assert.equal(retry.next(), 3000);
  assert.equal(retry.next(), 10000);
  assert.equal(retry.exhausted(), true);
  assert.equal(retry.attempts(), 3);
  assert.equal(retry.next(), null);
  assert.equal(retry.next(), null);
  retry.reset();
  assert.equal(retry.exhausted(), false);
  assert.equal(retry.attempts(), 0);
  assert.equal(retry.next(), 1000);

  const immediate = new BackoffRetry([]);
  assert.equal(immediate.exhausted(), true);
  assert.equal(immediate.next(), null);
});

test('NetworkObserver bounds retries and re-probes on a new network event', () => {
  const clock = createClock();
  withClock(clock, () => {
    const harness = createHarness();
    active = harness;
    harness.addNet(10, {
      bearerTypes: [connectionStub.NetBearType.BEARER_WIFI],
      networkCap: [
        connectionStub.NetCap.NET_CAPABILITY_INTERNET,
        connectionStub.NetCap.NET_CAPABILITY_VALIDATED,
      ],
      dnses: [{ address: '8.8.8.8', family: 1 }],
    });
    const calls = [];
    const core = {
      updateNetwork(dns, changed) {
        calls.push({ dns, changed });
        return false;
      },
    };
    const observer = new NetworkObserver(core);
    const conn = startObserver(observer, harness);

    assert.deepEqual(clock.delays(), [500]);
    clock.runNext();
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0], { dns: ['8.8.8.8:53'], changed: false });
    assert.deepEqual(clock.delays(), [1000]);

    clock.runNext();
    assert.equal(calls.length, 2);
    assert.deepEqual(clock.delays(), [3000]);

    clock.runNext();
    assert.equal(calls.length, 3);
    assert.deepEqual(clock.delays(), [10000]);

    clock.runNext();
    assert.equal(calls.length, 4);
    assert.deepEqual(clock.delays(), []);
    assert.equal(clock.pending().length, 0);

    conn.emit('netAvailable', { netId: 10 });
    assert.deepEqual(clock.delays(), [500]);
    clock.runNext();
    assert.equal(calls.length, 5);
    assert.deepEqual(clock.delays(), [1000]);

    observer.stop();
    assert.deepEqual(clock.delays(), []);
  });
});

test('NetworkObserver resets retry backoff when a new network change is published', () => {
  const clock = createClock();
  withClock(clock, () => {
    const harness = createHarness();
    active = harness;
    harness.addNet(10, {
      bearerTypes: [connectionStub.NetBearType.BEARER_WIFI],
      networkCap: [
        connectionStub.NetCap.NET_CAPABILITY_INTERNET,
        connectionStub.NetCap.NET_CAPABILITY_VALIDATED,
      ],
      dnses: [{ address: '8.8.8.8', family: 1 }],
    });
    const calls = [];
    const core = {
      updateNetwork(dns, changed) {
        calls.push({ dns, changed });
        return false;
      },
    };
    const observer = new NetworkObserver(core);
    const conn = startObserver(observer, harness);

    assert.deepEqual(clock.delays(), [500]);
    clock.runNext();
    assert.equal(calls.length, 1);
    assert.deepEqual(clock.delays(), [1000]);

    const dnsOnly = [{ address: '9.9.9.9', family: 1 }];
    harness.nets.get(10).dnses = dnsOnly;
    conn.emit('netConnectionPropertiesChange', {
      netHandle: { netId: 10 },
      connectionProperties: { dnses: dnsOnly },
    });
    assert.equal(clock.pending().length, 2);
    clock.runNext();
    assert.equal(calls.length, 2);
    assert.deepEqual(calls[1], { dns: ['9.9.9.9:53'], changed: false });
    assert.deepEqual(clock.delays(), [1000]);

    observer.stop();
    assert.deepEqual(clock.delays(), []);
  });
});

test('NetworkObserver filters TUN DNS, coalesces bursts and keeps DNS changes off the interface flag', () => {
  const clock = createClock();
  withClock(clock, () => {
    const harness = createHarness();
    active = harness;
    const wifiDns = [
      { address: '198.18.0.2', family: 1 },
      { address: 'fdfe:dcba:9876::2', family: 2 },
      { address: '0.0.0.0', family: 1 },
      { address: '', family: 1 },
      { address: '8.8.8.8', family: 1 },
      { address: '8.8.8.8', family: 1 },
      { address: '2001:4860:4860::8888', family: 2 },
    ];
    harness.addNet(10, {
      bearerTypes: [connectionStub.NetBearType.BEARER_WIFI],
      networkCap: [
        connectionStub.NetCap.NET_CAPABILITY_INTERNET,
        connectionStub.NetCap.NET_CAPABILITY_VALIDATED,
      ],
      dnses: wifiDns,
    });
    const calls = [];
    const core = {
      updateNetwork(dns, changed) {
        calls.push({ dns, changed });
        return true;
      },
    };
    const observer = new NetworkObserver(core);
    const conn = startObserver(observer, harness);

    assert.deepEqual(clock.delays(), [500]);
    conn.emit('netConnectionPropertiesChange', {
      netHandle: { netId: 10 },
      connectionProperties: { dnses: wifiDns },
    });
    assert.equal(clock.pending().length, 1);
    assert.deepEqual(clock.delays(), [500]);
    clock.runNext();
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0], {
      dns: ['8.8.8.8:53', '[2001:4860:4860::8888]:53'],
      changed: false,
    });

    const dnsOnly = [{ address: '9.9.9.9', family: 1 }];
    harness.nets.get(10).dnses = dnsOnly;
    conn.emit('netConnectionPropertiesChange', {
      netHandle: { netId: 10 },
      connectionProperties: { dnses: dnsOnly },
    });
    clock.runNext();
    assert.equal(calls.length, 2);
    assert.deepEqual(calls[1], { dns: ['9.9.9.9:53'], changed: false });

    const burstStart = clock.now();
    conn.emit('netConnectionPropertiesChange', {
      netHandle: { netId: 10 },
      connectionProperties: { dnses: dnsOnly },
    });
    assert.equal(clock.pending()[0].at, burstStart + 500);
    clock.advance(1200);
    conn.emit('netConnectionPropertiesChange', {
      netHandle: { netId: 10 },
      connectionProperties: { dnses: dnsOnly },
    });
    assert.equal(clock.pending().length, 1);
    assert.equal(clock.pending()[0].at, burstStart + 1500);
    assert.equal(clock.delays()[0], 300);
    clock.runNext();
    assert.equal(calls.length, 2);

    harness.addNet(20, {
      bearerTypes: [connectionStub.NetBearType.BEARER_ETHERNET],
      networkCap: [
        connectionStub.NetCap.NET_CAPABILITY_INTERNET,
        connectionStub.NetCap.NET_CAPABILITY_VALIDATED,
      ],
      dnses: dnsOnly,
    });
    conn.emit('netAvailable', { netId: 20 });
    clock.runNext();
    assert.equal(calls.length, 3);
    assert.deepEqual(calls[2], { dns: ['9.9.9.9:53'], changed: true });

    conn.emit('netLost', { netId: 20 });
    clock.runNext();
    assert.equal(calls.length, 4);
    assert.deepEqual(calls[3], { dns: ['9.9.9.9:53'], changed: true });

    conn.emit('netLost', { netId: 10 });
    clock.runNext();
    assert.equal(calls.length, 4);

    harness.addNet(10, {
      bearerTypes: [connectionStub.NetBearType.BEARER_WIFI],
      networkCap: [
        connectionStub.NetCap.NET_CAPABILITY_INTERNET,
        connectionStub.NetCap.NET_CAPABILITY_VALIDATED,
      ],
      dnses: dnsOnly,
    });
    conn.emit('netAvailable', { netId: 10 });
    clock.runNext();
    assert.equal(calls.length, 5);
    assert.deepEqual(calls[4], { dns: ['9.9.9.9:53'], changed: true });

    observer.stop();
  });
});
