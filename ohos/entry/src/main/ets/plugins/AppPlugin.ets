import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { Want, bundleManager } from '@kit.AbilityKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { promptAction } from '@kit.ArkUI';
import { certificateManager, certificateManagerDialog } from '@kit.DeviceCertificateKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { harmonyShare, systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { vibrator } from '@kit.SensorServiceKit';
import EntryAbility from '../entryability/EntryAbility';
import { SelectedPackage } from '../entryability/EntryAbility';
import { APP_CHANNEL, PACKAGE_NAME } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

class NetworkSnapshot {
  wifi: boolean = false;
  vpn: boolean = false;
}

const NETWORK_DEBOUNCE_MILLIS = 200;

export default class AppPlugin implements FlutterPlugin, MethodCallHandler {
  private ability: EntryAbility;
  private channel: MethodChannel | undefined = undefined;
  private netConnection: connection.NetConnection | undefined = undefined;
  private networks: Map<number, connection.NetBearType[]> = new Map<number, connection.NetBearType[]>();
  private lastReported: string = '';
  private lastWindowLayout: string = '';
  private publishTimer: number = -1;
  private pendingShortcut: string | null = null;
  private shortcutReady: boolean = false;
  private knockShareUrl: string = '';
  private knockShareTitle: string = '';
  private knockShareCallback: ((target: harmonyShare.SharableTarget) => void) | null = null;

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
    this.clearKnockShare();
    this.shortcutReady = false;
    this.lastWindowLayout = '';
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
  }

  private startNetworkWatch(): void {
    if (this.netConnection !== undefined) {
      return;
    }
    const netConnection = connection.createNetConnection();
    this.netConnection = netConnection;
    this.primeNetworks();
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
        this.schedulePublish();
      }
    });
    netConnection.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      const netId = info?.netHandle?.netId;
      const bearerTypes = info?.netCap?.bearerTypes;
      if (netId !== undefined && bearerTypes !== undefined) {
        this.networks.set(netId, bearerTypes);
        this.schedulePublish();
      }
    });
    netConnection.on('netLost', (handle: connection.NetHandle): void => {
      if (handle !== undefined && handle.netId !== undefined) {
        this.networks.delete(handle.netId);
        this.schedulePublish();
      }
    });
    netConnection.register((err: Error): void => {
      if (err !== undefined && err !== null) {
        logWarn(`network watch failed: ${errorMessage(err)}`);
        if (this.netConnection === netConnection) {
          this.netConnection = undefined;
          this.networks.clear();
        }
      }
    });
  }

  private primeNetworks(): void {
    try {
      const handles = connection.getAllNetsSync();
      for (let i = 0; i < handles.length; i++) {
        const handle = handles[i];
        if (handle.netId === undefined) {
          continue;
        }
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
      this.schedulePublish();
    } catch (error) {
      logWarn(`unable to enumerate networks: ${errorMessage(error as Error)}`);
    }
  }

  private schedulePublish(): void {
    if (this.publishTimer !== -1) {
      return;
    }
    this.publishTimer = setTimeout((): void => {
      this.publishTimer = -1;
      if (this.netConnection !== undefined) {
        this.publishNetwork();
      }
    }, NETWORK_DEBOUNCE_MILLIS);
  }

  private stopNetworkWatch(): void {
    const netConnection = this.netConnection;
    this.netConnection = undefined;
    this.networks.clear();
    this.lastReported = '';
    if (this.publishTimer !== -1) {
      clearTimeout(this.publishTimer);
      this.publishTimer = -1;
    }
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

  receiveShortcut(action: string): void {
    if (action.length === 0) {
      return;
    }
    if (this.shortcutReady && this.channel !== undefined) {
      this.channel.invokeMethod('shortcutAction', action);
      return;
    }
    this.pendingShortcut = action;
  }

  notifyWindowLayoutChanged(windowStatus: number, foldStatus: number): void {
    const key = `${windowStatus}:${foldStatus}`;
    if (key === this.lastWindowLayout) {
      return;
    }
    this.lastWindowLayout = key;
    const payload = new Map<string, Object>();
    payload.set('windowStatus', windowStatus);
    payload.set('foldStatus', foldStatus);
    this.channel?.invokeMethod('windowLayoutChanged', payload);
  }

  clearKnockShare(): void {
    const callback = this.knockShareCallback;
    this.knockShareCallback = null;
    this.knockShareUrl = '';
    this.knockShareTitle = '';
    if (callback !== null) {
      try {
        harmonyShare.off('knockShare', callback);
      } catch (_error) {
      }
    }
  }

  private argsOf(args: Object | null | undefined): Map<string, Object> {
    if (args instanceof Map) {
      return args as Map<string, Object>;
    }
    return new Map<string, Object>();
  }

  private async sha256Hex(der: Uint8Array): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    const input: cryptoFramework.DataBlob = { data: der };
    await md.update(input);
    const output = await md.digest();
    let hex = '';
    for (let i = 0; i < output.data.length; i++) {
      const byte = output.data[i].toString(16);
      hex += byte.length === 1 ? `0${byte}` : byte;
    }
    return hex.toUpperCase();
  }

  private async locateCaCertificate(args: Map<string, Object>): Promise<Map<string, Object>> {
    const found = new Map<string, Object>();
    found.set('user', false);
    found.set('system', false);
    found.set('root', false);
    const derValue = args.get('der');
    if (!(derValue instanceof Uint8Array) || (derValue as Uint8Array).length === 0) {
      return found;
    }
    const fingerprint = await this.sha256Hex(derValue as Uint8Array);
    const result = await certificateManager.getAllUserTrustedCertificates();
    const certList = result.certList;
    if (certList === undefined) {
      return found;
    }
    for (let i = 0; i < certList.length; i++) {
      try {
        const detail = await certificateManager.getUserTrustedCertificate(certList[i].uri);
        const certInfo = detail.certInfo;
        if (certInfo === undefined || certInfo.state !== true) {
          continue;
        }
        const candidate = certInfo.fingerprintSha256;
        if (typeof candidate !== 'string') {
          continue;
        }
        if ((candidate as string).replace(/:/g, '').toUpperCase() === fingerprint) {
          found.set('user', true);
          return found;
        }
      } catch (error) {
        logWarn(`unable to read trusted certificate: ${errorMessage(error as Error)}`);
      }
    }
    return found;
  }

  private async installCaCertificate(args: Map<string, Object>): Promise<string | null> {
    const derValue = args.get('der');
    if (!(derValue instanceof Uint8Array) || (derValue as Uint8Array).length === 0) {
      return null;
    }
    try {
      await certificateManagerDialog.openInstallCertificateDialog(
        this.ability.context,
        certificateManagerDialog.CertificateType.CA_CERT,
        certificateManagerDialog.CertificateScope.CURRENT_USER,
        derValue as Uint8Array,
      );
      return 'installed';
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === 29700002) {
        return 'prompted';
      }
      if (code === 29700004 || code === 29700005 || code === 801) {
        try {
          await certificateManagerDialog.openCertificateManagerDialog(
            this.ability.context,
            certificateManagerDialog.CertificateDialogPageType.PAGE_INSTALL_CERTIFICATE,
          );
          return 'prompted';
        } catch (fallbackError) {
          logWarn(`certificate manager fallback failed: ${errorMessage(fallbackError as Error)}`);
          return null;
        }
      }
      logWarn(`certificate install failed: ${errorMessage(error as Error)}`);
      return null;
    }
  }

  private async openCertificateSettings(args: Map<string, Object>): Promise<boolean> {
    const userCredentials = args.get('userCredentials') === true;
    try {
      await certificateManagerDialog.openCertificateManagerDialog(
        this.ability.context,
        userCredentials
          ? certificateManagerDialog.CertificateDialogPageType.PAGE_CA_CERTIFICATE
          : certificateManagerDialog.CertificateDialogPageType.PAGE_MAIN,
      );
      return true;
    } catch (error) {
      logWarn(`certificate settings failed: ${errorMessage(error as Error)}`);
      await this.openAppSettings();
      return false;
    }
  }

  private openAppSettings(): Promise<boolean> {
    const parameters: Record<string, Object> = {
      'pushParams': PACKAGE_NAME,
    };
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'application_info_entry',
      parameters: parameters,
    };
    return this.ability.context.startAbility(want).then((): boolean => true).catch((error: Error): boolean => {
      logWarn(`openAppSettings failed: ${errorMessage(error)}`);
      return false;
    });
  }

  private startSettings(uri: string): Promise<boolean> {
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
    };
    if (uri.length > 0) {
      want.uri = uri;
    }
    if (uri === 'application_info_entry') {
      want.parameters = { 'pushParams': PACKAGE_NAME };
    }
    return this.ability.context.startAbility(want).then((): boolean => true).catch((error: Error): boolean => {
      logWarn(`settings target ${uri} failed: ${errorMessage(error)}`);
      return false;
    });
  }

  private async openSystemSettings(args: Map<string, Object>): Promise<boolean> {
    const targetValue = args.get('target');
    const target = typeof targetValue === 'string' ? targetValue as string : 'app';
    let uris: string[];
    if (target === 'vpn') {
      uris = ['more_connections_settings', ''];
    } else if (target === 'battery') {
      uris = ['battery', 'application_info_entry', ''];
    } else {
      uris = ['application_info_entry', ''];
    }
    for (let i = 0; i < uris.length; i++) {
      if (await this.startSettings(uris[i])) {
        return true;
      }
    }
    return false;
  }

  private async scanQrCode(): Promise<string | null> {
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true,
      };
      const scanResult = await scanBarcode.startScanForResult(this.ability.context, options);
      return scanResult.originalValue;
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === scanCore.ScanErrorCode.SCAN_SERVICE_CANCELED) {
        return null;
      }
      logWarn(`scanQrCode failed: ${errorMessage(error as Error)}`);
      return null;
    }
  }

  private async shareText(args: Map<string, Object>): Promise<boolean> {
    const textValue = args.get('text');
    if (typeof textValue !== 'string' || (textValue as string).length === 0) {
      return false;
    }
    const titleValue = args.get('title');
    const descriptionValue = args.get('description');
    const record: systemShare.SharedRecord = {
      utd: args.get('isUrl') === true ? utd.UniformDataType.HYPERLINK : utd.UniformDataType.PLAIN_TEXT,
      content: textValue as string,
    };
    if (typeof titleValue === 'string' && (titleValue as string).length > 0) {
      record.title = titleValue as string;
    }
    if (typeof descriptionValue === 'string' && (descriptionValue as string).length > 0) {
      record.description = descriptionValue as string;
    }
    try {
      const controller = new systemShare.ShareController(new systemShare.SharedData(record));
      await controller.show(this.ability.context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT,
      });
      return true;
    } catch (error) {
      logWarn(`shareText failed: ${errorMessage(error as Error)}`);
      return false;
    }
  }

  private async shareFile(args: Map<string, Object>): Promise<boolean> {
    const pathValue = args.get('path');
    if (typeof pathValue !== 'string' || (pathValue as string).length === 0) {
      return false;
    }
    const path = pathValue as string;
    const titleValue = args.get('title');
    try {
      if (!fileIo.accessSync(path)) {
        return false;
      }
      const slash = path.lastIndexOf('/');
      const baseName = slash >= 0 ? path.substring(slash + 1) : path;
      let name = typeof titleValue === 'string' ? titleValue as string : '';
      if (name.length === 0) {
        name = baseName;
      }
      if (name.length === 0) {
        return false;
      }
      let dataType: string = utd.UniformDataType.FILE;
      const dot = baseName.lastIndexOf('.');
      if (dot > 0 && dot < baseName.length - 1) {
        try {
          const resolved = utd.getUniformDataTypeByFilenameExtension(baseName.substring(dot));
          if (resolved !== undefined && resolved.length > 0) {
            dataType = resolved;
          }
        } catch (_error) {
        }
      }
      const record: systemShare.SharedRecord = {
        utd: dataType,
        uri: fileUri.getUriFromPath(path),
        title: name,
      };
      const controller = new systemShare.ShareController(new systemShare.SharedData(record));
      await controller.show(this.ability.context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT,
      });
      return true;
    } catch (error) {
      logWarn(`shareFile failed: ${errorMessage(error as Error)}`);
      return false;
    }
  }

  private updateKnockShare(args: Object | undefined): boolean {
    this.clearKnockShare();
    if (args === undefined || args === null) {
      return true;
    }
    if (!(args instanceof Map)) {
      return false;
    }
    const map = args as Map<string, Object>;
    const urlValue = map.get('url');
    if (typeof urlValue !== 'string' || (urlValue as string).length === 0) {
      return false;
    }
    const titleValue = map.get('title');
    this.knockShareUrl = urlValue as string;
    this.knockShareTitle = typeof titleValue === 'string' ? titleValue as string : '';
    const callback: (target: harmonyShare.SharableTarget) => void =
      (target: harmonyShare.SharableTarget): void => {
        if (this.knockShareUrl.length === 0) {
          target.reject(harmonyShare.SharableErrorCode.NO_CONTENT_ERROR).catch((): void => {});
          return;
        }
        const record: systemShare.SharedRecord = {
          utd: utd.UniformDataType.HYPERLINK,
          content: this.knockShareUrl,
          title: this.knockShareTitle.length > 0 ? this.knockShareTitle : 'FlClash Subscription',
        };
        target.share(new systemShare.SharedData(record)).catch((): void => {});
      };
    try {
      harmonyShare.on('knockShare', callback);
      this.knockShareCallback = callback;
      return true;
    } catch (error) {
      logWarn(`knockShare registration failed: ${errorMessage(error as Error)}`);
      this.clearKnockShare();
      return false;
    }
  }

  private async haptic(args: Map<string, Object>): Promise<boolean> {
    const styleValue = args.get('style');
    const style = typeof styleValue === 'string' ? styleValue as string : 'soft';
    const effects = new Map<string, string>();
    effects.set('soft', vibrator.HapticFeedback.EFFECT_SOFT);
    effects.set('sharp', vibrator.HapticFeedback.EFFECT_SHARP);
    effects.set('hard', vibrator.HapticFeedback.EFFECT_HARD);
    effects.set('success', vibrator.HapticFeedback.EFFECT_NOTICE_SUCCESS);
    effects.set('warning', vibrator.HapticFeedback.EFFECT_NOTICE_WARNING);
    effects.set('fail', vibrator.HapticFeedback.EFFECT_NOTICE_FAILURE);
    let effectId = effects.get(style);
    if (effectId === undefined) {
      effectId = vibrator.HapticFeedback.EFFECT_SOFT;
    }
    try {
      await vibrator.startVibration(
        { type: 'preset', effectId: effectId, count: 1 },
        { id: 0, usage: 'touch' },
      );
      return true;
    } catch (error) {
      logWarn(`haptic failed: ${errorMessage(error as Error)}`);
      return false;
    }
  }

  private setSystemBarStyle(args: Map<string, Object>): Promise<boolean> {
    return this.ability.applySystemBarStyle(args.get('isDark') === true);
  }

  private ownIconBytes(): Uint8Array | undefined {
    try {
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      const bytes = this.ability.context.resourceManager.getMediaContentSync(bundleInfo.appInfo.iconId);
      if (bytes !== undefined && bytes.length > 0) {
        return bytes;
      }
    } catch (error) {
      logWarn(`unable to read own icon: ${errorMessage(error as Error)}`);
    }
    return undefined;
  }

  private ownPackageIcon(): string {
    try {
      const cacheDir = `${this.ability.context.cacheDir}/app_icons`;
      const path = `${cacheDir}/${PACKAGE_NAME}.png`;
      if (fileIo.accessSync(path) && fileIo.statSync(path).size > 0) {
        return path;
      }
      const bytes = this.ownIconBytes();
      if (bytes === undefined) {
        return '';
      }
      if (!fileIo.accessSync(cacheDir)) {
        fileIo.mkdirSync(cacheDir, true);
      }
      const temp = `${path}.tmp`;
      const file = fileIo.openSync(
        temp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC,
      );
      try {
        fileIo.writeSync(
          file.fd,
          bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer,
        );
      } finally {
        fileIo.closeSync(file);
      }
      fileIo.renameSync(temp, path);
      return path;
    } catch (error) {
      logWarn(`unable to write own icon: ${errorMessage(error as Error)}`);
      return '';
    }
  }

  private lastExitInfo(): Map<string, Object> | null {
    const crashLines = this.ability.readCrashDiagnostics(4);
    if (crashLines.length === 0) {
      return null;
    }
    const info = new Map<string, Object>();
    info.set('reason', 5);
    info.set('timestamp', this.ability.lastCrashTimestamp());
    info.set('description', crashLines.join(' | '));
    return info;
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
        result.success('[]');
        break;
      case 'selectPackages':
        this.ability.selectPackages().then((packages: SelectedPackage[]): void => {
          result.success(JSON.stringify(packages));
        }).catch((): void => {
          result.success('[]');
        });
        break;
      case 'getChinaPackageNames':
        result.success('[]');
        break;
      case 'getPackageIcon': {
        const value = this.argsOf(call.args).get('packageName');
        const packageName = typeof value === 'string' ? value as string : '';
        result.success(packageName === PACKAGE_NAME ? this.ownPackageIcon() : '');
        break;
      }
      case 'getPackageLabel': {
        const value = this.argsOf(call.args).get('packageName');
        const packageName = typeof value === 'string' ? value as string : '';
        result.success(packageName === PACKAGE_NAME ? 'FlClash' : '');
        break;
      }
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
        this.openAppSettings().then((opened: boolean): void => {
          result.success(opened);
        });
        break;
      case 'getLastExitInfo':
        result.success(this.lastExitInfo());
        break;
      case 'getCrashDiagnostics':
        result.success(this.ability.crashDiagnosticsText(8));
        break;
      case 'locateCaCertificate':
        this.locateCaCertificate(this.argsOf(call.args)).then((found: Map<string, Object>): void => {
          result.success(found);
        }).catch((error: Error): void => {
          logWarn(`locateCaCertificate failed: ${errorMessage(error)}`);
          result.error('CERT_QUERY_FAILED', errorMessage(error), null);
        });
        break;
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
        this.installCaCertificate(this.argsOf(call.args)).then((outcome: string | null): void => {
          result.success(outcome);
        }).catch((error: Error): void => {
          logWarn(`installCaCertificate failed: ${errorMessage(error)}`);
          result.success(null);
        });
        break;
      case 'openCertificateSettings':
        this.openCertificateSettings(this.argsOf(call.args)).then((opened: boolean): void => {
          result.success(opened);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'scanQrCode':
        this.scanQrCode().then((value: string | null): void => {
          result.success(value);
        }).catch((): void => {
          result.success(null);
        });
        break;
      case 'shareText':
        this.shareText(this.argsOf(call.args)).then((shared: boolean): void => {
          result.success(shared);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'shareFile':
        this.shareFile(this.argsOf(call.args)).then((shared: boolean): void => {
          result.success(shared);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'setKnockShare':
        result.success(this.updateKnockShare(call.args));
        break;
      case 'takePendingShortcut': {
        this.shortcutReady = true;
        const shortcut = this.pendingShortcut;
        this.pendingShortcut = null;
        result.success(shortcut);
        break;
      }
      case 'haptic':
        this.haptic(this.argsOf(call.args)).then((done: boolean): void => {
          result.success(done);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'setSystemBarStyle':
        this.setSystemBarStyle(this.argsOf(call.args)).then((applied: boolean): void => {
          result.success(applied);
        }).catch((): void => {
          result.success(false);
        });
        break;
      case 'openSystemSettings':
        this.openSystemSettings(this.argsOf(call.args)).then((opened: boolean): void => {
          result.success(opened);
        }).catch((): void => {
          result.success(false);
        });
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
