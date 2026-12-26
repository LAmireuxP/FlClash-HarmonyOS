import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { Want } from '@kit.AbilityKit';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import AppPlugin from '../plugins/AppPlugin';
import LinkPlugin from '../plugins/LinkPlugin';
import ServicePlugin from '../plugins/ServicePlugin';
import WifiSsidPlugin from '../plugins/WifiSsidPlugin';
import NotificationManager from '../managers/NotificationManager';

export default class EntryAbility extends FlutterAbility {
  private notificationManager: NotificationManager | undefined = undefined;
  private servicePlugin: ServicePlugin | undefined = undefined;
  private linkPlugin: LinkPlugin = new LinkPlugin();

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    this.servicePlugin = new ServicePlugin(this.context, this.notificationManager);
    flutterEngine.getPlugins()?.add(new AppPlugin(this));
    flutterEngine.getPlugins()?.add(this.servicePlugin);
    flutterEngine.getPlugins()?.add(this.linkPlugin);
    flutterEngine.getPlugins()?.add(new WifiSsidPlugin());
    GeneratedPluginRegistrant.registerWith(flutterEngine);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    this.linkPlugin.receiveWant(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    this.linkPlugin.receiveWant(want);
  }

  onDestroy(): void {
    super.onDestroy();
    this.servicePlugin?.shutdown();
    this.servicePlugin = undefined;
    this.notificationManager?.stopContinuousTask().catch((): void => {});
    this.notificationManager = undefined;
  }

  moveToBackground(): Promise<void> {
    return this.context.moveAbilityToBackground();
  }

  didCrashOnPreviousExecution(): boolean {
    return false;
  }
}
