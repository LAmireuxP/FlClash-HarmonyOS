import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

const tun = await loadEts('ohos/entry/src/main/ets/service/TunConfig.ets', {
  '@kit.NetworkKit': `
    export const connection = {};
    export const vpnExtension = {};
  `,
  '../models/State': `
    export const AccessControlMode = {
      ACCEPT_SELECTED: 'acceptSelected',
      REJECT_SELECTED: 'rejectSelected',
    };
    export class VpnOptions {
      constructor() {}
    }
  `,
});

function makeOptions(overrides = {}) {
  return {
    enable: true,
    port: 7890,
    ipv6: false,
    dnsHijacking: false,
    inet4Address: '',
    inet6Address: '',
    allowBypass: false,
    systemProxy: false,
    bypassDomain: [],
    routes: [],
    mtu: 0,
    congestionController: '',
    accessControlProps: {
      enable: false,
      mode: 'acceptSelected',
      acceptList: [],
      rejectList: [],
    },
    ...overrides,
  };
}

function configure(options) {
  const addresses = [];
  const routes = [];
  const dns = [];
  const result = tun.configureTun(
    options,
    (address, prefix, family) => addresses.push({ address, prefix, family }),
    (address, prefix, family) => routes.push({ address, prefix, family }),
    (address) => dns.push(address),
  );
  return { result, addresses, routes, dns };
}

test('tunMtuOf maps upstream 9000 and clamps to 1280..1500', () => {
  const cases = [
    [0, 1400],
    [-1, 1400],
    [9000, 1400],
    [1200, 1280],
    [1280, 1280],
    [1400, 1400],
    [1499, 1499],
    [1500, 1500],
    [1501, 1500],
    [65535, 1500],
  ];
  for (const [mtu, expected] of cases) {
    assert.equal(tun.tunMtuOf(makeOptions({ mtu })), expected, `mtu ${mtu}`);
  }
});

test('buildVpnConfig carries the corrected MTU', () => {
  assert.equal(tun.buildVpnConfig(makeOptions({ mtu: 9000 }), 'com.follow.clash').config.mtu, 1400);
  assert.equal(tun.buildVpnConfig(makeOptions({ mtu: 0 }), 'com.follow.clash').config.mtu, 1400);
  assert.equal(tun.buildVpnConfig(makeOptions({ mtu: 1472 }), 'com.follow.clash').config.mtu, 1472);
  assert.equal(tun.buildVpnConfig(makeOptions({ mtu: 9000 }), 'com.follow.clash').config.mtu, 1400);
});

test('configureTun keeps default addresses, DNS and default route', () => {
  const { result, addresses, routes, dns } = configure(makeOptions());
  assert.deepEqual(result.address, ['198.18.0.1/30']);
  assert.deepEqual(result.coreDns, ['198.18.0.2']);
  assert.deepEqual(addresses, [{ address: '198.18.0.1', prefix: 30, family: 1 }]);
  assert.deepEqual(routes, [{ address: '0.0.0.0', prefix: 0, family: 1 }]);
  assert.deepEqual(dns, ['198.18.0.2']);
});

test('configureTun carries custom inet4 address and adds an uncovered DNS route', () => {
  const { result, addresses, routes, dns } = configure(makeOptions({
    inet4Address: '10.88.0.1/30',
    routes: ['192.168.0.0/16'],
  }));
  assert.deepEqual(result.address, ['10.88.0.1/30']);
  assert.deepEqual(result.coreDns, ['10.88.0.2']);
  assert.deepEqual(addresses, [{ address: '10.88.0.1', prefix: 30, family: 1 }]);
  assert.deepEqual(routes, [
    { address: '192.168.0.0', prefix: 16, family: 1 },
    { address: '10.88.0.2', prefix: 32, family: 1 },
  ]);
  assert.deepEqual(dns, ['10.88.0.2']);
});

test('configureTun skips the host DNS route when a route already covers it', () => {
  const { routes } = configure(makeOptions({
    inet4Address: '10.88.0.1/30',
    routes: ['10.88.0.0/24'],
  }));
  assert.deepEqual(routes, [{ address: '10.88.0.0', prefix: 24, family: 1 }]);
});

test('configureTun carries custom inet6 address and DNS', () => {
  const { result, addresses, routes, dns } = configure(makeOptions({
    ipv6: true,
    inet6Address: 'fd00::1/126',
    routes: ['0.0.0.0/0', '::/0'],
  }));
  assert.deepEqual(result.address, ['198.18.0.1/30', 'fd00::1/126']);
  assert.deepEqual(result.coreDns, ['198.18.0.2', 'fd00::2']);
  assert.deepEqual(addresses, [
    { address: '198.18.0.1', prefix: 30, family: 1 },
    { address: 'fd00::1', prefix: 126, family: 2 },
  ]);
  assert.deepEqual(routes, [
    { address: '0.0.0.0', prefix: 0, family: 1 },
    { address: '::', prefix: 0, family: 2 },
  ]);
  assert.deepEqual(dns, ['198.18.0.2', 'fd00::2']);
});

