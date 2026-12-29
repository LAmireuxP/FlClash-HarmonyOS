import { connection } from '@kit.NetworkKit';
import { Network } from '../models/Network';
import { CoreOperations } from '../core/CoreOperations';
import { errorMessage, logWarn } from '../utils/Log';

const DNS_PORT = 53;
const TUN_DNS_V4 = '198.18.0.2';
const TUN_DNS_V6 = 'fdfe:dcba:9876::2';
const UPDATE_DEBOUNCE_MILLIS = 200;
const RETRY_MILLIS = 1_000;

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
        this.scheduleUpdate();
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
        this.scheduleUpdate();
      }
    });
    this.netConnection.on('netConnectionPropertiesChange', (info: connection.NetConnectionPropertyInfo): void => {
      const netId = info?.netHandle?.netId;
      const dnses = info?.connectionProperties?.dnses;
      if (netId !== undefined && dnses !== undefined) {
        const network = this.ensureNetwork(netId);
        network.dnses = dnses;
        this.scheduleUpdate();
      }
    });
    this.netConnection.on('netLost', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.networkMap.delete(handle.netId);
        this.scheduleUpdate();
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
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    this.networkMap.clear();
    this.selectedNetId = -1;
    this.lastDns = [];
    this.lastNetId = -1;
    this.disconnected = false;
    this.pendingDns = [];
    this.pendingNetId = -1;
    this.pendingChanged = false;
    this.netConnection.unregister((err: Error): void => {
      if (err) {
        logWarn(`unable to stop observing networks: ${errorMessage(err)}`);
      }
    });
  }

  private scheduleUpdate(): void {
    if (!this.started || this.updateTimer !== -1) {
      return;
    }
    this.updateTimer = setTimeout((): void => {
      this.updateTimer = -1;
      if (!this.started) {
        return;
      }
      this.select();
      this.publish();
    }, UPDATE_DEBOUNCE_MILLIS);
  }

  private bearerRank(types: connection.NetBearType[]): number {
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

  private networkRank(network: Network): number {
    const bearer = this.bearerRank(network.bearerTypes);
    if (bearer < 0) {
      return -1;
    }
    let rank = bearer;
    for (let i = 0; i < network.networkCap.length; i++) {
      const capability = network.networkCap[i];
      if (capability === connection.NetCap.NET_CAPABILITY_INTERNET) {
        rank += 10;
      } else if (capability === connection.NetCap.NET_CAPABILITY_VALIDATED) {
        rank += 100;
      }
    }
    return rank;
  }

  private select(): void {
    let bestId = -1;
    let bestRank = -1;
    this.networkMap.forEach((network: Network, netId: number): void => {
      const rank = this.networkRank(network);
      if (rank > bestRank) {
        bestRank = rank;
        bestId = netId;
      }
    });
    this.selectedNetId = bestId;
  }

  private unusableDns(address: string): boolean {
    return address.length === 0 ||
      address === '0.0.0.0' ||
      address === '::' ||
      address === TUN_DNS_V4 ||
      address === TUN_DNS_V6;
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
        if (this.unusableDns(address.address)) {
          continue;
        }
        const text = this.asSocketAddress(address, DNS_PORT);
        if (dnsList.indexOf(text) === -1) {
          dnsList.push(text);
        }
      }
    }
    const changed = this.lastNetId !== -1 && (this.disconnected || this.lastNetId !== selected);
    let sameDns = dnsList.length === this.lastDns.length;
    if (sameDns) {
      for (let i = 0; i < dnsList.length; i++) {
        if (dnsList[i] !== this.lastDns[i]) {
          sameDns = false;
          break;
        }
      }
    }
    if (sameDns && !changed) {
      return;
    }
    this.pendingDns = dnsList;
    this.pendingNetId = selected;
    this.pendingChanged = changed;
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
      if (this.retryTimer !== -1) {
        clearTimeout(this.retryTimer);
        this.retryTimer = -1;
      }
      return;
    }
    if (this.retryTimer === -1) {
      this.retryTimer = setTimeout((): void => {
        this.retryTimer = -1;
        if (this.started) {
          this.sendUpdate();
        }
      }, RETRY_MILLIS);
    }
  }
}
