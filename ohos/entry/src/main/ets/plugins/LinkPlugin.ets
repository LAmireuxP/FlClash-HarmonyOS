import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { Want } from '@kit.AbilityKit';
import { LINK_CHANNEL } from '../utils/Protocol';

export default class LinkPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | undefined = undefined;
  private pending: string[] = [];
  private taken: boolean = false;

  getUniqueClassName(): string {
    return 'FlClashLinkPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), LINK_CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
    this.taken = false;
  }

  receiveWant(want: Want): void {
    const uri = want.uri;
    if (typeof uri === 'string' && uri.length > 0) {
      this.deliver(uri);
    }
  }

  private deliver(link: string): void {
    if (!this.taken) {
      this.pending.push(link);
      return;
    }
    const channel = this.channel;
    if (channel === undefined) {
      this.pending.push(link);
      return;
    }
    channel.invokeMethod('link', link);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'takeLinks') {
      this.taken = true;
      const links = this.pending.slice();
      this.pending = [];
      result.success(links);
    } else {
      result.notImplemented();
    }
  }
}
