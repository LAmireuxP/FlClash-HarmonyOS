import { BusinessError, commonEventManager, power } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { vpnExtension } from '@kit.NetworkKit';
import { closeSession, initDiagnostics, openSession, send as coreSend, start as coreStart } from 'core';
import { CoreOperations } from '../core/CoreOperations';
import { WatchHandle } from '../core/CoreClient';
import { RunId, RunObservation, SharedState, VpnOptions } from '../models/State';
import { buildVpnConfig, tunMtuOf } from './TunConfig';
import { NetworkObserver } from './NetworkObserver';
import { TrafficNotifier } from './TrafficNotifier';
import { ACTION_DISCONNECT_VPN, PACKAGE_NAME } from '../utils/Protocol';
import { errorMessage, logError, logInfo, logWarn } from '../utils/Log';
import {
  closeDescriptor,
  fileExists,
  listFiles,
  makeDirectory,
  readTextFile,
  removeDirectory,
  removeFile,
  renameFile,
  writeTextFile,
} from '../utils/Files';

const USAGE_INTERVAL_MILLIS = 60_000;
const USAGE_SCREEN_OFF_INTERVAL_MILLIS = 900_000;
const USAGE_FLUSH_TIMEOUT_MILLIS = 1_000;
const USAGE_LAST_TAKES = 2;
const USAGE_SPOOL_LIMIT = 2_000;
const DIAG_LOG_NAME = 'vpn_diag.log';
const DIAG_MAX_BYTES = 256 * 1024;
const DIAG_TAIL_MAX = 4;
const DIAG_LINE_MAX = 160;

export function serviceStateOf(
  transition: string | null,
  liveMatches: boolean,
  requested: boolean,
  hasRuntime: boolean,
): string {
  if (transition !== null) {
    return transition;
  }
  if (liveMatches) {
    return 'STARTED';
  }
  if (requested) {
    return 'STARTING';
  }
  if (!hasRuntime) {
    return 'STOPPED';
  }
  return 'STOPPING';
}

export function serviceSettled(
  state: string,
  liveMatches: boolean,
  hasRuntime: boolean,
  transition: string | null,
  outstanding: number,
): boolean {
  const started = state === 'STARTED' && liveMatches;
  const idle = state === 'STOPPED' && !hasRuntime && transition === null && outstanding === 0;
  return started || idle;
}

export function commandOwner(
  delivery: string,
  attached: boolean,
  control: number | null,
  revision: number,
): number | null {
  if (delivery === 'offered' || !attached) {
    return null;
  }
  return control !== null ? control : revision;
}

export class ServiceFailure {
  code: string;
  message: string | null;

  constructor(code: string, message: string | null = null) {
    this.code = code;
    this.message = message;
  }

  static start(): ServiceFailure {
    return new ServiceFailure('service', null);
  }

  static tun(message: string): ServiceFailure {
    return new ServiceFailure('tun', message);
  }
}

export class RequestToken {
  running: boolean;
  id: number;

  constructor(running: boolean, id: number) {
    this.running = running;
    this.id = id;
  }
}

export class Command {
  revision: number;
  control: number | null;
  request: RequestToken;
  delivery: string;
  attached: boolean;

  constructor(
    revision: number,
    control: number | null,
    request: RequestToken,
    delivery: string = 'preparing',
    attached: boolean = true,
  ) {
    this.revision = revision;
    this.control = control;
    this.request = request;
    this.delivery = delivery;
    this.attached = attached;
  }
}

export class RuntimeState {
  run: RunId;
  options: VpnOptions;
  startedAt: number;
  satisfiedBy: RequestToken | null;

  constructor(run: RunId, options: VpnOptions, startedAt: number, satisfiedBy: RequestToken | null) {
    this.run = run;
    this.options = options;
    this.startedAt = startedAt;
    this.satisfiedBy = satisfiedBy;
  }

  observation(): RunObservation {
    return new RunObservation(this.options, this.startedAt);
  }
}

class ObservationSnapshot {
  seq: number;
  seen: number;
  intent: number;
  wanted: boolean;
  paused: boolean;
  settled: boolean;
  run: RunId | null;
  actual: RunObservation | null;
  owner: number | null;
  failure: string | null;
  failedOperation: number | null;
  failedControl: number | null;
  failureMessage: string | null;

  constructor(
    seq: number,
    seen: number,
    intent: number,
    wanted: boolean,
    paused: boolean,
    settled: boolean,
    run: RunId | null,
    actual: RunObservation | null,
    owner: number | null,
    failure: string | null,
    failedOperation: number | null,
    failedControl: number | null,
    failureMessage: string | null,
  ) {
    this.seq = seq;
    this.seen = seen;
    this.intent = intent;
    this.wanted = wanted;
    this.paused = paused;
    this.settled = settled;
    this.run = run;
    this.actual = actual;
    this.owner = owner;
    this.failure = failure;
    this.failedOperation = failedOperation;
    this.failedControl = failedControl;
    this.failureMessage = failureMessage;
  }
}

export interface ServiceEvents {
  onObservation: (snapshot: string) => void;
  onStopped: (revision: number, control: number) => void;
  onUsageKept: () => void;
}

