import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

export default class DynamicColorPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | undefined = undefined;

  getUniqueClassName(): string {
    return 'DynamicColorPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'io.material.plugins/dynamic_color');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'getCorePalette' || call.method === 'getAccentColor') {
      result.success(null);
    } else {
      result.notImplemented();
    }
  }
}
