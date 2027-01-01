import {
  Any,
  EventChannel,
  EventSink,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StreamHandler,
} from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { BridgeCallbacks, ExtensionBridge } from './ExtensionBridge';
import {
  FRAMES_CHANNEL,
  OBSERVATION_CHANNEL,
  PACKAGE_NAME,
  SERVICE_CHANNEL,
} from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';
import NotificationManager from '../managers/NotificationManager';

function recordOfArgs(value: Object | null | undefined): Record<string, Object> {
  const record: Record<string, Object> = {};
  if (value instanceof Map) {
    const map = value as Map<Object, Object>;
    map.forEach((item: Object, key: Object): void => {
      record[`${key}`] = item;
    });
  } else if (value instanceof Object) {
    const source = value as Record<string, Object>;
    const keys = Object.keys(source);
    for (let i = 0; i < keys.length; i++) {
      record[keys[i]] = source[keys[i]];
    }
  }
  return record;
}

export interface CrashDiagnosticsSource {
  recentCrashTail(): string;
}

class FramesHandler implements MethodCallHandler {
  private plugin: ServicePlugin;

  constructor(plugin: ServicePlugin) {
    this.plugin = plugin;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.plugin.onFramesCall(call, result);
  }
}

class ObservationStreamHandler implements StreamHandler {
  private plugin: ServicePlugin;

  constructor(plugin: ServicePlugin) {
    this.plugin = plugin;
  }

  onListen(args: Any, events: EventSink): void {
    let id = 0;
    if (typeof args === 'number') {
      id = args as number;
    } else if (typeof args === 'string') {
      id = Number(args as string);
    }
    this.plugin.attachObserver(id, events);
  }

  onCancel(args: Any): void {
    this.plugin.detachObserver();
  }
}

export default class ServicePlugin implements FlutterPlugin, MethodCallHandler {
  private bridge: ExtensionBridge;
  private channel: MethodChannel | undefined = undefined;
  private framesChannel: MethodChannel | undefined = undefined;
  private observations: EventChannel | undefined = undefined;
  private observerId: number | null = null;
  private observerSink: EventSink | null = null;
  private notifications: NotificationManager;
  private crashSource: CrashDiagnosticsSource | undefined;
  private background: boolean = false;
  private frameSession: number = 0;

  constructor(
    context: common.UIAbilityContext,
    notifications: NotificationManager,
    crashSource?: CrashDiagnosticsSource,
  ) {
    this.notifications = notifications;
    this.crashSource = crashSource;
    const callbacks: BridgeCallbacks = {
      onObservation: (snapshot: string): void => {
        this.handleObservation(snapshot);
      },
      onStopped: (revision: number, control: number): void => {
        const report = new Map<string, Object>();
        report.set('revision', revision);
        report.set('control', control);
        this.channel?.invokeMethod('stopped', report);
      },
      onFrame: (bytes: Uint8Array): void => {
        this.pushFrame(bytes);
      },
      onFrameClosed: (): void => {
        this.pushFrameClosed();
      },
      onUsageKept: (): void => {
        this.channel?.invokeMethod('usageKept', null);
      },
      onDisconnected: (): void => {
        this.frameSession = 0;
        const tail = this.crashTail();
        this.pushFrameClosed(tail);
        if (this.observerSink !== null) {
          const message = tail.length > 0
            ? `Service extension disconnected: ${tail}`
            : 'Service extension disconnected';
          this.observerSink.error('DETACHED', message, null);
          this.observerSink = null;
        }
        this.updateBackground(false);
      },
    };
    this.bridge = new ExtensionBridge(context, PACKAGE_NAME, callbacks);
    this.notifications.setPermissionGrantedListener((): void => {
      this.requestTrafficRefresh();
    });
  }

  getUniqueClassName(): string {
    return 'FlClashServicePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const messenger = binding.getBinaryMessenger();
    this.channel = new MethodChannel(messenger, SERVICE_CHANNEL);
    this.channel.setMethodCallHandler(this);
    this.framesChannel = new MethodChannel(messenger, FRAMES_CHANNEL);
    this.framesChannel.setMethodCallHandler(new FramesHandler(this));
    this.observations = new EventChannel(messenger, OBSERVATION_CHANNEL);
    this.observations.setStreamHandler(new ObservationStreamHandler(this));
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.observations?.setStreamHandler(null);
    this.observations = undefined;
    this.framesChannel?.setMethodCallHandler(null);
    this.framesChannel = undefined;
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
    this.observerSink = null;
    if (this.bridge.hasConnection()) {
      this.bridge.command('frameClose').catch((): void => {});
    }
    this.notifications.setPermissionGrantedListener(null);
    this.bridge.shutdown();
    this.updateBackground(false);
  }

  shutdown(): void {
    this.pushFrameClosed();
    this.updateBackground(false);
    this.notifications.setPermissionGrantedListener(null);
    this.bridge.shutdown();
  }

  private requestTrafficRefresh(): void {
    if (!this.bridge.hasConnection()) {
      return;
    }
    this.bridge.command('refreshTrafficNotification').catch((error: Error): void => {
      logWarn(`refreshTrafficNotification failed: ${errorMessage(error)}`);
    });
  }

  private updateBackground(active: boolean): void {
    if (active === this.background) {
      return;
    }
    this.background = active;
    if (active) {
      this.notifications.ensureNotificationPermission();
    }
  }