export class ServiceMachine {
  private vpnConnection: vpnExtension.VpnConnection;
  private bundleName: string;
  private filesDir: string;
  private core: CoreOperations;
  private networkObserver: NetworkObserver | null = null;
  private events: ServiceEvents | null = null;

  private request: RequestToken = new RequestToken(false, 0);
  private command: Command | null = null;
  private runtime: RuntimeState | null = null;
  private transition: string | null = null;
  private failure: ServiceFailure | null = null;
  private intent: number = 0;
  private nextRequestId: number = 0;
  private sequence: number = 0;
  private seen: number = 0;
  private outstanding: number = 0;
  private chain: Promise<void> = Promise.resolve();
  private runGeneration: number = Math.floor(Math.random() * 0x7fffffff);
  private serial: number = 0;

  private sharedState: SharedState = new SharedState();

  private coreStarted: boolean = false;
  private dartSession: number = 0;
  private frameClosedListener: (() => void) | null = null;
  private tunnelOpen: boolean = false;
  private listenersOpen: boolean = false;
  private vpnActive: boolean = false;
  private faultWatch: WatchHandle | null = null;
  private faultRun: RunId | null = null;
  private traffic: TrafficNotifier | null = null;
  private screenSubscriber: commonEventManager.CommonEventSubscriber | null = null;
  private disconnectSubscriber: commonEventManager.CommonEventSubscriber | null = null;
  private screenGeneration: number = 0;
  private screenOff: boolean = false;

  private usageEnabled: boolean = false;
  private usageDir: string;
  private usageTimer: number = -1;
  private usageTimerInterval: number = -1;
  private usageChain: Promise<void> = Promise.resolve();
  private usageEpoch: number = 0;
  private usageKeptPending: boolean = false;
  private lastUsageKept: number = 0;

  constructor(vpnConnection: vpnExtension.VpnConnection, bundleName: string, filesDir: string) {
    this.vpnConnection = vpnConnection;
    this.bundleName = bundleName;
    this.filesDir = filesDir;
    this.core = new CoreOperations();
    this.usageDir = `${filesDir}/usage_spool`;
    this.initCrashDiagnostics();
    this.restoreSharedState();
  }

  setEvents(events: ServiceEvents): void {
    this.events = events;
  }

  setFrameClosedListener(listener: () => void): void {
    this.frameClosedListener = listener;
  }

  private restoreSharedState(): void {
    const candidates: string[] = ['ohos_service_state.json', 'ohos_service_synced.json'];
    for (let i = 0; i < candidates.length; i++) {
      const path = `${this.filesDir}/${candidates[i]}`;
      try {
        if (!fileExists(path)) {
          continue;
        }
        const parsed = JSON.parse(readTextFile(path)) as Record<string, Object>;
        this.sharedState = this.sharedStateFrom(parsed);
        return;
      } catch (error) {
        logWarn(`unable to read ${candidates[i]}: ${errorMessage(error as Error)}`);
      }
    }
  }

  private sharedStateFrom(raw: Record<string, Object>): SharedState {
    if (raw['shared'] instanceof Object) {
      return SharedState.fromJson(raw['shared']);
    }
    return SharedState.fromJson(raw);
  }

  private persistSharedState(): void {
    try {
      const syncedPath = `${this.filesDir}/ohos_service_synced.json`;
      writeTextFile(syncedPath, JSON.stringify(this.sharedState));
    } catch (error) {
      logWarn(`unable to save the service state: ${errorMessage(error as Error)}`);
    }
  }

  async initialize(): Promise<string> {
    if (!this.coreStarted) {
      const answer = coreStart();
      if (answer !== 0) {
        return 'the Concord core did not start';
      }
      if (!this.core.setPassthroughHost()) {
        return 'the Concord platform host did not start';
      }
      this.coreStarted = true;
    }
    this.startNetworkObserver();
    this.startScreenWatch();
    return '';
  }

  private startNetworkObserver(): void {
    if (this.networkObserver === null) {
      this.networkObserver = new NetworkObserver(this.core);
    }
    this.networkObserver.start();
  }

  refresh(): void {
    this.publish();
  }

  private publish(): void {
    const current = this.request;
    const live = this.liveRuntime();
    const liveMatches = live !== null && live.satisfiedBy === current;
    const state = serviceStateOf(this.transition, liveMatches, current.running, this.runtime !== null);
    const active = this.currentCommand();
    const paused = !current.running && active !== null;
    const owner = active !== null
      ? commandOwner(active.delivery, active.attached, active.control, active.revision)
      : null;
    const settled = serviceSettled(state, liveMatches, this.runtime !== null, this.transition, this.outstanding);
    const problem = this.failure !== null && this.command !== null ? this.failure : null;
    const snapshot = new ObservationSnapshot(
      ++this.sequence,
      this.seen,
      this.intent,
      current.running || paused,
      paused,
      settled,
      live !== null ? live.run : null,
      live !== null ? live.observation() : null,
      owner,
      problem !== null ? problem.code : null,
      problem !== null && this.command !== null ? this.command.revision : null,
      problem !== null && this.command !== null ? this.command.control : null,
      problem !== null ? problem.message : null,
    );
    if (this.events !== null) {
      this.events.onObservation(JSON.stringify(snapshot));
    }
  }

  private currentCommand(): Command | null {
    const command = this.command;
    if (command === null) {
      return null;
    }
    return this.isCurrent(command.request) ? command : null;
  }

