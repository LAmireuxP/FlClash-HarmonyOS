import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { wifiManager } from '@kit.ConnectivityKit';
import { WIFI_SSID_CHANNEL } from '../utils/Protocol';

export default class WifiSsidPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | undefined = undefined;

  getUniqueClassName(): string {
    return 'FlClashWifiSsidPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), WIFI_SSID_CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'getSsid') {
      try {
        if (wifiManager.isConnected()) {
          const info = wifiManager.getLinkedInfoSync();
          const ssid = info.ssid;
          result.success(ssid.length > 0 ? ssid : null);
        } else {
          result.success(null);
        }
      } catch (_error) {
        result.success(null);
      }
    } else if (call.method === 'checkPermission') {
      result.success(0);
    } else if (call.method === 'requestPermission') {
      result.success(0);
    } else {
      result.notImplemented();
    }
  }
}
