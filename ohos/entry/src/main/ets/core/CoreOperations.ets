import { resolveProtect, setPlatformHost, adoptFd } from 'core';
import { CoreCallError, CoreClient, WatchHandle } from './CoreClient';
import { VpnOptions, numberOrNull } from '../models/State';
import { errorMessage, logWarn } from '../utils/Log';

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
    try {
      const handle = adoptFd(fd);
      if (handle === 0) {
        throw new CoreCallError('not_running', 'the core is not running');
      }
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

  async quickSetup(initParams: string, replay: string, trustsCa: (pem: string) => boolean): Promise<void> {
    const init = JSON.parse(initParams) as Record<string, Object>;
    await this.client.call('core.init', init);
    let answer: Object | null = null;
    try {
      answer = await this.client.call('mitm.certificate');
    } catch (_error) {
      answer = null;
    }
    const replayRecord = JSON.parse(replay) as Record<string, Object>;
    const emptyPlatform: Record<string, Object> = {};
    const platform = replayRecord['platform'] instanceof Object
      ? replayRecord['platform'] as Record<string, Object>
      : emptyPlatform;
    let trustedCa = '';
    if (answer instanceof Object) {
      const certificate = (answer as Record<string, Object>)['certificate'];
      if (certificate instanceof Object) {
        const cert = certificate as Record<string, Object>;
        const pem = cert['pem'];
        if (typeof pem === 'string') {
          let trusted = false;
          try {
            trusted = trustsCa(pem as string);
          } catch (_error) {
            trusted = false;
          }
          if (trusted) {
            const fingerprint = cert['fingerprint'];
            trustedCa = typeof fingerprint === 'string' ? fingerprint as string : '';
          }
        }
      }
    }
    platform['mitmTrustedCa'] = trustedCa;
    replayRecord['platform'] = platform;
    const source: Record<string, Object> = { 'replay': replayRecord };
    const params: Record<string, Object> = { 'source': source };
    await this.client.call('config.apply', params);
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