  private isCurrent(request: RequestToken): boolean {
    return this.request === request;
  }

  private noteRevision(revision: number): void {
    if (revision > this.seen) {
      this.seen = revision;
    }
  }

  private liveRuntime(): RuntimeState | null {
    const runtime = this.runtime;
    if (runtime === null || runtime.satisfiedBy === null) {
      return null;
    }
    return runtime;
  }

  private replace(running: boolean): RequestToken {
    if (!running && this.runtime !== null) {
      this.runtime.satisfiedBy = null;
    }
    this.failure = null;
    this.intent = this.intent + 1;
    this.request = new RequestToken(running, ++this.nextRequestId);
    return this.request;
  }

  private enqueue<T>(work: () => Promise<T>): Promise<T> {
    const next = this.chain.then(work, work);
    this.chain = next.then((): void => {}, (): void => {});
    return next;
  }

  private async stopResources(): Promise<void> {
    await this.flushUsage();
    this.transition = 'STOPPING';
    this.publish();
    try {
      if (this.tunnelOpen) {
        this.tunnelOpen = false;
        try {
          await this.core.stopTun();
        } catch (error) {
          logWarn(`tun.stop failed: ${errorMessage(error as Error)}`);
        }
      }
      if (this.vpnActive) {
        this.vpnActive = false;
        try {
          await this.vpnConnection.destroy();
        } catch (error) {
          logWarn(`vpn destroy failed: ${errorMessage(error as Error)}`);
        }
      }
      if (this.listenersOpen) {
        this.listenersOpen = false;
        try {
          await this.core.stopListener();
        } catch (error) {
          logWarn(`engine.stop failed: ${errorMessage(error as Error)}`);
        }
      }
      this.stopFaultWatch();
      await this.stopTrafficNotifier();
      this.runtime = null;
    } finally {
      this.transition = null;
    }
  }

  private async startResources(
    request: RequestToken,
    options: VpnOptions,
    startedAt: number,
  ): Promise<boolean> {
    this.transition = 'STARTING';
    this.publish();
    try {
      if (!this.isCurrent(request)) {
        return false;
      }
      if (this.runtime !== null || this.tunnelOpen || this.listenersOpen || this.vpnActive) {
        await this.stopResourcesInternal();
      }
      if (!this.isCurrent(request)) {
        return false;
      }
      if (options.enable) {
        const built = buildVpnConfig(options, this.bundleName);
        const fd = await this.vpnConnection.create(built.config);
        this.vpnActive = true;
        const routeCount = built.config.routes !== undefined ? built.config.routes.length : 0;
        logInfo(`vpn created: fd=${fd} routes=${routeCount} dns=${built.addresses.coreDns.join(',')}`);
        if (!this.isCurrent(request)) {
          this.discardFd(fd);
          try {
            await this.vpnConnection.destroy();
            this.vpnActive = false;
          } catch (error) {
            logWarn(`vpn destroy failed: ${errorMessage(error as Error)}`);
          }
          return false;
        }
        try {
          await this.core.startTun(
            fd,
            options,
            tunMtuOf(options),
            built.addresses.address,
            built.addresses.coreDns,
            (socketFd: number): Promise<boolean> => this.protect(socketFd),
          );
        } catch (error) {
          try {
            await this.vpnConnection.destroy();
            this.vpnActive = false;
          } catch (destroyError) {
            logWarn(`vpn destroy failed: ${errorMessage(destroyError as Error)}`);
          }
          throw error as Error;
        }
        this.tunnelOpen = true;
      }
      if (!this.isCurrent(request)) {
        await this.stopResourcesInternal();
        return false;
      }
      await this.core.startListener();
      this.listenersOpen = true;
      if (!this.isCurrent(request)) {
        await this.stopResourcesInternal();
        return false;
      }
      const runtime = new RuntimeState(
        new RunId(this.runGeneration, ++this.serial),
        options,
        startedAt,
        request,
      );
      this.runtime = runtime;
      this.watchFaults(runtime.run);
      this.startTrafficNotifier();
      this.syncUsageTimer();
      return true;
    } catch (error) {
      logError('unable to start the background service', error);
      await this.stopResourcesInternal();
      return false;
    } finally {
      this.transition = null;
    }
  }

  private async stopResourcesInternal(): Promise<void> {
    await this.flushUsage();
    if (this.tunnelOpen) {
      this.tunnelOpen = false;
      try {
        await this.core.stopTun();
      } catch (error) {
        logWarn(`tun.stop failed: ${errorMessage(error as Error)}`);
      }
    }
    if (this.vpnActive) {
      this.vpnActive = false;
      try {
        await this.vpnConnection.destroy();
      } catch (error) {
        logWarn(`vpn destroy failed: ${errorMessage(error as Error)}`);
      }
    }
    if (this.listenersOpen) {
      this.listenersOpen = false;
      try {
        await this.core.stopListener();
      } catch (error) {
        logWarn(`engine.stop failed: ${errorMessage(error as Error)}`);
      }
    }
    this.stopFaultWatch();
    await this.stopTrafficNotifier();
    this.runtime = null;
  }

  private discardFd(fd: number): void {
    try {
      closeDescriptor(fd);
    } catch (_error) {
    }
  }

