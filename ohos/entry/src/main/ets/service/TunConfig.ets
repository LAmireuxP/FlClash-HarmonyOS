import { connection, vpnExtension } from '@kit.NetworkKit';
import { AccessControlMode, VpnOptions } from '../models/State';

export class TunAddresses {
  address: string[];
  coreDns: string[];

  constructor(address: string[], coreDns: string[]) {
    this.address = address;
    this.coreDns = coreDns;
  }
}

export class Cidr {
  address: string;
  family: number;
  prefix: number;

  constructor(address: string, family: number, prefix: number) {
    this.address = address;
    this.family = family;
    this.prefix = prefix;
  }
}

const DEFAULT_TUN_MTU = 1400;
const MIN_TUN_MTU = 1280;
const MAX_TUN_MTU = 1500;
const LEGACY_TUN_MTU = 9000;
const DEFAULT_INET4_ADDRESS = '198.18.0.1/30';
const DEFAULT_INET4_DNS = '198.18.0.2';
const DEFAULT_INET6_ADDRESS = 'fdfe:dcba:9876::1/126';
const DEFAULT_INET6_DNS = 'fdfe:dcba:9876::2';

export function tunMtuOf(options: VpnOptions): number {
  if (options.mtu <= 0 || options.mtu === LEGACY_TUN_MTU) {
    return DEFAULT_TUN_MTU;
  }
  return Math.min(MAX_TUN_MTU, Math.max(MIN_TUN_MTU, options.mtu));
}

function parseIpv4Bytes(text: string): Uint8Array | null {
  const parts = text.split('.');
  if (parts.length !== 4) {
    return null;
  }
  const bytes = new Uint8Array(4);
  for (let i = 0; i < 4; i++) {
    if (!/^\d{1,3}$/.test(parts[i])) {
      return null;
    }
    const value = Number(parts[i]);
    if (isNaN(value) || value < 0 || value > 255) {
      return null;
    }
    bytes[i] = value;
  }
  return bytes;
}

function ipv4Text(bytes: Uint8Array): string {
  return `${bytes[0]}.${bytes[1]}.${bytes[2]}.${bytes[3]}`;
}

function parseIpv6Bytes(text: string): Uint8Array | null {
  let input = text;
  let embedded = '';
  const lastColon = input.lastIndexOf(':');
  if (lastColon !== -1 && input.indexOf('.', lastColon) !== -1) {
    const v4 = parseIpv4Bytes(input.substring(lastColon + 1));
    if (v4 === null) {
      return null;
    }
    embedded = `${((v4[0] << 8) | v4[1]).toString(16)}:${((v4[2] << 8) | v4[3]).toString(16)}`;
    input = `${input.substring(0, lastColon + 1)}${embedded}`;
  }
  const halves = input.split('::');
  if (halves.length > 2) {
    return null;
  }
  const left = halves[0].length === 0 ? [] : halves[0].split(':');
  const right = halves.length === 2 && halves[1].length > 0 ? halves[1].split(':') : [];
  const missing = 8 - left.length - right.length;
  if (halves.length === 1 ? missing !== 0 : missing < 1) {
    return null;
  }
  const groups: string[] = [...left];
  for (let i = 0; i < missing; i++) {
    groups.push('0');
  }
  groups.push(...right);
  if (groups.length !== 8) {
    return null;
  }
  const bytes = new Uint8Array(16);
  for (let i = 0; i < 8; i++) {
    if (!/^[0-9a-fA-F]{1,4}$/.test(groups[i])) {
      return null;
    }
    const value = parseInt(groups[i], 16);
    bytes[i * 2] = (value >> 8) & 0xff;
    bytes[i * 2 + 1] = value & 0xff;
  }
  return bytes;
}

function ipv6Text(bytes: Uint8Array): string {
  const groups: number[] = [];
  for (let i = 0; i < 8; i++) {
    groups.push((bytes[i * 2] << 8) | bytes[i * 2 + 1]);
  }
  let bestStart = -1;
  let bestLength = 0;
  let currentStart = -1;
  let currentLength = 0;
  for (let i = 0; i < 8; i++) {
    if (groups[i] === 0) {
      if (currentStart === -1) {
        currentStart = i;
        currentLength = 1;
      } else {
        currentLength++;
      }
      if (currentLength > bestLength) {
        bestStart = currentStart;
        bestLength = currentLength;
      }
    } else {
      currentStart = -1;
      currentLength = 0;
    }
  }
  const parts: string[] = [];
  let i = 0;
  while (i < 8) {
    if (i === bestStart && bestLength > 1) {
      parts.push('');
      i += bestLength;
      if (i === 8) {
        parts.push('');
      }
      continue;
    }
    parts.push(groups[i].toString(16));
    i++;
  }
  let text = parts.join(':');
  if (bestStart === 0 && bestLength > 1) {
    text = `:${text}`;
  }
  return text;
}

