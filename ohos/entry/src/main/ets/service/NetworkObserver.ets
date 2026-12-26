import { connection } from '@kit.NetworkKit';
import { Network } from '../models/Network';
import { CoreOperations } from '../core/CoreOperations';
import { errorMessage, logWarn } from '../utils/Log';

const DNS_PORT = 53;

export class NetworkObserver {
  private netConnection: connection.NetConnection;
  private networkMap: Map<number, Network> = new Map<number, Network>();
  private selectedNetId: number = -1;
  private lastDns: string[] = [];
  private lastNetId: number = -1;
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
      }
    });
    this.started = true;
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

  private select(): void {
    let bestId = -1;
    let bestRank = -1;
    this.networkMap.forEach((network: Network, netId: number): void => {
      let rank = -1;
      for (let i = 0; i < network.bearerTypes.length; i++) {
        rank = Math.max(rank, network.bearerTypes[i] as number);
      }
      if (rank > bestRank) {
        bestRank = rank;
        bestId = netId;
      }
    });
    this.selectedNetId = bestId;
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
      return;
    }
    const network = this.networkMap.get(selected);
    const dnsList: string[] = [];
    if (network !== undefined) {
      for (let i = 0; i < network.dnses.length; i++) {
        const text = this.asSocketAddress(network.dnses[i], DNS_PORT);
        if (dnsList.indexOf(text) === -1) {
          dnsList.push(text);
        }
      }
    }
    const changed = this.lastNetId !== -1 && this.lastNetId !== selected;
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
    this.core.updateNetwork(dnsList, changed);
  }
}
