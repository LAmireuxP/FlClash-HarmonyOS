import { connection } from '@kit.NetworkKit';
import { Network } from '../models/Network';
import { CoreOperations } from '../core/CoreOperations';
import { errorMessage, logWarn } from '../utils/Log';

const DNS_PORT = 53;
const TUN_DNS_V4 = '198.18.0.2';
const TUN_DNS_V6 = 'fdfe:dcba:9876::2';
export const UPDATE_WINDOW_MILLIS = 500;
export const UPDATE_MAX_WAIT_MILLIS = 1500;
export const RETRY_DELAYS_MILLIS: number[] = [1_000, 3_000, 10_000];
export const CHANGE_NONE = 0;
export const CHANGE_DNS = 1;
export const CHANGE_INTERFACE = 2;
export const CHANGE_DISCONNECTED = 3;

export function unusableDnsAddress(address: string): boolean {
  return address.length === 0 ||
    address === '0.0.0.0' ||
    address === '::' ||
    address === TUN_DNS_V4 ||
    address === TUN_DNS_V6;
}

export function sameDnsList(left: string[], right: string[]): boolean {
  if (left.length !== right.length) {
    return false;
  }
  for (let i = 0; i < left.length; i++) {
    if (left[i] !== right[i]) {
      return false;
    }
  }
  return true;
}

export function classifyNetworkChange(
  lastNetId: number,
  lastDns: string[],
  selectedNetId: number,
  dns: string[],
  disconnected: boolean,
): number {
  if (selectedNetId === -1) {
    return lastNetId !== -1 ? CHANGE_DISCONNECTED : CHANGE_NONE;
  }
  if (lastNetId !== -1 && (disconnected || lastNetId !== selectedNetId)) {
    return CHANGE_INTERFACE;
  }
  return sameDnsList(lastDns, dns) ? CHANGE_NONE : CHANGE_DNS;
}

export function bearerRankOf(types: connection.NetBearType[]): number {
  let rank = 0;
  for (let i = 0; i < types.length; i++) {
    const type = types[i];
    if (type === connection.NetBearType.BEARER_VPN) {
      return -1;
    }
    let value = 0;
    if (type === connection.NetBearType.BEARER_ETHERNET) {
      value = 4;
    } else if (type === connection.NetBearType.BEARER_WIFI) {
      value = 3;
    } else if (type === connection.NetBearType.BEARER_CELLULAR) {
      value = 2;
    } else if (type === connection.NetBearType.BEARER_BLUETOOTH) {
      value = 1;
    }
    if (value > rank) {
      rank = value;
    }
  }
  return rank;
}

export function networkRankOf(
  bearerTypes: connection.NetBearType[],
  networkCap: connection.NetCap[],
): number {
  const bearer = bearerRankOf(bearerTypes);
  if (bearer < 0) {
    return -1;
  }
  let rank = bearer;
  for (let i = 0; i < networkCap.length; i++) {
    const capability = networkCap[i];
    if (capability === connection.NetCap.NET_CAPABILITY_INTERNET) {
      rank += 10;
    } else if (capability === connection.NetCap.NET_CAPABILITY_VALIDATED) {
      rank += 100;
    }
  }
  return rank;
}

export class UpdateCoalescer {
  private windowMs: number;
  private maxWaitMs: number;
  private firstAt: number = -1;
  private lastAt: number = -1;

  constructor(windowMs: number = UPDATE_WINDOW_MILLIS, maxWaitMs: number = UPDATE_MAX_WAIT_MILLIS) {
    this.windowMs = windowMs;
    this.maxWaitMs = maxWaitMs;
  }

  request(now: number): number {
    if (this.firstAt < 0) {
      this.firstAt = now;
    }
    this.lastAt = now;
    return this.dueAt();
  }

  dueAt(): number {
    if (this.firstAt < 0) {
      return -1;
    }
    const trailing = this.lastAt + this.windowMs;
    const deadline = this.firstAt + this.maxWaitMs;
    return trailing < deadline ? trailing : deadline;
  }

  dueNow(now: number): boolean {
    return this.firstAt >= 0 && now >= this.dueAt();
  }