test('configureTun falls back to IPv4 when inet6Address is invalid', () => {
  const { result, addresses, dns } = configure(makeOptions({
    ipv6: true,
    inet6Address: 'not-an-address/126',
  }));
  assert.deepEqual(result.address, ['198.18.0.1/30']);
  assert.equal(addresses.length, 1);
  assert.deepEqual(dns, ['198.18.0.2']);
});

test('configureTun falls back to default routes for invalid CIDR input', () => {
  const { routes } = configure(makeOptions({
    ipv6: true,
    routes: ['not-a-cidr'],
  }));
  assert.deepEqual(routes, [
    { address: '0.0.0.0', prefix: 0, family: 1 },
    { address: '::', prefix: 0, family: 2 },
  ]);
});

test('configureTun falls back when routes only cover the other family', () => {
  const { routes } = configure(makeOptions({ routes: ['::/0'] }));
  assert.deepEqual(routes, [{ address: '0.0.0.0', prefix: 0, family: 1 }]);
});

test('dnsHijacking returns the 0.0.0.0 core DNS sentinel', () => {
  const hijacked = configure(makeOptions({ dnsHijacking: true }));
  assert.deepEqual(hijacked.result.coreDns, ['0.0.0.0']);
  assert.deepEqual(hijacked.dns, ['198.18.0.2']);
  const normal = configure(makeOptions({ dnsHijacking: false }));
  assert.deepEqual(normal.result.coreDns, ['198.18.0.2']);
});

test('allowBypass maps to isBlocking', () => {
  assert.equal(tun.buildVpnConfig(makeOptions({ allowBypass: false }), 'com.follow.clash').config.isBlocking, true);
  assert.equal(tun.buildVpnConfig(makeOptions({ allowBypass: true }), 'com.follow.clash').config.isBlocking, false);
});

test('empty ACCEPT_SELECTED whitelist keeps the tunnel over all apps', () => {
  const { config } = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: true,
      mode: 'acceptSelected',
      acceptList: [''],
      rejectList: [],
    },
  }), 'com.follow.clash');
  assert.equal(config.trustedApplications, undefined);
  assert.equal(config.blockedApplications, undefined);
});

test('ACCEPT_SELECTED whitelist trusts the selected apps plus this app', () => {
  const { config } = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: true,
      mode: 'acceptSelected',
      acceptList: ['com.example.a'],
      rejectList: [],
    },
  }), 'com.follow.clash');
  assert.deepEqual(config.trustedApplications, ['com.example.a', 'com.follow.clash']);

  const already = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: true,
      mode: 'acceptSelected',
      acceptList: ['com.example.a', 'com.follow.clash'],
      rejectList: [],
    },
  }), 'com.follow.clash');
  assert.deepEqual(already.config.trustedApplications, ['com.example.a', 'com.follow.clash']);
});

test('REJECT_SELECTED filters this app and empty names', () => {
  const { config } = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: true,
      mode: 'rejectSelected',
      acceptList: [],
      rejectList: ['com.example.a', 'com.follow.clash', ''],
    },
  }), 'com.follow.clash');
  assert.deepEqual(config.blockedApplications, ['com.example.a']);
  assert.equal(config.trustedApplications, undefined);

  const empty = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: true,
      mode: 'rejectSelected',
      acceptList: [],
      rejectList: ['com.follow.clash', ''],
    },
  }), 'com.follow.clash');
  assert.equal(empty.config.blockedApplications, undefined);
});

test('access control stays unset while disabled', () => {
  const { config } = tun.buildVpnConfig(makeOptions({
    accessControlProps: {
      enable: false,
      mode: 'acceptSelected',
      acceptList: ['com.example.a'],
      rejectList: ['com.example.b'],
    },
  }), 'com.follow.clash');
  assert.equal(config.trustedApplications, undefined);
  assert.equal(config.blockedApplications, undefined);
});

test('buildVpnConfig trims DNS and disables IPv6 when the v6 endpoint is unusable', () => {
  const { config } = tun.buildVpnConfig(makeOptions({
    ipv6: true,
    inet6Address: 'not-an-address/126',
  }), 'com.follow.clash');
  assert.equal(config.isIPv6Accepted, false);
  assert.deepEqual(config.dnsAddresses, ['198.18.0.2']);
});
