import { bundleManager, common, Want } from '@kit.AbilityKit';
import { rpc } from '@kit.IPCKit';
import { vpnExtension } from '@kit.NetworkKit';
import { ChunkedReader, ChunkedSender, textOf } from '../utils/Rpc';
import { CallbackCode, RpcCode } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

const CONNECT_TIMEOUT_MS = 15_000;
const STATE_COMMAND_TIMEOUT_MS = 15_000;
const INIT_COMMAND_TIMEOUT_MS = 30_000;
const USAGE_COMMAND_TIMEOUT_MS = 60_000;
const SERVICE_COMMAND_TIMEOUT_MS = 300_000;

function commandTimeout(method: string): number {
  switch (method) {
    case 'refresh':
    case 'frameOpen':
    case 'frameClose':
    case 'refreshTrafficNotification':
    case 'setUsageRecording':
    case 'syncState':
    case 'listUsage':
    case 'readUsage':
    case 'dropUsage':
    case 'take':
    case 'pause':
    case 'resume':
      return STATE_COMMAND_TIMEOUT_MS;
    case 'init':
      return INIT_COMMAND_TIMEOUT_MS;
    case 'collectUsage':
    case 'clearUsage':
      return USAGE_COMMAND_TIMEOUT_MS;
    default:
      return SERVICE_COMMAND_TIMEOUT_MS;
  }
}

class PendingCommand {
  resolve: (value: Object | null) => void;
  reject: (error: Error) => void;
  timer: number;

  constructor(resolve: (value: Object | null) => void, reject: (error: Error) => void, timer: number) {
    this.resolve = resolve;
    this.reject = reject;
    this.timer = timer;
  }
}

class AppCallbackStub extends rpc.RemoteObject {
  private reader: ChunkedReader = new ChunkedReader();
  private bridge: ExtensionBridge;

  constructor(descriptor: string, bridge: ExtensionBridge) {
    super(descriptor);
    this.bridge = bridge;
  }

  clearReader(): void {
    this.reader.clear();
  }

  onRemoteMessageRequest(
    code: number,
    send: rpc.MessageSequence,
    reply: rpc.MessageSequence,
    option: rpc.MessageOption,
  ): boolean | Promise<boolean> {
    if (code === CallbackCode.TEXT) {
      const bytes = this.reader.read(send);
      if (bytes !== null) {
        this.bridge.onText(textOf(bytes));
      }
    } else if (code === CallbackCode.FRAME) {
      const bytes = this.reader.read(send);
      if (bytes !== null) {
        this.bridge.onFrame(bytes);
      }
    }
    return true;
  }
}

export interface BridgeCallbacks {
  onObservation: (snapshot: string) => void;
  onStopped: (revision: number, control: number) => void;
  onFrame: (bytes: Uint8Array) => void;
  onFrameClosed: () => void;
  onUsageKept: () => void;
  onDisconnected: () => void;
}

export class ExtensionBridge {
  private context: common.UIAbilityContext;
  private bundleName: string;
  private callbacks: BridgeCallbacks;
  private sender: ChunkedSender = new ChunkedSender();
  private remote: rpc.RemoteObject | null = null;
  private connectionId: number = -1;
  private connecting: Promise<void> | null = null;
  private pending: Map<number, PendingCommand> = new Map<number, PendingCommand>();
  private nextId: number = 0;
  private callbackStub: AppCallbackStub | null = null;
  private frameTail: Promise<void> = Promise.resolve();
  private closed: boolean = false;

  constructor(context: common.UIAbilityContext, bundleName: string, callbacks: BridgeCallbacks) {
    this.context = context;
    this.bundleName = bundleName;
    this.callbacks = callbacks;
  }

  hasConnection(): boolean {
    return this.remote !== null;
  }

  private connect(): Promise<void> {
    if (this.closed) {
      return Promise.reject(new Error('the service bridge is closed'));
    }
    if (this.remote !== null) {
      return Promise.resolve();
    }
    if (this.connecting !== null) {
      return this.connecting;
    }
    const pending = this.open();
    this.connecting = pending;
    pending.then((): void => {
      if (this.connecting === pending) {
        this.connecting = null;
      }
    }).catch((): void => {
      if (this.connecting === pending) {
        this.connecting = null;
      }
    });
    return pending;
  }