  private protect(fd: number): Promise<boolean> {
    return this.vpnConnection.protect(fd).then((): boolean => true).catch((error: Object): boolean => {
      logWarn(`vpn protect(${fd}) failed: ${errorMessage(error as Error)}`);
      return false;
    });
  }

  private watchFaults(run: RunId): void {
    this.stopFaultWatch();
    this.faultRun = run;
    this.faultWatch = this.core.watchTunFault((): void => {
      setTimeout((): void => {
        const live = this.liveRuntime();
        if (live !== null && live.run === this.faultRun) {
          this.watchFaults(live.run);
        }
      }, 1000);
    }, (message: string): void => {
      this.handleTunFault(run, message);
    });
  }

  private stopFaultWatch(): void {
    if (this.faultWatch !== null) {
      this.faultWatch.close();
      this.faultWatch = null;
    }
    this.faultRun = null;
  }

  private startTrafficNotifier(): void {
    if (this.traffic === null) {
      this.traffic = new TrafficNotifier(this.core);
    }
    this.calibrateScreenOff();
    this.traffic.start(
      this.sharedState.onlyStatisticsProxy,
      this.sharedState.showStopAction,
      this.sharedState.stopText,
      this.screenOff,
    );
  }

  private calibrateScreenOff(): void {
    if (this.screenSubscriber !== null) {
      return;
    }
    try {
      this.screenOff = !power.isActive();
    } catch (_error) {
      this.screenOff = false;
    }
  }

  private stopTrafficNotifier(): Promise<void> {
    if (this.traffic === null) {
      return Promise.resolve();
    }
    return this.traffic.stop();
  }

  private refreshTrafficNotifier(): void {
    if (this.traffic !== null) {
      this.traffic.update(
        this.sharedState.onlyStatisticsProxy,
        this.sharedState.showStopAction,
        this.sharedState.stopText,
      );
    }
  }

  refreshTrafficNotification(): void {
    if (this.liveRuntime() === null) {
      return;
    }
    this.startTrafficNotifier();
    if (this.traffic !== null) {
      this.traffic.republish();
    }
  }

  private handleTunFault(run: RunId, message: string): void {
    const runtime = this.runtime;
    if (runtime === null || !runtime.run.equals(run)) {
      return;
    }
    this.recordTunFaultDiagnostics(run, message);
    this.stopUsageTimer();
    const request = runtime.satisfiedBy;
    runtime.satisfiedBy = null;
    if (this.liveRuntime() === null) {
      this.runtime = null;
    }
    const current = request !== null && this.isCurrent(request);
    if (current) {
      this.replace(false);
      this.failure = ServiceFailure.tun(message);
    }
    this.outstanding = this.outstanding + 1;
    if (current) {
      this.transition = 'STOPPING';
    }
    this.publish();
    this.enqueue((): Promise<void> => this.stopFaultResources(run)).then((): void => {
      this.finishFaultCleanup(current);
    }, (error: Error): void => {
      logWarn(`tun fault cleanup failed: ${errorMessage(error)}`);
      this.finishFaultCleanup(current);
    });
    if (current && this.command !== null && this.events !== null) {
      this.events.onStopped(
        this.command.revision,
        this.command.control !== null ? this.command.control : this.command.revision,
      );
    }
  }

  private initCrashDiagnostics(): void {
    try {
      initDiagnostics(`${this.filesDir}/${DIAG_LOG_NAME}`);
    } catch (error) {
      logWarn(`diagnostics init failed: ${errorMessage(error as Error)}`);
    }
  }

  private recordTunFaultDiagnostics(run: RunId, message: string): void {
    try {
      const path = `${this.filesDir}/${DIAG_LOG_NAME}`;
      const crash = this.crashTail(path);
      const stamp = new Date().toISOString();
      const suffix = crash.length > 0 ? `; crash=${crash.join(' | ')}` : '';
      this.appendDiagnostic(
        path,
        `[VPN] ${stamp} tun fault run=${run.generation}/${run.serial}: ${this.sanitizeDiagnostic(message)}${suffix}`,
      );
    } catch (error) {
      logWarn(`unable to record diagnostics: ${errorMessage(error as Error)}`);
    }
  }

