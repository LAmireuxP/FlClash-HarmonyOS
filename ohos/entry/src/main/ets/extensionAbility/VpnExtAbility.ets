import { vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { rpc } from '@kit.IPCKit';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { ChunkedReader, ChunkedSender, textOf } from '../utils/Rpc';
import { CallbackCode, PACKAGE_NAME, RpcCode } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';
import { ServiceMachine } from '../service/ServiceMachine';
import { recordOf } from '../models/State';
import { cancelTrafficNotification } from '../managers/TrafficNotification';

export class ServiceStub extends rpc.RemoteObject {
  private host: VpnExtAbility;
  private reader: ChunkedReader = new ChunkedReader();

  constructor(descriptor: string, host: VpnExtAbility) {
    super(descriptor);
    this.host = host;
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
    if (code === RpcCode.BIND_CALLBACK) {
      const remote = send.readRemoteObject();
      if (remote !== undefined) {
        this.host.bindCallback(remote as rpc.RemoteObject);
      }
      return true;
    }
    if (code === RpcCode.COMMAND) {
      const bytes = this.reader.read(send);
      if (bytes === null) {
        return true;
      }
      this.host.handleCommand(textOf(bytes));
      return true;
    }
    if (code === RpcCode.FRAME_SEND) {
      const bytes = this.reader.read(send);
      if (bytes === null) {
        return true;
      }
      this.host.handleFrame(bytes);
      return true;
    }
    return false;
  }
}

export default class VpnExtAbility extends VpnExtensionAbility {
  private vpnConnection: vpnExtension.VpnConnection | undefined = undefined;
  private machine: ServiceMachine | undefined = undefined;
  private stub: ServiceStub | undefined = undefined;
  private callback: rpc.RemoteObject | undefined = undefined;
  private sender: ChunkedSender = new ChunkedSender();
  private sendTail: Promise<void> = Promise.resolve();

  onCreate(want: Want): void {
    this.vpnConnection = vpnExtension.createVpnConnection(this.context);
    const filesDir = this.context.getApplicationContext().filesDir;
    const bundleName = PACKAGE_NAME;
    const machine = new ServiceMachine(this.vpnConnection, bundleName, filesDir);
    this.machine = machine;
    machine.setEvents({
      onObservation: (snapshot: string): void => {
        this.sendText({ 't': 'observation', 'snapshot': snapshot });
      },
      onStopped: (revision: number, control: number): void => {
        this.sendText({ 't': 'stopped', 'revision': revision, 'control': control });
      },
      onUsageKept: (): void => {
        this.sendText({ 't': 'usageKept' });
      },
    });
    machine.setFrameClosedListener((): void => {
      this.sendText({ 't': 'frameClosed' });
    });
  }

  onConnect(want: Want): rpc.RemoteObject {
    if (this.stub === undefined) {
      this.stub = new ServiceStub('ServiceStub', this);
    }
    return this.stub;
  }

  onDisconnect(want: Want): void {
    this.callback = undefined;
    this.stub?.clearReader();
    this.machine?.closeFrameSession();
  }

  onDestroy(): void {
    const machine = this.machine;
    this.machine = undefined;
    this.callback = undefined;
    this.stub?.clearReader();
    cancelTrafficNotification();
    if (machine !== undefined) {
      machine.shutdown().catch((error: Error): void => {
        logWarn(`shutdown failed: ${errorMessage(error)}`);
      });
    } else {
      this.vpnConnection?.destroy().catch((error: Error): void => {
        logWarn(`vpn destroy failed: ${errorMessage(error)}`);
      });
    }
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_MODERATE) {
      this.machine?.coreOperations().setPressure(1);
    } else if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW) {
      this.machine?.coreOperations().setPressure(2);
    } else if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL) {
      this.machine?.coreOperations().setPressure(3);
      this.machine?.coreOperations().forceGC();
    }
  }

  bindCallback(remote: rpc.RemoteObject): void {
    this.callback = remote;
  }

  private sendText(message: Record<string, Object>): void {
    const callback = this.callback;
    if (callback === undefined) {
      return;
    }
    this.sendTail = this.sendTail.then((): Promise<void> => {
      if (this.callback !== callback) {
        return Promise.resolve();
      }
      return this.sender.sendText(callback, CallbackCode.TEXT, JSON.stringify(message), null)
        .then((): void => {})
        .catch((error: Error): void => {
          logWarn(`callback text failed: ${errorMessage(error)}`);
        });
    }).catch((): void => {});
  }

  private sendFrameToApp(bytes: Uint8Array): void {
    const callback = this.callback;
    if (callback === undefined) {
      return;
    }
    const copy = new Uint8Array(bytes);
    this.sendTail = this.sendTail.then((): Promise<void> => {
      if (this.callback !== callback) {
        return Promise.resolve();
      }
      return this.sender.sendBytes(callback, CallbackCode.FRAME, copy, null)
        .then((): void => {})
        .catch((error: Error): void => {
          logWarn(`callback frame failed: ${errorMessage(error)}`);
        });
    }).catch((): void => {});
  }

  handleFrame(bytes: Uint8Array): void {
    const machine = this.machine;
    if (machine === undefined) {
      return;
    }
    if (!machine.sendFrame(bytes)) {
      this.sendText({ 't': 'frameClosed' });
    }
  }

  handleCommand(text: string): void {
    let id = 0;
    let method = '';
    let args: Object | undefined = undefined;
    try {
      const parsed = JSON.parse(text) as Record<string, Object>;
      if (typeof parsed['id'] === 'number') {
        id = parsed['id'] as number;
      }
      if (typeof parsed['method'] === 'string') {
        method = parsed['method'] as string;
      }
      args = parsed['args'];
    } catch (error) {
      logWarn(`unreadable command: ${errorMessage(error as Error)}`);
      return;
    }
    this.runCommand(id, method, args);
  }

  private async runCommand(id: number, method: string, args: Object | undefined): Promise<void> {
    try {
      const value = await this.command(method, args);
      const result: Record<string, Object> = {
        't': 'result',
        'id': id,
        'ok': true,
      };
      if (value !== null) {
        result['value'] = value;
      }
      this.sendText(result);
    } catch (error) {
      const message = errorMessage(error as Error);
      logWarn(`${method} failed: ${message}`);
      this.sendText({
        't': 'result',
        'id': id,
        'ok': false,
        'error': message,
      });
    }
  }

  private numberArg(args: Object | undefined, key: string): number {
    const record = recordOf(args);
    const value = record[key];
    if (typeof value === 'number') {
      return value as number;
    }
    return 0;
  }

  private nullableNumberArg(args: Object | undefined, key: string): number | null {
    const record = recordOf(args);
    const value = record[key];
    if (typeof value === 'number') {
      return value as number;
    }
    return null;
  }

  private boolArg(args: Object | undefined, key: string): boolean {
    return recordOf(args)[key] === true;
  }

  private stringArg(args: Object | undefined): string {
    if (typeof args === 'string') {
      return args as string;
    }
    return '';
  }

  private async command(method: string, args: Object | undefined): Promise<Object | null> {
    const machine = this.machine;
    if (machine === undefined) {
      throw new Error('the VPN extension is not ready');
    }
    switch (method) {
      case 'init':
        return await machine.initialize();
      case 'syncState':
        return machine.applySharedState(this.stringArg(args));
      case 'refresh':
        machine.refresh();
        return null;
      case 'claim':
        return await machine.claim(this.numberArg(args, 'revision'));
      case 'take':
        return machine.take(this.numberArg(args, 'revision'));
      case 'start':
        await machine.finishStart(this.numberArg(args, 'revision'));
        return null;
      case 'cancel':
        await machine.cancelCommand(this.numberArg(args, 'revision'));
        return null;
      case 'restore':
        return await machine.restore(this.numberArg(args, 'revision'), this.boolArg(args, 'autoRun'));
      case 'stop':
        return (await machine.stopCommand(null, this.numberArg(args, 'revision'))) ? 0 : null;
      case 'rollback':
        return (await machine.stopCommand(
          this.numberArg(args, 'expected'),
          this.numberArg(args, 'revision'),
        )) ? 0 : null;
      case 'pause':
        return machine.pause(this.numberArg(args, 'revision'), this.nullableNumberArg(args, 'expected')) ? 0 : null;
      case 'resume':
        return machine.resume(this.numberArg(args, 'revision'), this.nullableNumberArg(args, 'expected')) ? 0 : null;
      case 'restart':
        return (await machine.restart(
          this.numberArg(args, 'revision'),
          this.numberArg(args, 'expected'),
          this.numberArg(args, 'generation'),
          this.numberArg(args, 'serial'),
        )) ? 0 : null;
      case 'frameOpen': {
        let sessions: number = 0;
        sessions = machine.openFrameSession((data: Uint8Array): void => {
          this.sendFrameToApp(data);
        }, (): void => {});
        return sessions;
      }
      case 'frameClose':
        machine.closeFrameSession();
        return null;
      case 'setUsageRecording':
        machine.setUsageRecording(this.boolArg(args, 'on'));
        return null;
      case 'collectUsage':
        await machine.collectUsage();
        return null;
      case 'listUsage':
        return machine.listUsage();
      case 'readUsage':
        return machine.readUsage(this.stringArg(args));
      case 'dropUsage':
        machine.dropUsage(this.stringArg(args));
        return null;
      case 'clearUsage':
        await machine.clearUsage();
        return null;
      case 'refreshTrafficNotification':
        machine.refreshTrafficNotification();
        return null;
      default:
        throw new Error(`unknown command: ${method}`);
    }
  }
}