  pending(): boolean {
    return this.firstAt >= 0;
  }

  reset(): void {
    this.firstAt = -1;
    this.lastAt = -1;
  }
}

export class BackoffRetry {
  private delays: number[];
  private attempt: number = 0;

  constructor(delays: number[] = RETRY_DELAYS_MILLIS) {
    this.delays = delays;
  }

  next(): number | null {
    if (this.attempt >= this.delays.length) {
      return null;
    }
    const delay = this.delays[this.attempt];
    this.attempt++;
    return delay;
  }

  exhausted(): boolean {
    return this.attempt >= this.delays.length;
  }

  attempts(): number {
    return this.attempt;
  }

  reset(): void {
    this.attempt = 0;
  }
}

export class NetworkObserver {
  private netConnection: connection.NetConnection;
  private networkMap: Map<number, Network> = new Map<number, Network>();
  private selectedNetId: number = -1;
  private lastDns: string[] = [];
  private lastNetId: number = -1;
  private disconnected: boolean = false;
  private started: boolean = false;
  private core: CoreOperations;
  private updateTimer: number = -1;
  private retryTimer: number = -1;
  private pendingDns: string[] = [];
  private pendingNetId: number = -1;
  private pendingChanged: boolean = false;
  private coalescer: UpdateCoalescer = new UpdateCoalescer(UPDATE_WINDOW_MILLIS, UPDATE_MAX_WAIT_MILLIS);
  private retry: BackoffRetry = new BackoffRetry(RETRY_DELAYS_MILLIS);

  constructor(core: CoreOperations) {
    this.core = core;
    this.netConnection = connection.createNetConnection();
  }