function parseCidr(text: string): Cidr | null {
  const parts = text.split('/');
  if (parts.length !== 2) {
    return null;
  }
  const address = parts[0];
  const prefix = Number(parts[1]);
  if (!Number.isInteger(prefix)) {
    return null;
  }
  const v4 = parseIpv4Bytes(address);
  if (v4 !== null) {
    if (prefix < 0 || prefix > 32) {
      return null;
    }
    return new Cidr(address, 1, prefix);
  }
  const v6 = parseIpv6Bytes(address);
  if (v6 !== null) {
    if (prefix < 0 || prefix > 128) {
      return null;
    }
    return new Cidr(address, 2, prefix);
  }
  return null;
}

class Endpoint {
  text: string;
  cidr: Cidr;
  dnsBytes: Uint8Array;
  dnsAddress: string;
  server: string;
  needsRoute: boolean;
  isIpv6: boolean;

  constructor(value: string, fallback: string, defaultDns: string, ipv6: boolean) {
    this.isIpv6 = ipv6;
    this.text = value.trim().length > 0 ? value.trim() : fallback;
    this.needsRoute = this.text !== fallback;
    const cidr = parseCidr(this.text);
    if (cidr === null) {
      throw new Error(`Invalid address ${this.text}`);
    }
    if (cidr.family !== (ipv6 ? 2 : 1)) {
      throw new Error(`Address family mismatch in ${this.text}`);
    }
    this.cidr = cidr;
    const literal = this.text.split('/')[0];
    const bytes = ipv6 ? parseIpv6Bytes(literal) : parseIpv4Bytes(literal);
    if (bytes === null) {
      throw new Error(`Invalid address ${this.text}`);
    }
    const totalBits = bytes.length * 8;
    if (cidr.prefix < 0 || cidr.prefix > totalBits) {
      throw new Error(`Invalid prefix in ${this.text}`);
    }
    let hostIsZero = true;
    let hostIsFull = true;
    for (let bit = 0; bit < totalBits; bit++) {
      const inHost = bit >= cidr.prefix;
      const set = ((bytes[Math.floor(bit / 8)] >> (7 - (bit % 8))) & 1) === 1;
      if (inHost) {
        if (set) {
          hostIsZero = false;
        } else {
          hostIsFull = false;
        }
      }
    }
    if (hostIsZero || hostIsFull) {
      throw new Error(`No usable interface and DNS pair in ${this.text}`);
    }
    const dns = new Uint8Array(bytes);
    for (let index = dns.length - 1; index >= 0; index--) {
      dns[index] = (dns[index] + 1) & 0xff;
      if (dns[index] !== 0) {
        break;
      }
    }
    this.dnsBytes = dns;
    this.dnsAddress = ipv6 ? ipv6Text(dns) : ipv4Text(dns);
    this.server = this.text === fallback ? defaultDns : this.dnsAddress;
  }

  cover(route: Cidr): void {
    if (!this.needsRoute || route.family !== this.cidr.family) {
      return;
    }
    const routeBytes = route.family === 2 ? parseIpv6Bytes(route.address) : parseIpv4Bytes(route.address);
    if (routeBytes === null) {
      return;
    }
    for (let i = 0; i < route.prefix; i++) {
      const mask = 0x80 >> (i % 8);
      if (((routeBytes[Math.floor(i / 8)] ^ this.dnsBytes[Math.floor(i / 8)]) & mask) !== 0) {
        return;
      }
    }
    this.needsRoute = false;
  }
}

