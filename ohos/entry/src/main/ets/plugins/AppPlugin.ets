import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { deviceInfo } from '@kit.BasicServicesKit';
import { antifraudPicker } from '@kit.DeviceSecurityKit';
import { connection } from '@kit.NetworkKit';
import { promptAction } from '@kit.ArkUI';
import EntryAbility from '../entryability/EntryAbility';
import { APP_CHANNEL } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

class NetworkSnapshot {
  wifi: boolean = false;
  vpn: boolean = false;
}

export default class AppPlugin implements FlutterPlugin, MethodCallHandler {
  private ability: EntryAbility;
  private channel: MethodChannel | undefined = undefined;
  private netConnection: connection.NetConnection | undefined = undefined;
  private networks: Map<number, connection.NetBearType[]> = new Map<number, connection.NetBearType[]>();
  private lastReported: string = '';

  constructor(ability: EntryAbility) {
    this.ability = ability;
  }

  getUniqueClassName(): string {
    return 'FlClashAppPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), APP_CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.stopNetworkWatch();
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
  }

  private startNetworkWatch(): void {
    if (this.netConnection !== undefined) {
      return;
    }
    const netConnection = connection.createNetConnection();
    this.netConnection = netConnection;
    netConnection.on('netAvailable', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        if (!this.networks.has(handle.netId)) {
          let bearerTypes: connection.NetBearType[] = [];
          try {
            const capabilities = connection.getNetCapabilitiesSync(handle);
            if (capabilities.bearerTypes !== undefined) {
              bearerTypes = capabilities.bearerTypes;
            }
          } catch (error) {
            logWarn(`unable to read network capabilities: ${errorMessage(error as Error)}`);
          }
          this.networks.set(handle.netId, bearerTypes);
        }
        this.publishNetwork();
      }
    });
    netConnection.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      const netId = info?.netHandle?.netId;
      const bearerTypes = info?.netCap?.bearerTypes;
      if (netId !== undefined && bearerTypes !== undefined) {
        this.networks.set(netId, bearerTypes);
        this.publishNetwork();
      }
    });
    netConnection.on('netLost', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.networks.delete(handle.netId);
        this.publishNetwork();
      }
    });
    netConnection.register((err: Error): void => {
      if (err !== undefined && err !== null) {
        logWarn(`network watch failed: ${errorMessage(err)}`);
      }
    });
  }

  private stopNetworkWatch(): void {
    const netConnection = this.netConnection;
    this.netConnection = undefined;
    this.networks.clear();
    this.lastReported = '';
    if (netConnection !== undefined) {
      netConnection.unregister((_err: Error): void => {});
    }
  }

  private publishNetwork(): void {
    const state = new NetworkSnapshot();
    this.networks.forEach((types: connection.NetBearType[]): void => {
      for (let i = 0; i < types.length; i++) {
        if (types[i] === connection.NetBearType.BEARER_WIFI) {
          state.wifi = true;
        }
        if (types[i] === connection.NetBearType.BEARER_VPN) {
          state.vpn = true;
        }
      }
    });
    const key = `${state.wifi}:${state.vpn}`;
    if (key === this.lastReported) {
      return;
    }
    this.lastReported = key;
    const payload = new Map<string, Object>();
    payload.set('wifi', state.wifi);
    payload.set('vpn', state.vpn);
    this.channel?.invokeMethod('networkChanged', payload);
  }

  private toast(message: string): void {
    try {
      promptAction.showToast({ message: message, duration: 2000 });
    } catch (_error) {
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'watchNetwork':
        if (call.args === true) {
          this.startNetworkWatch();
        } else {
          this.stopNetworkWatch();
        }
        result.success(true);
        break;
      case 'getDeviceInfo': {
        const info = new Map<string, Object>();
        info.set('sdkInt', deviceInfo.sdkApiVersion);
        info.set('isTelevision', false);
        result.success(info);
        break;
      }
      case 'getDeviceNames': {
        const names: string[] = [];
        if (deviceInfo.marketName !== undefined && deviceInfo.marketName.length > 0) {
          names.push(deviceInfo.marketName);
        } else if (deviceInfo.productModel !== undefined && deviceInfo.productModel.length > 0) {
          names.push(deviceInfo.productModel);
        }
        result.success(names);
        break;
      }
      case 'moveTaskToBack':
        this.ability.moveToBackground().then((): void => {
          result.success(true);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'updateExcludeFromRecents':
        result.success(true);
        break;
      case 'initShortcuts':
        result.success(true);
        break;
      case 'getPackages':
        antifraudPicker.selectFraudApp(this.ability.context).then((pickerResult: antifraudPicker.AntifraudAppResult): void => {
          const list: Record<string, Object>[] = [];
          for (let i = 0; i < pickerResult.appInfo.length; i++) {
            const info = pickerResult.appInfo[i];
            const item: Record<string, Object> = {
              'packageName': info.bundleName,
              'label': info.label,
              'system': false,
              'internet': true,
              'lastUpdateTime': 0,
            };
            list.push(item);
          }
          result.success(JSON.stringify(list));
        }).catch((error: Error): void => {
          logWarn(`getPackages failed: ${errorMessage(error)}`);
          result.success('[]');
        });
        break;
      case 'getChinaPackageNames':
        result.success('[]');
        break;
      case 'getPackageIcon':
        result.success('');
        break;
      case 'getPackageLabel':
        result.success('');
        break;
      case 'isInstalledAppsPermissionGranted':
        result.success(true);
        break;
      case 'requestInstalledAppsPermission':
        result.success(true);
        break;
      case 'requestLocalNetworkPermission':
        result.success(true);
        break;
      case 'tip': {
        const args = call.args instanceof Map ? call.args as Map<string, Object> : new Map<string, Object>();
        const message = args.get('message');
        if (typeof message === 'string') {
          this.toast(message as string);
        }
        result.success(true);
        break;
      }
      case 'extractAsset':
        result.success(true);
        break;
      case 'isBootRestoreEnabled':
        result.success(false);
        break;
      case 'setBootRestore':
        result.success(false);
        break;
      case 'openAppSettings':
        result.success(false);
        break;
      case 'getLastExitInfo':
        result.success(null);
        break;
      case 'locateCaCertificate': {
        const found = new Map<string, Object>();
        found.set('user', false);
        found.set('system', false);
        found.set('root', false);
        result.success(found);
        break;
      }
      case 'hasRootAccess':
        result.success(false);
        break;
      case 'installCaCertificateWithRoot':
        result.success(null);
        break;
      case 'removeCaCertificateWithRoot':
        result.success(false);
        break;
      case 'installCaCertificate':
        result.success(null);
        break;
      case 'openCertificateSettings':
        result.success(false);
        break;
      case 'canRequestPackageInstalls':
        result.success(false);
        break;
      case 'openInstallPermissionSettings':
        result.success(false);
        break;
      case 'clearDownloads':
        result.success(true);
        break;
      case 'queryDownload':
        result.success(null);
        break;
      case 'enqueueDownload':
        result.error('UNSUPPORTED', 'system downloads are unavailable', null);
        break;
      case 'installPackage':
        result.success(null);
        break;
      default:
        result.notImplemented();
    }
  }
}
