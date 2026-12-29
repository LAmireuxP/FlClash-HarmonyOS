import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { ConfigurationConstant, Want } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import AppPlugin from '../plugins/AppPlugin';
import LinkPlugin from '../plugins/LinkPlugin';
import ServicePlugin from '../plugins/ServicePlugin';
import WifiSsidPlugin from '../plugins/WifiSsidPlugin';
import NotificationManager from '../managers/NotificationManager';
import { errorMessage, logWarn } from '../utils/Log';

export default class EntryAbility extends FlutterAbility {
  private notificationManager: NotificationManager | undefined = undefined;
  private servicePlugin: ServicePlugin | undefined = undefined;
  private linkPlugin: LinkPlugin = new LinkPlugin();
  private appPlugin: AppPlugin | undefined = undefined;
  private pendingShortcut: string | null = null;
  private entryWindow: window.Window | null = null;
  private foldListening: boolean = false;
  private readonly windowStatusCallback: (status: window.WindowStatusType) => void = (): void => {
    this.notifyWindowLayout();
  };
  private readonly foldStatusCallback: (status: display.FoldStatus) => void = (): void => {
    this.notifyWindowLayout();
  };

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    this.servicePlugin = new ServicePlugin(this.context, this.notificationManager);
    const appPlugin = new AppPlugin(this);
    this.appPlugin = appPlugin;
    flutterEngine.getPlugins()?.add(appPlugin);
    flutterEngine.getPlugins()?.add(this.servicePlugin);
    flutterEngine.getPlugins()?.add(this.linkPlugin);
    flutterEngine.getPlugins()?.add(new WifiSsidPlugin());
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    if (this.pendingShortcut !== null) {
      const action = this.pendingShortcut;
      this.pendingShortcut = null;
      appPlugin.receiveShortcut(action);
    }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    this.linkPlugin.receiveWant(want);
    this.consumeShortcut(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    this.linkPlugin.receiveWant(want);
    this.consumeShortcut(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    super.onWindowStageCreate(windowStage);
    try {
      this.entryWindow = windowStage.getMainWindowSync();
      this.entryWindow.on('windowStatusChange', this.windowStatusCallback);
      let isDark = false;
      try {
        isDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      } catch (_error) {
      }
      this.applySystemBarStyle(isDark);
    } catch (error) {
      logWarn(`window stage setup failed: ${errorMessage(error as Error)}`);
    }
    try {
      if (display.isFoldable()) {
        display.on('foldStatusChange', this.foldStatusCallback);
        this.foldListening = true;
      }
    } catch (error) {
      logWarn(`fold status watch failed: ${errorMessage(error as Error)}`);
    }
  }

  onWindowStageDestroy(): void {
    super.onWindowStageDestroy();
    try {
      this.entryWindow?.off('windowStatusChange', this.windowStatusCallback);
    } catch (error) {
      logWarn(`window status unwatch failed: ${errorMessage(error as Error)}`);
    }
    this.entryWindow = null;
    if (this.foldListening) {
      this.foldListening = false;
      try {
        display.off('foldStatusChange', this.foldStatusCallback);
      } catch (error) {
        logWarn(`fold status unwatch failed: ${errorMessage(error as Error)}`);
      }
    }
  }

  onBackground(): void {
    super.onBackground();
    this.appPlugin?.clearKnockShare();
  }

  onDestroy(): void {
    this.appPlugin?.clearKnockShare();
    super.onDestroy();
    this.servicePlugin?.shutdown();
    this.servicePlugin = undefined;
    this.appPlugin = undefined;
    this.notificationManager = undefined;
  }

  async applySystemBarStyle(isDark: boolean): Promise<boolean> {
    const mainWindow = this.entryWindow;
    if (mainWindow === null) {
      return false;
    }
    try {
      await mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        isStatusBarLightIcon: isDark,
        statusBarContentColor: isDark ? '#FFFFFF' : '#000000',
        isNavigationBarLightIcon: isDark,
        navigationBarContentColor: isDark ? '#FFFFFF' : '#000000',
        enableStatusBarAnimation: true,
      });
      return true;
    } catch (error) {
      logWarn(`system bar style failed: ${errorMessage(error as Error)}`);
      return false;
    }
  }

  private consumeShortcut(want: Want): void {
    const parameters = want.parameters;
    if (parameters === undefined || parameters === null) {
      return;
    }
    const value = parameters['flclash_shortcut'];
    if (typeof value !== 'string' || (value as string).length === 0) {
      return;
    }
    const action = value as string;
    if (this.appPlugin === undefined) {
      this.pendingShortcut = action;
      return;
    }
    this.appPlugin.receiveShortcut(action);
  }

  private notifyWindowLayout(): void {
    let windowStatus = -1;
    let foldStatus = -1;
    try {
      if (this.entryWindow !== null) {
        windowStatus = this.entryWindow.getWindowStatus() as number;
      }
    } catch (_error) {
    }
    try {
      foldStatus = display.getFoldStatus() as number;
    } catch (_error) {
    }
    this.appPlugin?.notifyWindowLayoutChanged(windowStatus, foldStatus);
  }

  moveToBackground(): Promise<void> {
    return this.context.moveAbilityToBackground();
  }

  didCrashOnPreviousExecution(): boolean {
    return false;
  }
}