  private handleObservation(snapshot: string): void {
    let seen = 0;
    try {
      const parsed = JSON.parse(snapshot) as Record<string, Object>;
      this.updateBackground(parsed['wanted'] === true);
      if (typeof parsed['seen'] === 'number') {
        seen = parsed['seen'] as number;
      }
    } catch (_error) {
    }
    const sink = this.observerSink;
    const id = this.observerId;
    if (sink === null || id === null) {
      return;
    }
    const payload = new Map<string, Object>();
    payload.set('listener', id);
    payload.set('seen', seen);
    payload.set('snapshot', snapshot);
    sink.success(payload);
  }

  attachObserver(id: number, sink: EventSink): void {
    this.observerId = id;
    this.observerSink = sink;
    this.bridge.command('refresh').catch((error: Error): void => {
      if (this.observerSink === sink) {
        sink.error('DETACHED', errorMessage(error), null);
        this.observerSink = null;
      }
    });
  }

  detachObserver(): void {
    this.observerId = null;
    this.observerSink = null;
  }

  pushFrame(bytes: Uint8Array): void {
    const channel = this.framesChannel;
    if (channel === undefined) {
      return;
    }
    channel.invokeMethod('frame', bytes);
  }

  private crashTail(): string {
    try {
      return this.crashSource?.recentCrashTail() ?? '';
    } catch (_error) {
      return '';
    }
  }

  private pushFrameClosed(tail: string = ''): void {
    const base = 'the core session ended';
    this.framesChannel?.invokeMethod(
      'disconnected',
      tail.length > 0 ? `${base}: ${tail}` : base,
    );
  }

  onFramesCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'open':
        this.bridge.command('frameOpen').then((value: Object | null): void => {
          this.frameSession = typeof value === 'number' ? value as number : 0;
          result.success(value);
        }).catch((error: Error): void => {
          result.error('FRAME_OPEN', errorMessage(error), null);
        });
        break;
      case 'send': {
        const record = recordOfArgs(call.args);
        const frame = record['frame'];
        if (!(frame instanceof Uint8Array)) {
          result.error('INVALID_ARGUMENT', 'The frame must be a byte array', null);
          return;
        }
        this.bridge.sendFrame(frame as Uint8Array).then((): void => {
          result.success(true);
        }).catch((error: Error): void => {
          result.error('FRAME_SEND', errorMessage(error), null);
        });
        break;
      }
      case 'close': {
        const requested = recordOfArgs(call.args)['session'];
        const session = typeof requested === 'number' ? requested as number : 0;
        if (session !== 0 && this.frameSession !== 0 && session !== this.frameSession) {
          result.success(null);
          return;
        }
        const args: Record<string, Object> | undefined = session !== 0 ? { 'session': session } : undefined;
        this.bridge.command('frameClose', args).then((): void => {
          if (session === 0 || this.frameSession === session) {
            this.frameSession = 0;
          }
          result.success(null);
        }).catch((error: Error): void => {
          result.error('FRAME_CLOSE', errorMessage(error), null);
        });
        break;
      }
      default:
        result.notImplemented();
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const method = call.method;
    if (method === 'init') {
      this.bridge.command('init').then((value: Object | null): void => {
        result.success(typeof value === 'string' ? value as string : '');
      }).catch((error: Error): void => {
        result.success(errorMessage(error));
      });
      return;
    }
    if (method === 'session') {
      result.success(null);
      return;
    }
    if (method === 'syncState') {
      const encoded = typeof call.args === 'string' ? call.args as string : '';
      this.bridge.command('syncState', encoded).then((value: Object | null): void => {
        result.success(typeof value === 'string' ? value as string : '');
      }).catch((error: Error): void => {
        result.success(errorMessage(error));
      });
      return;
    }
    if (method === 'setUsageRecording') {
      const params: Record<string, Object> = { 'on': call.args === true };
      this.bridge.command('setUsageRecording', params).then((): void => {
        result.success(null);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    if (method === 'collectUsage') {
      this.bridge.command('collectUsage').then((): void => {
        result.success(null);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    if (method === 'listUsage') {
      this.bridge.command('listUsage').then((value: Object | null): void => {
        result.success(value);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    if (method === 'readUsage') {
      this.bridge.command('readUsage', call.args).then((value: Object | null): void => {
        result.success(value);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    if (method === 'dropUsage') {
      this.bridge.command('dropUsage', call.args).then((): void => {
        result.success(null);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    if (method === 'clearUsage') {
      this.bridge.command('clearUsage').then((): void => {
        result.success(null);
      }).catch((error: Error): void => {
        result.error('USAGE_SPOOL', errorMessage(error), null);
      });
      return;
    }
    const record = recordOfArgs(call.args);
    const takes = method === 'take' || method === 'rollback' || method === 'pause' || method === 'resume' || method === 'restart' || method === 'stop';
    const claim = method === 'claim';
    if (!takes && !claim && method !== 'start' && method !== 'cancel' && method !== 'restore') {
      result.notImplemented();
      return;
    }
    this.bridge.command(method, record).then((value: Object | null): void => {
      if (method === 'restore' || takes || claim) {
        result.success(value);
      } else {
        result.success(null);
      }
    }).catch((error: Error): void => {
      if (takes) {
        result.success(null);
      } else {
        result.error('SERVICE', errorMessage(error), null);
      }
    });
  }
}
