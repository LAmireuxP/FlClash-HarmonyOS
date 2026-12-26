import { connection } from '@kit.NetworkKit';
import { Network } from '../models/Network';
import { CoreOperations } from '../core/CoreOperations';
import { errorMessage, logWarn } from '../utils/Log';

const DNS_PORT = 53;
const TUN_DNS_V4 = '198.18.0.2';
const TUN_DNS_V6 = 'fdfe:dcba:9876::2';

export class NetworkObserver {
  private netConnection: connection.NetConnection;
  private networkMap: Map<number, Network> = new Map<number, Network>();
  private selectedNetId: number = -1;
  private lastDns: string[] = [];
  private lastNetId: number = -1;
  private disconnected: boolean = false;
  private started: boolean = false;
  private core: CoreOperations;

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
        this.networkMap.set(handle.netId, new Network());
        this.observe(handle);
        this.select();
        this.publish();
      }
    });
    this.netConnection.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      const netId = info?.netHandle?.netId;
      const bearerTypes = info?.netCap?.bearerTypes;
      if (netId !== undefined && bearerTypes !== undefined) {
        const network = this.networkMap.get(netId);
        if (network !== undefined) {
          network.bearerTypes = bearerTypes;
        }
        this.select();
        this.publish();
      }
    });
    this.netConnection.on('netConnectionPropertiesChange', (info: connection.NetConnectionPropertyInfo): void => {
      const netId = info?.netHandle?.netId;
      const dnses = info?.connectionProperties?.dnses;
      if (netId !== undefined && dnses !== undefined) {
        const network = this.networkMap.get(netId);
        if (network !== undefined) {
          network.dnses = dnses;
        }
        this.select();
        this.publish();
      }
    });
    this.netConnection.on('netLost', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.networkMap.delete(handle.netId);
        this.select();
        this.publish();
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

  private observe(handle: connection.NetHandle): void {
    const netId = handle.netId;
    if (netId === undefined) {
      return;
    }
    let network = this.networkMap.get(netId);
    if (network === undefined) {
      network = new Network();
      this.networkMap.set(netId, network);
    }
    try {
      const capabilities = connection.getNetCapabilitiesSync(handle);
      if (capabilities.bearerTypes !== undefined) {
        network.bearerTypes = capabilities.bearerTypes;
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
      this.select();
      this.publish();
    } catch (error) {
      logWarn(`unable to enumerate networks: ${errorMessage(error as Error)}`);
    }
  }

  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    this.netConnection.unregister((err: Error): void => {
      if (err) {
        logWarn(`unable to stop observing networks: ${errorMessage(err)}`);
      }
    });
  }

  private bearerRank(types: connection.NetBearType[]): number {
    let rank = -1;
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

  private select(): void {
    let bestId = -1;
    let bestRank = 0;
    this.networkMap.forEach((network: Network, netId: number): void => {
      const rank = this.bearerRank(network.bearerTypes);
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
    if (address.family === 2) {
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
    this.lastDns = dnsList;
    this.lastNetId = selected;
    this.disconnected = false;
    this.core.updateNetwork(dnsList.length > 0 ? dnsList : null, changed);
  }
}