export function configureTun(
  options: VpnOptions,
  addAddress: (address: string, prefix: number, family: number) => void,
  addRoute: (address: string, prefix: number, family: number) => void,
  addDns: (address: string) => void,
): TunAddresses {
  const v4 = new Endpoint(options.inet4Address, DEFAULT_INET4_ADDRESS, DEFAULT_INET4_DNS, false);
  addAddress(v4.cidr.address, v4.cidr.prefix, 1);
  const endpoints: Endpoint[] = [v4];
  let ipv6 = options.ipv6;
  if (ipv6) {
    try {
      const v6 = new Endpoint(options.inet6Address, DEFAULT_INET6_ADDRESS, DEFAULT_INET6_DNS, true);
      addAddress(v6.cidr.address, v6.cidr.prefix, 2);
      endpoints.push(v6);
    } catch (_error) {
      ipv6 = false;
    }
  }
  const routesFor = (isIpv6: boolean): void => {
    let routes: Cidr[] = [];
    try {
      routes = options.routes.map((text: string): Cidr => {
        const cidr = parseCidr(text);
        if (cidr === null) {
          throw new Error(`Invalid CIDR format: ${text}`);
        }
        return cidr;
      });
    } catch (_error) {
      addRoute(isIpv6 ? '::' : '0.0.0.0', 0, isIpv6 ? 2 : 1);
      return;
    }
    let added = false;
    for (let i = 0; i < routes.length; i++) {
      const route = routes[i];
      if ((route.family === 2) !== isIpv6) {
        continue;
      }
      added = true;
      addRoute(route.address, route.prefix, route.family);
      for (let j = 0; j < endpoints.length; j++) {
        endpoints[j].cover(route);
      }
    }
    if (!added) {
      addRoute(isIpv6 ? '::' : '0.0.0.0', 0, isIpv6 ? 2 : 1);
    }
  };
  routesFor(false);
  if (ipv6) {
    routesFor(true);
  }
  for (let i = 0; i < endpoints.length; i++) {
    if (endpoints[i].needsRoute) {
      addRoute(endpoints[i].dnsAddress, endpoints[i].isIpv6 ? 128 : 32, endpoints[i].isIpv6 ? 2 : 1);
    }
    addDns(endpoints[i].server);
  }
  const address = endpoints.map((endpoint: Endpoint): string => endpoint.text);
  const coreDns = options.dnsHijacking ? ['0.0.0.0'] : endpoints.map((endpoint: Endpoint): string => endpoint.server);
  return new TunAddresses(address, coreDns);
}

export interface VpnConfigResult {
  config: vpnExtension.VpnConfig;
  addresses: TunAddresses;
}

export function buildVpnConfig(options: VpnOptions, bundleName: string): VpnConfigResult {
  const linkAddresses: vpnExtension.LinkAddress[] = [];
  const routes: vpnExtension.RouteInfo[] = [];
  const dns: string[] = [];
  const toLinkAddress = (address: string, prefix: number, family: number): vpnExtension.LinkAddress => {
    const net: connection.NetAddress = { address: address, family: family };
    return { address: net, prefixLength: prefix };
  };
  const toRoute = (address: string, prefix: number, family: number): vpnExtension.RouteInfo => {
    const destination = toLinkAddress(address, prefix, family);
    const gateway: connection.NetAddress = { address: '', family: family };
    return {
      interface: 'vpn-tun',
      destination: destination,
      gateway: gateway,
      hasGateway: false,
      isDefaultRoute: prefix === 0,
    };
  };
  const tun = configureTun(
    options,
    (address: string, prefix: number, family: number): void => {
      linkAddresses.push(toLinkAddress(address, prefix, family));
    },
    (address: string, prefix: number, family: number): void => {
      routes.push(toRoute(address, prefix, family));
    },
    (address: string): void => {
      dns.push(address);
    },
  );
  const ipv6 = options.ipv6 && linkAddresses.filter((item: vpnExtension.LinkAddress): boolean => item.address.family === 2).length > 0;
  if (!ipv6) {
    while (dns.length > 1) {
      dns.pop();
    }
  }
  const config: vpnExtension.VpnConfig = {
    addresses: linkAddresses,
    routes: routes,
    dnsAddresses: dns,
    mtu: tunMtuOf(options),
    isIPv4Accepted: true,
    isIPv6Accepted: ipv6,
    isBlocking: !options.allowBypass,
  };
  const access = options.accessControlProps;
  if (access.enable) {
    if (access.mode === AccessControlMode.ACCEPT_SELECTED) {
      const trusted = access.acceptList.filter((name: string): boolean => name.length > 0);
      if (trusted.length > 0) {
        if (trusted.indexOf(bundleName) === -1) {
          trusted.push(bundleName);
        }
        config.trustedApplications = trusted;
      }
      // An empty whitelist must not collapse to bundleName alone: that would
      // trust only this app and let every other app bypass the VPN silently.
      // Leaving trustedApplications unset keeps the tunnel over all apps.
    } else {
      const blocked = access.rejectList.filter((name: string): boolean => {
        return name.length > 0 && name !== bundleName;
      });
      if (blocked.length > 0) {
        config.blockedApplications = blocked;
      }
    }
  }
  return { config: config, addresses: tun };
}