  private crashTail(path: string): string[] {
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const lines = fileIo.readTextSync(path).split('\n');
      const crash: string[] = [];
      for (let i = 0; i < lines.length; i++) {
        const line = this.sanitizeDiagnostic(lines[i]);
        if (line.indexOf('[CRASH') === 0) {
          crash.push(line);
        }
      }
      if (crash.length > DIAG_TAIL_MAX) {
        return crash.slice(crash.length - DIAG_TAIL_MAX);
      }
      return crash;
    } catch (_error) {
      return [];
    }
  }

  private sanitizeDiagnostic(line: string): string {
    let value = line.trim().replace(/\/[^\s"']+/g, '<path>');
    if (value.length > DIAG_LINE_MAX) {
      value = value.substring(0, DIAG_LINE_MAX);
    }
    return value;
  }

  private appendDiagnostic(path: string, line: string): void {
    try {
      if (fileIo.accessSync(path)) {
        const stat = fileIo.statSync(path);
        if (stat.size > DIAG_MAX_BYTES) {
          writeTextFile(path, '');
        }
      }
      const file = fileIo.openSync(
        path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.APPEND,
      );
      try {
        fileIo.writeSync(file.fd, `${line}\n`);
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      logWarn(`unable to write diagnostics: ${errorMessage(error as Error)}`);
    }
  }

  private finishFaultCleanup(current: boolean): void {
    this.outstanding = this.outstanding - 1;
    if (current) {
      this.transition = null;
    }
    this.publish();
  }

  private async stopFaultResources(run: RunId): Promise<void> {
    if (this.runtime !== null && !this.runtime.run.equals(run)) {
      return;
    }
    if (this.runtime === null && !this.tunnelOpen && !this.listenersOpen && !this.vpnActive) {
      return;
    }
    await this.stopResourcesInternal();
  }

  private async abandon(request: RequestToken, failure: ServiceFailure | null = null): Promise<void> {
    if (!this.isCurrent(request)) {
      return;
    }
    const stopped = this.settleStopped(request);
    await this.reconcileStopped();
    if (stopped === null) {
      return;
    }
    if (failure !== null) {
      this.failure = failure;
      this.publish();
    }
    const command = this.command;
    if (command !== null && this.events !== null) {
      this.events.onStopped(
        command.revision,
        command.control !== null ? command.control : command.revision,
      );
    }
  }

  private settleStopped(request: RequestToken): RequestToken | null {
    if (request !== null && this.isCurrent(request)) {
      return this.replace(false);
    }
    return null;
  }

  private async reconcileStopped(): Promise<void> {
    if (this.runtime !== null && this.runtime.satisfiedBy !== null) {
      return;
    }
    if (this.runtime !== null || this.tunnelOpen || this.listenersOpen || this.vpnActive) {
      await this.enqueue((): Promise<void> => this.stopResourcesInternal());
    }
    this.publish();
  }

  applySharedState(json: string): string {
    let state: SharedState;
    try {
      const parsed = JSON.parse(json) as Record<string, Object>;
      state = SharedState.fromJson(parsed);
    } catch (error) {
      return 'Invalid shared state';
    }
    this.sharedState = state;
    this.persistSharedState();
    this.refreshTrafficNotifier();
    this.publish();
    return '';
  }

  restore(revision: number, autoRun: boolean): Promise<number | null> {
    return this.enqueue((): Promise<number | null> => {
      return Promise.resolve(this.restoreLocked(revision, autoRun));
    });
  }

  private restoreLocked(revision: number, autoRun: boolean): number | null {
    const live = this.liveRuntime();
    const current = this.request;
    if (current.running && (live === null || live.satisfiedBy !== current)) {
      return null;
    }
    if (!current.running && (!autoRun || this.currentCommand() !== null)) {
      return null;
    }
    const time = live !== null ? live.startedAt : 0;
    this.noteRevision(revision);
    this.replace(true);
    this.command = new Command(revision, revision, this.request, 'preparing', true);
    this.publish();
    return time;
  }

  claim(revision: number): Promise<number> {
    return this.enqueue((): Promise<number> => {
      this.noteRevision(revision);
      this.replace(true);
      this.command = new Command(revision, revision, this.request, 'preparing', true);
      this.publish();
      return Promise.resolve(0);
    });
  }

  take(revision: number): number | null {
    const offered = this.currentCommand();
    if (offered === null || offered.delivery !== 'offered') {
      return null;
    }
    this.noteRevision(revision);
    this.command = new Command(revision, offered.control, offered.request, 'preparing', true);
    this.publish();
    return 0;
  }

  async finishStart(revision: number): Promise<void> {
    const cmd = this.currentCommand();
    if (
      cmd === null ||
      cmd.revision !== revision ||
      cmd.delivery !== 'preparing' ||
      !cmd.request.running
    ) {
      return;
    }
    this.noteRevision(revision);
    const request = cmd.request;
    const options = this.sharedState.vpnOptions;
    cmd.delivery = 'submitted';
    this.outstanding = this.outstanding + 1;
    this.publish();
    try {
      let adopted = false;
      await this.enqueue((): Promise<void> => {
        const live = this.liveRuntime();
        if (live !== null && this.isCurrent(request) && (options === null || live.options.enable === options.enable)) {
          live.satisfiedBy = request;
          adopted = true;
          this.publish();
        }
        return Promise.resolve();
      });
      if (adopted) {
        return;
      }
      if (options === null) {
        await this.abandon(request, null);
        return;
      }
      const startedAt = Date.now();
      await this.enqueue((): Promise<void> => {
        return this.startResources(request, options, startedAt).then((): void => {});
      });
      const committed = this.runtime !== null && this.runtime.satisfiedBy === request && this.isCurrent(request);
      if (!committed) {
        await this.abandon(request, ServiceFailure.start());
      }
    } finally {
      this.outstanding = this.outstanding - 1;
      this.publish();
    }
  }

  async cancelCommand(revision: number): Promise<void> {
    const cmd = this.currentCommand();
    if (cmd === null || cmd.revision !== revision || cmd.delivery !== 'preparing' || !cmd.request.running) {
      return;
    }
    this.noteRevision(revision);
    const request = cmd.request;
    cmd.delivery = 'submitted';
    this.outstanding = this.outstanding + 1;
    try {
      let adopted = false;
      await this.enqueue((): Promise<void> => {
        const live = this.liveRuntime();
        if (live !== null && this.isCurrent(request)) {
          live.satisfiedBy = request;
          adopted = true;
          this.publish();
        }
        return Promise.resolve();
      });
      if (adopted) {
        return;
      }
      await this.abandon(request, null);
    } finally {
      this.outstanding = this.outstanding - 1;
      this.publish();
    }
  }

  async stopCommand(expected: number | null, revision: number = 0): Promise<boolean> {
    const prior = this.currentCommand();
    if (expected !== null) {
      if (prior === null || prior.control !== expected || prior.delivery === 'offered') {
        return false;
      }
    }
    if (revision > 0) {
      this.noteRevision(revision);
    }
    this.replace(false);
    this.outstanding = this.outstanding + 1;
    this.publish();
    try {
      await this.enqueue((): Promise<void> => this.stopResourcesWithTransition());
    } finally {
      this.outstanding = this.outstanding - 1;
      this.publish();
    }
    return true;
  }

  private async stopResourcesWithTransition(): Promise<void> {
    await this.stopResources();
    this.publish();
  }

  pause(revision: number, expected: number | null): boolean {
    const previous = this.currentCommand();
    if (previous === null || previous.control !== expected || previous.delivery === 'offered') {
      return false;
    }
    this.noteRevision(revision);
    this.replace(false);
    this.command = new Command(revision, revision, this.request, 'preparing', true);
    this.publish();
    this.enqueue((): Promise<void> => this.stopResourcesWithTransition());
    return true;
  }

  resume(revision: number, expected: number | null): boolean {
    const previous = this.currentCommand();
    if (previous === null || previous.control !== expected || previous.delivery === 'offered') {
      return false;
    }
    this.noteRevision(revision);
    this.replace(true);
    this.command = new Command(revision, revision, this.request, 'preparing', true);
    this.publish();
    return true;
  }

  async restart(
    revision: number,
    expected: number,
    generation: number,
    serial: number,
  ): Promise<boolean> {
    const previous = this.currentCommand();
    const live = this.liveRuntime();
    const options = this.sharedState.vpnOptions;
    if (
      previous === null ||
      previous.control !== expected ||
      previous.delivery !== 'submitted' ||
      this.transition !== null ||
      live === null ||
      live.run.generation !== generation ||
      live.run.serial !== serial ||
      live.satisfiedBy !== previous.request ||
      options === null
    ) {
      return false;
    }
    this.noteRevision(revision);
    const request = this.replace(true);
    const cmd = new Command(revision, expected, request, 'preparing', true);
    this.command = cmd;
    this.outstanding = this.outstanding + 1;
    this.publish();
    try {
      cmd.delivery = 'submitted';
      this.publish();
      const startedAt = Date.now();
      await this.enqueue((): Promise<void> => {
        return this.startResources(request, options, startedAt).then((): void => {});
      });
      const committed = this.runtime !== null && this.runtime.satisfiedBy === request && this.isCurrent(request);
      if (!committed) {
        await this.abandon(request, ServiceFailure.start());
      }
      return committed;
    } finally {
      this.outstanding = this.outstanding - 1;
      this.publish();
    }
  }

  openFrameSession(deliver: (data: Uint8Array) => void, release: () => void): number {
    if (this.dartSession !== 0) {
      this.closeFrameSession();
    }
    let session = 0;
    session = openSession((data: Uint8Array): void => {
      deliver(data);
    }, (): void => {
      if (session !== 0 && this.dartSession === session) {
        this.dartSession = 0;
        if (this.frameClosedListener !== null) {
          this.frameClosedListener();
        }
      }
      release();
    });
    if (session !== 0) {
      this.dartSession = session;
    }
    return session;
  }

  sendFrame(bytes: Uint8Array): boolean {
    if (this.dartSession === 0) {
      return false;
    }
    const sent = coreSend(this.dartSession, bytes);
    if (!sent) {
      this.closeFrameSession();
    }
    return sent;
  }

  closeFrameSession(expected: number = 0): void {
    const session = this.dartSession;
    if (expected !== 0 && expected !== session) {
      return;
    }
    this.dartSession = 0;
    if (session !== 0) {
      closeSession(session);
    }
  }

  setUsageRecording(on: boolean): void {
    this.usageEnabled = on;
    if (!on) {
      this.stopUsageTimer();
      this.core.stopUsage().catch((error: Error): void => {
        logWarn(`usage.stop failed: ${errorMessage(error)}`);
      });
      return;
    }
    this.syncUsageTimer();
  }

  collectUsage(): Promise<void> {
    return this.enqueueUsage((): Promise<void> => this.collectUsageOnce().then((): void => {}));
  }

  private enqueueUsage<T>(work: () => Promise<T>): Promise<T> {
    const next = this.usageChain.then(work, work);
    this.usageChain = next.then((): void => {}, (): void => {});
    return next;
  }

  private async collectUsageOnce(): Promise<boolean> {
    if (!this.usageEnabled) {
      return false;
    }
    const epoch = this.usageEpoch;
    try {
      const raw = await this.core.takeUsage();
      if (!this.usageEnabled || epoch !== this.usageEpoch) {
        return false;
      }
      const batch = JSON.parse(raw) as Record<string, Object>;
      const id = batch['id'];
      if (typeof id !== 'number' || (id as number) === 0) {
        return false;
      }
      const keptId = id as number;
      if (keptId !== this.lastUsageKept) {
        this.ensureUsageDir();
        const path = `${this.usageDir}/${keptId}.json`;
        const tmp = `${this.usageDir}/kept.tmp`;
        writeTextFile(tmp, raw);
        try {
          renameFile(tmp, path);
        } catch (_error) {
          removeFile(tmp);
          throw new Error(`Unable to keep ${keptId}.json`);
        }
        this.lastUsageKept = keptId;
        this.trimUsageSpool();
      }
      await this.core.ackUsage(keptId);
      this.usageKeptPending = true;
      if (!this.screenOff) {
        this.flushUsageKept();
      }
      return true;
    } catch (error) {
      logWarn(`usage collection failed: ${errorMessage(error as Error)}`);
      throw error as Error;
    }
  }

  private trimUsageSpool(): void {
    try {
      const names = this.listUsage();
      const excess = names.length - USAGE_SPOOL_LIMIT;
      for (let i = 0; i < excess; i++) {
        removeFile(`${this.usageDir}/${names[i]}`);
      }
    } catch (error) {
      logWarn(`unable to trim usage spool: ${errorMessage(error as Error)}`);
    }
  }

  private flushUsageKept(): void {
    if (!this.usageKeptPending) {
      return;
    }
    this.usageKeptPending = false;
    if (this.events !== null) {
      this.events.onUsageKept();
    }
  }

  private syncUsageTimer(): void {
    if (this.usageEnabled && this.liveRuntime() !== null) {
      this.startUsageTimer();
    } else {
      this.stopUsageTimer();
    }
  }

  private startUsageTimer(): void {
    const interval = this.screenOff ? USAGE_SCREEN_OFF_INTERVAL_MILLIS : USAGE_INTERVAL_MILLIS;
    if (this.usageTimer !== -1 && this.usageTimerInterval === interval) {
      return;
    }
    this.stopUsageTimer();
    this.usageTimerInterval = interval;
    this.usageTimer = setInterval((): void => {
      if (!this.usageEnabled || this.liveRuntime() === null) {
        this.stopUsageTimer();
        return;
      }
      this.collectUsage().catch((error: Error): void => {
        logWarn(`usage collection failed: ${errorMessage(error)}`);
      });
    }, interval);
  }

  private stopUsageTimer(): void {
    if (this.usageTimer !== -1) {
      clearInterval(this.usageTimer);
      this.usageTimer = -1;
    }
    this.usageTimerInterval = -1;
  }

  private async flushUsage(): Promise<void> {
    this.stopUsageTimer();
    if (!this.usageEnabled || !this.coreStarted) {
      this.flushUsageKept();
      return;
    }
    if (!this.tunnelOpen && !this.vpnActive && !this.listenersOpen) {
      this.flushUsageKept();
      return;
    }
    try {
      await this.withUsageTimeout(this.flushUsageBatches());
    } catch (error) {
      logWarn(`usage flush failed: ${errorMessage(error as Error)}`);
    }
    this.flushUsageKept();
  }

  private async flushUsageBatches(): Promise<void> {
    for (let i = 0; i < USAGE_LAST_TAKES; i++) {
      const kept = await this.enqueueUsage((): Promise<boolean> => this.collectUsageOnce());
      if (!kept) {
        break;
      }
    }
  }

  private withUsageTimeout(work: Promise<void>): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
      const timer = setTimeout((): void => {
        reject(new Error('usage flush timed out'));
      }, USAGE_FLUSH_TIMEOUT_MILLIS);
      work.then((): void => {
        clearTimeout(timer);
        resolve();
      }, (error: Error): void => {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  listUsage(): string[] {
    try {
      if (!fileExists(this.usageDir)) {
        return [];
      }
      const names = listFiles(this.usageDir);
      const kept = names.filter((name: string): boolean => /^[0-9]{1,18}\.json$/.test(name));
      kept.sort((a: string, b: string): number => {
        const left = Number(a.substring(0, a.length - 5));
        const right = Number(b.substring(0, b.length - 5));
        return left - right;
      });
      return kept;
    } catch (error) {
      logWarn(`unable to list usage: ${errorMessage(error as Error)}`);
      return [];
    }
  }

  readUsage(name: string): string {
    if (!/^[0-9]{1,18}\.json$/.test(name)) {
      throw new Error(`Not a kept batch: ${name}`);
    }
    return readTextFile(`${this.usageDir}/${name}`);
  }

  dropUsage(name: string): void {
    if (!/^[0-9]{1,18}\.json$/.test(name)) {
      throw new Error(`Not a kept batch: ${name}`);
    }
    const path = `${this.usageDir}/${name}`;
    if (fileExists(path)) {
      removeFile(path);
    }
  }

  async clearUsage(): Promise<void> {
    this.stopUsageTimer();
    this.usageEnabled = false;
    this.usageKeptPending = false;
    const epoch = ++this.usageEpoch;
    await this.enqueueUsage((): Promise<void> => this.clearUsageWork(epoch));
  }

  private async clearUsageWork(epoch: number): Promise<void> {
    try {
      await this.core.stopUsage();
    } catch (error) {
      logWarn(`usage.stop failed: ${errorMessage(error as Error)}`);
    }
    if (epoch !== this.usageEpoch) {
      return;
    }
    try {
      if (fileExists(this.usageDir)) {
        removeDirectory(this.usageDir);
      }
      this.lastUsageKept = 0;
    } catch (error) {
      logWarn(`unable to clear usage: ${errorMessage(error as Error)}`);
      throw error as Error;
    }
  }

  private ensureUsageDir(): void {
    if (!fileExists(this.usageDir)) {
      makeDirectory(this.usageDir);
    }
  }

  private startScreenWatch(): void {
    if (this.screenSubscriber !== null) {
      return;
    }
    try {
      this.screenOff = !power.isActive();
    } catch (_error) {
      this.screenOff = false;
    }
    const generation = ++this.screenGeneration;
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [
        commonEventManager.Support.COMMON_EVENT_SCREEN_OFF,
        commonEventManager.Support.COMMON_EVENT_SCREEN_ON,
        commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED,
      ],
    };
    commonEventManager.createSubscriber(info).then((subscriber: commonEventManager.CommonEventSubscriber): void => {
      if (generation !== this.screenGeneration) {
        try {
          commonEventManager.unsubscribe(subscriber);
        } catch (_error) {
        }
        return;
      }
      try {
        commonEventManager.subscribe(subscriber, (error: BusinessError, data: commonEventManager.CommonEventData): void => {
          if (error !== undefined && error !== null) {
            return;
          }
          if (data === undefined || data === null) {
            return;
          }
          this.handleCommonEvent(data.event);
        });
        this.screenSubscriber = subscriber;
      } catch (error) {
        logWarn(`screen subscribe failed: ${errorMessage(error as Error)}`);
      }
    }).catch((error: Error): void => {
      logWarn(`screen subscriber failed: ${errorMessage(error)}`);
    });
    this.subscribeDisconnect(generation);
  }

  private subscribeDisconnect(generation: number): void {
    if (this.disconnectSubscriber !== null) {
      return;
    }
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [ACTION_DISCONNECT_VPN],
      publisherBundleName: PACKAGE_NAME,
    };
    commonEventManager.createSubscriber(info).then((subscriber: commonEventManager.CommonEventSubscriber): void => {
      if (generation !== this.screenGeneration) {
        try {
          commonEventManager.unsubscribe(subscriber);
        } catch (_error) {
        }
        return;
      }
      try {
        commonEventManager.subscribe(subscriber, (error: BusinessError, data: commonEventManager.CommonEventData): void => {
          if (error !== undefined && error !== null) {
            return;
          }
          if (data === undefined || data === null) {
            return;
          }
          this.handleCommonEvent(data.event);
        });
        this.disconnectSubscriber = subscriber;
      } catch (error) {
        logWarn(`disconnect subscribe failed: ${errorMessage(error as Error)}`);
      }
    }).catch((error: Error): void => {
      logWarn(`disconnect subscriber failed: ${errorMessage(error)}`);
    });
  }

  private stopScreenWatch(): void {
    this.screenGeneration++;
    const subscriber = this.screenSubscriber;
    this.screenSubscriber = null;
    if (subscriber !== null) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (error) {
        logWarn(`screen unsubscribe failed: ${errorMessage(error as Error)}`);
      }
    }
    const disconnect = this.disconnectSubscriber;
    this.disconnectSubscriber = null;
    if (disconnect !== null) {
      try {
        commonEventManager.unsubscribe(disconnect);
      } catch (error) {
        logWarn(`disconnect unsubscribe failed: ${errorMessage(error as Error)}`);
      }
    }
  }

  private handleCommonEvent(event: string): void {
    if (event === ACTION_DISCONNECT_VPN) {
      this.disconnectFromNotification();
      return;
    }
    if (event === commonEventManager.Support.COMMON_EVENT_SCREEN_OFF) {
      if (!this.screenOff) {
        this.screenOff = true;
        this.syncUsageTimer();
      }
      if (this.traffic !== null) {
        this.traffic.setScreenOff(true);
      }
      return;
    }
    if (
      event === commonEventManager.Support.COMMON_EVENT_SCREEN_ON ||
      event === commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED
    ) {
      const wasOff = this.screenOff;
      this.screenOff = false;
      if (wasOff) {
        this.syncUsageTimer();
        this.flushUsageKept();
      }
      if (this.traffic !== null) {
        this.traffic.setScreenOff(false);
      }
    }
  }

  private disconnectFromNotification(): void {
    const command = this.currentCommand();
    if (command === null && !this.request.running && this.runtime === null && this.transition === null) {
      return;
    }
    this.stopCommand(null, 0).then((stopped: boolean): void => {
      if (!stopped || command === null || this.events === null) {
        return;
      }
      this.events.onStopped(
        command.revision,
        command.control !== null ? command.control : command.revision,
      );
    }).catch((error: Error): void => {
      logWarn(`notification disconnect failed: ${errorMessage(error)}`);
    });
  }

  async shutdown(): Promise<void> {
    this.stopUsageTimer();
    this.stopScreenWatch();
    this.closeFrameSession();
    if (this.networkObserver !== null) {
      this.networkObserver.stop();
      this.networkObserver = null;
    }
    await this.enqueue((): Promise<void> => this.stopResourcesInternal());
    this.flushUsageKept();
    this.publish();
    this.core.close();
  }

  coreOperations(): CoreOperations {
    return this.core;
  }
}