  start(): void {
    if (this.started) {
      return;
    }
    this.netConnection.on('netAvailable', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.observe(handle);
        this.onNetworkEvent();
      }
    });
    this.netConnection.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      const netId = info?.netHandle?.netId;
      const netCap = info?.netCap;
      if (netId !== undefined && netCap !== undefined) {
        const network = this.ensureNetwork(netId);
        if (netCap.bearerTypes !== undefined) {
          network.bearerTypes = netCap.bearerTypes;
        }
        if (netCap.networkCap !== undefined) {
          network.networkCap = netCap.networkCap;
        }
        this.onNetworkEvent();
      }
    });
    this.netConnection.on('netConnectionPropertiesChange', (info: connection.NetConnectionPropertyInfo): void => {
      const netId = info?.netHandle?.netId;
      const dnses = info?.connectionProperties?.dnses;
      if (netId !== undefined && dnses !== undefined) {
        const network = this.ensureNetwork(netId);
        network.dnses = dnses;
        this.onNetworkEvent();
      }
    });
    this.netConnection.on('netLost', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.networkMap.delete(handle.netId);
        this.onNetworkEvent();
      }
    });
    this.netConnection.register((err: Error): void => {
      if (err) {
        logWarn(`unable to observe networks: ${errorMessage(err)}`);
        return;
      }
      this.prime();
    });
    this.started = true;
  }

  private ensureNetwork(netId: number): Network {
    let network = this.networkMap.get(netId);
    if (network === undefined) {
      network = new Network();
      this.networkMap.set(netId, network);
    }
    return network;
  }

  private observe(handle: connection.NetHandle): void {
    const netId = handle.netId;
    if (netId === undefined) {
      return;
    }
    const network = this.ensureNetwork(netId);
    try {
      const capabilities = connection.getNetCapabilitiesSync(handle);
      if (capabilities.bearerTypes !== undefined) {
        network.bearerTypes = capabilities.bearerTypes;
      }
      if (capabilities.networkCap !== undefined) {
        network.networkCap = capabilities.networkCap;
      }
    } catch (error) {
      logWarn(`unable to read network capabilities: ${errorMessage(error as Error)}`);
    }
    try {
      const properties = connection.getConnectionPropertiesSync(handle);
      if (properties.dnses !== undefined) {
        network.dnses = properties.dnses;
      }
    } catch (error) {
      logWarn(`unable to read connection properties: ${errorMessage(error as Error)}`);
    }
  }

  private prime(): void {
    try {
      const handles = connection.getAllNetsSync();
      for (let i = 0; i < handles.length; i++) {
        this.observe(handles[i]);
      }
      this.scheduleUpdate();
    } catch (error) {
      logWarn(`unable to enumerate networks: ${errorMessage(error as Error)}`);
    }
  }

  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    if (this.updateTimer !== -1) {
      clearTimeout(this.updateTimer);
      this.updateTimer = -1;
    }
    this.clearRetryTimer();
    this.networkMap.clear();
    this.selectedNetId = -1;
    this.lastDns = [];
    this.lastNetId = -1;
    this.disconnected = false;
    this.pendingDns = [];
    this.pendingNetId = -1;
    this.pendingChanged = false;
    this.coalescer.reset();
    this.retry.reset();
    this.netConnection.unregister((err: Error): void => {
      if (err) {
        logWarn(`unable to stop observing networks: ${errorMessage(err)}`);
      }
    });
  }

  private onNetworkEvent(): void {
    if (this.retry.exhausted()) {
      this.retry.reset();
    }
    this.scheduleUpdate();
  }

  private scheduleUpdate(): void {
    if (!this.started) {
      return;
    }
    const now = Date.now();
    const due = this.coalescer.request(now);
    const delay = due > now ? due - now : 0;
    if (this.updateTimer !== -1) {
      clearTimeout(this.updateTimer);
    }
    this.updateTimer = setTimeout((): void => {
      this.updateTimer = -1;
      if (!this.started) {
        return;
      }
      this.coalescer.reset();
      this.select();
      this.publish();
    }, delay);
  }

  private select(): void {
    let bestId = -1;
    let bestRank = -1;
    this.networkMap.forEach((network: Network, netId: number): void => {
      const rank = networkRankOf(network.bearerTypes, network.networkCap);
      if (rank > bestRank) {
        bestRank = rank;
        bestId = netId;
      }
    });
    this.selectedNetId = bestId;
  }

  private asSocketAddress(address: connection.NetAddress, port: number): string {
    if (address.family === 2 || address.address.indexOf(':') !== -1) {
      return `[${address.address}]:${port}`;
    }
    return `${address.address}:${port}`;
  }

  private publish(): void {
    const selected = this.selectedNetId;
    if (selected === -1) {
      if (this.lastNetId !== -1) {
        this.disconnected = true;
      }
      return;
    }
    const network = this.networkMap.get(selected);
    const dnsList: string[] = [];
    if (network !== undefined) {
      for (let i = 0; i < network.dnses.length; i++) {
        const address = network.dnses[i];
        if (unusableDnsAddress(address.address)) {
          continue;
        }
        const text = this.asSocketAddress(address, DNS_PORT);
        if (dnsList.indexOf(text) === -1) {
          dnsList.push(text);
        }
      }
    }
    const kind = classifyNetworkChange(this.lastNetId, this.lastDns, selected, dnsList, this.disconnected);
    if (kind === CHANGE_NONE) {
      return;
    }
    this.pendingDns = dnsList;
    this.pendingNetId = selected;
    this.pendingChanged = kind === CHANGE_INTERFACE;
    this.clearRetryTimer();
    this.retry.reset();
    this.sendUpdate();
  }

  private sendUpdate(): void {
    const accepted = this.core.updateNetwork(
      this.pendingDns.length > 0 ? this.pendingDns : null,
      this.pendingChanged,
    );
    if (accepted) {
      this.lastDns = this.pendingDns;
      this.lastNetId = this.pendingNetId;
      this.disconnected = false;
      this.retry.reset();
      this.clearRetryTimer();
      return;
    }
    this.scheduleRetry();
  }

  private scheduleRetry(): void {
    if (this.retryTimer !== -1) {
      return;
    }
    const delay = this.retry.next();
    if (delay === null) {
      return;
    }
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      if (!this.started) {
        return;
      }
      this.sendUpdate();
    }, delay);
  }

  private clearRetryTimer(): void {
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }
}
