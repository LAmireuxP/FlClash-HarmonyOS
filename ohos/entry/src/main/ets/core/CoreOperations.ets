import { resolveProtect, setPlatformHost, adoptFd } from 'core';
import { CoreCallError, CoreClient, WatchHandle } from './CoreClient';
import { VpnOptions, numberOrNull } from '../models/State';
import { errorMessage, logWarn } from '../utils/Log';
import { closeDescriptor } from '../utils/Files';

const TRAFFIC_INTERVAL_MILLIS = 1000;

export class CoreOperations {
  readonly client: CoreClient;

  constructor() {
    this.client = new CoreClient('flclash-service');
  }

  forceGC(): void {
    this.client.callAsync('core.releaseMemory').catch((error: Error): void => {
      logWarn(`core.releaseMemory failed: ${errorMessage(error)}`);
    });
  }

  setPressure(level: number): void {
    const params: Record<string, Object> = { 'level': level };
    this.client.send('core.setPressure', params);
  }

  setPassthroughHost(): boolean {
    return setPlatformHost() === 0;
  }

  updateNetwork(dns: string[] | null, interfaceChanged: boolean): boolean {
    const params: Record<string, Object> = {};
    if (dns !== null) {
      params['dnsServers'] = dns;
    }
    if (interfaceChanged) {
      params['interfaceChanged'] = true;
    }
    return this.client.send('network.update', params);
  }

  async startTun(
    fd: number,
    options: VpnOptions,
    mtu: number,
    address: string[],
    dns: string[],
    protect: (fd: number) => Promise<boolean>,
  ): Promise<void> {
    let transferred = false;
    try {
      const answer = setPlatformHost((id: number, socketFd: number): void => {
        protect(socketFd).then((ok: boolean): void => {
          resolveProtect(id, ok);
        }).catch((): void => {
          resolveProtect(id, false);
        });
      });
      if (answer !== 0) {
        throw new CoreCallError('unavailable', 'the platform protect host was refused');
      }
      const handle = adoptFd(fd);
      if (handle === 0) {
        throw new CoreCallError('not_running', 'the core is not running');
      }
      transferred = true;
      const source: Record<string, Object> = { 'kind': 'inherited', 'handle': handle };
      const params: Record<string, Object> = {
        'source': source,
        'mtu': mtu,
        'address': address,
        'dns': dns,
      };
      if (options.congestionController.length > 0) {
        params['congestionController'] = options.congestionController;
      }
      await this.client.call('tun.start', params);
    } catch (error) {
      if (!transferred) {
        try {
          closeDescriptor(fd);
        } catch (_closeError) {
        }
      }
      this.setPassthroughHost();
      throw error as Error;
    }
  }

  async stopTun(): Promise<void> {
    try {
      await this.client.call('tun.stop');
    } catch (error) {
      if (!(error instanceof CoreCallError)) {
        throw error as Error;
      }
      logWarn(`tun.stop failed: ${errorMessage(error)}`);
    } finally {
      this.setPassthroughHost();
    }
  }

  private async engineRunning(): Promise<boolean> {
    const opened = await this.client.snapshot('engine.state', {});
    if (opened === null) {
      return false;
    }
    const snapshot = opened['snapshot'];
    if (!(snapshot instanceof Object)) {
      return false;
    }
    const state = (snapshot as Record<string, Object>)['state'];
    return state === 'running';
  }

  async startListener(): Promise<void> {
    if (!(await this.engineRunning())) {
      await this.client.call('engine.start');
    }
  }

  async stopListener(): Promise<void> {
    try {
      if (await this.engineRunning()) {
        await this.client.call('engine.stop');
      }
    } catch (error) {
      if (!(error instanceof CoreCallError)) {
        throw error as Error;
      }
      logWarn(`engine.stop failed: ${errorMessage(error)}`);
    }
  }

  watchTunFault(onLost: () => void, onFault: (message: string) => void): WatchHandle {
    const inspect = (status: Object): void => {
      if (!(status instanceof Object)) {
        return;
      }
      const faults = (status as Record<string, Object>)['faults'];
      if (!(faults instanceof Array)) {
        return;
      }
      const entries = faults as Object[];
      for (let i = 0; i < entries.length; i++) {
        const fault = entries[i];
        if (fault instanceof Object) {
          const record = fault as Record<string, Object>;
          if (record['service'] === 'tun' && typeof record['message'] === 'string') {
            onFault(record['message'] as string);
          }
        }
      }
    };
    return this.client.watch('engine.state', {}, {
      onLost: onLost,
      onSnapshot: inspect,
      onEvent: inspect,
    });
  }

  watchTraffic(
    onlyProxy: boolean,
    onLost: () => void,
    onTraffic: (up: number, down: number) => void,
    intervalMs: number = TRAFFIC_INTERVAL_MILLIS,
  ): WatchHandle {
    const sample = (element: Object): void => {
      if (!(element instanceof Object)) {
        return;
      }
      const record = element as Record<string, Object>;
      const up = numberOrNull(record['up']);
      const down = numberOrNull(record['down']);
      if (up !== null && down !== null) {
        onTraffic(up, down);
      }
    };
    return this.client.watch('traffic.watch', {
      'intervalMs': intervalMs,
      'onlyProxy': onlyProxy,
      'changesOnly': true,
    }, {
      onLost: onLost,
      onSnapshot: sample,
      onEvent: sample,
    });
  }

  async takeUsage(): Promise<string> {
    const batch = await this.client.call('usage.take');
    return JSON.stringify(batch === null ? {} : batch);
  }

  async ackUsage(id: number): Promise<void> {
    const params: Record<string, Object> = { 'id': id };
    await this.client.call('usage.ack', params);
  }

  async stopUsage(): Promise<void> {
    await this.client.callIfRunning('usage.stop');
  }

  close(): void {
    this.client.close();
  }
}