  private async open(): Promise<void> {
    const want: Want = {
      bundleName: this.bundleName,
      abilityName: 'VpnExtAbility',
    };
    try {
      await vpnExtension.startVpnExtensionAbility(want);
    } catch (error) {
      logWarn(`startVpnExtensionAbility: ${errorMessage(error as Error)}`);
    }
    await this.connectService(want);
  }

  private connectService(want: Want): Promise<void> {
    if (this.closed) {
      return Promise.reject(new Error('the service bridge is closed'));
    }
    return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
      let id = -1;
      let settled = false;
      let timer = -1;
      const stub = new AppCallbackStub('FlClashCallback', this);
      this.callbackStub = stub;
      const disconnect = (): void => {
        if (id >= 0) {
          this.context.disconnectServiceExtensionAbility(id).catch((error: Error): void => {
            logWarn(`disconnectServiceExtensionAbility: ${errorMessage(error)}`);
          });
        }
      };
      const settle = (error: Error | null): boolean => {
        if (settled) {
          return false;
        }
        settled = true;
        clearTimeout(timer);
        if (error === null) {
          resolve();
        } else {
          reject(error);
        }
        return true;
      };
      timer = setTimeout((): void => {
        if (!settle(new Error('connectServiceExtensionAbility timed out'))) {
          return;
        }
        if (this.callbackStub === stub) {
          this.callbackStub = null;
        }
        this.remote = null;
        this.connectionId = -1;
        disconnect();
      }, CONNECT_TIMEOUT_MS);
      id = this.context.connectServiceExtensionAbility(want, {
        onConnect: (elementName: bundleManager.ElementName, remote: rpc.RemoteObject): void => {
          if (settled || this.closed) {
            disconnect();
            return;
          }
          this.bind(remote, stub).then((): void => {
            if (settled || this.closed) {
              if (this.callbackStub === stub) {
                this.callbackStub = null;
              }
              disconnect();
              return;
            }
            this.connectionId = id;
            this.remote = remote;
            settle(null);
          }).catch((error: Error): void => {
            if (settled) {
              disconnect();
              return;
            }
            if (this.callbackStub === stub) {
              this.callbackStub = null;
            }
            this.remote = null;
            this.connectionId = -1;
            disconnect();
            settle(error);
          });
        },
        onDisconnect: (elementName: bundleManager.ElementName): void => {
          if (id !== this.connectionId) {
            return;
          }
          this.handleDisconnect();
          settle(new Error('the service extension disconnected'));
        },
        onFailed: (code: number): void => {
          if (settled) {
            return;
          }
          this.remote = null;
          this.connectionId = -1;
          if (this.callbackStub === stub) {
            this.callbackStub = null;
          }
          settle(new Error(`connectServiceExtensionAbility failed: ${code}`));
        },
      } as common.ConnectOptions);
    });
  }

  private async bind(remote: rpc.RemoteObject, stub: AppCallbackStub): Promise<void> {
    const options = new rpc.MessageOption();
    options.setAsync(false);
    const send = rpc.MessageSequence.create();
    const reply = rpc.MessageSequence.create();
    try {
      send.writeRemoteObject(stub);
      await remote.sendMessageRequest(RpcCode.BIND_CALLBACK, send, reply, options);
    } finally {
      send.reclaim();
      reply.reclaim();
    }
  }

  private handleDisconnect(): void {
    this.remote = null;
    this.connectionId = -1;
    this.callbackStub?.clearReader();
    this.callbackStub = null;
    this.rejectPending(new Error('the service extension disconnected'));
    this.callbacks.onDisconnected();
  }

  private rejectPending(error: Error): void {
    const entries: PendingCommand[] = [];
    this.pending.forEach((entry: PendingCommand): void => {
      entries.push(entry);
    });
    this.pending.clear();
    for (let i = 0; i < entries.length; i++) {
      clearTimeout(entries[i].timer);
      entries[i].reject(error);
    }
  }

  async command(method: string, args: Object | undefined = undefined): Promise<Object | null> {
    await this.connect();
    const remote = this.remote;
    if (remote === null) {
      throw new Error('the service extension is not connected');
    }
    const id = ++this.nextId;
    let resolve_: (value: Object | null) => void = (_value: Object | null): void => {};
    let reject_: (error: Error) => void = (_error: Error): void => {};
    const promise = new Promise<Object | null>((resolve: (value: Object | null) => void, reject: (error: Error) => void): void => {
      resolve_ = resolve;
      reject_ = reject;
    });
    const timer = setTimeout((): void => {
      const entry = this.pending.get(id);
      if (entry !== undefined) {
        this.pending.delete(id);
        entry.reject(new Error(`${method} timed out`));
      }
    }, commandTimeout(method));
    this.pending.set(id, new PendingCommand(resolve_, reject_, timer));
    const message: Record<string, Object> = { 'id': id, 'method': method };
    if (args !== undefined) {
      message['args'] = args;
    }
    try {
      await this.sender.sendText(remote, RpcCode.COMMAND, JSON.stringify(message), null);
    } catch (error) {
      const entry = this.pending.get(id);
      if (entry !== undefined) {
        this.pending.delete(id);
        clearTimeout(entry.timer);
      }
      throw error as Error;
    }
    return promise;
  }

  async sendFrame(bytes: Uint8Array): Promise<void> {
    await this.connect();
    const remote = this.remote;
    if (remote === null) {
      throw new Error('the service extension is not connected');
    }
    const send = this.frameTail.then((): Promise<void> => {
      const current = this.remote;
      if (current === null) {
        throw new Error('the service extension is not connected');
      }
      return this.sender.sendBytes(current, RpcCode.FRAME_SEND, bytes, null).then((): void => {});
    });
    this.frameTail = send.then((): void => {}, (): void => {});
    return send;
  }

  onText(text: string): void {
    let parsed: Record<string, Object>;
    try {
      parsed = JSON.parse(text) as Record<string, Object>;
    } catch (error) {
      logWarn(`unreadable service callback: ${errorMessage(error as Error)}`);
      return;
    }
    const kind = parsed['t'];
    if (kind === 'result') {
      const id = parsed['id'];
      if (typeof id !== 'number') {
        return;
      }
      const entry = this.pending.get(id as number);
      if (entry === undefined) {
        return;
      }
      this.pending.delete(id as number);
      clearTimeout(entry.timer);
      if (parsed['ok'] === true) {
        const value = parsed['value'];
        entry.resolve(value === undefined ? null : value);
      } else {
        const message = typeof parsed['error'] === 'string' ? parsed['error'] as string : 'service call failed';
        entry.reject(new Error(message));
      }
      return;
    }
    if (kind === 'observation' && typeof parsed['snapshot'] === 'string') {
      this.callbacks.onObservation(parsed['snapshot'] as string);
      return;
    }
    if (kind === 'stopped') {
      const revision = typeof parsed['revision'] === 'number' ? parsed['revision'] as number : 0;
      const control = typeof parsed['control'] === 'number' ? parsed['control'] as number : revision;
      this.callbacks.onStopped(revision, control);
      return;
    }
    if (kind === 'frameClosed') {
      this.callbacks.onFrameClosed();
      return;
    }
    if (kind === 'usageKept') {
      this.callbacks.onUsageKept();
    }
  }

  onFrame(bytes: Uint8Array): void {
    this.callbacks.onFrame(bytes);
  }

  async shutdown(): Promise<void> {
    this.closed = true;
    this.rejectPending(new Error('the service bridge is closed'));
    const id = this.connectionId;
    this.connectionId = -1;
    this.remote = null;
    this.callbackStub?.clearReader();
    this.callbackStub = null;
    if (id >= 0) {
      try {
        await this.context.disconnectServiceExtensionAbility(id);
      } catch (error) {
        logWarn(`disconnectServiceExtensionAbility: ${errorMessage(error as Error)}`);
      }
    }
  }
}
