import { FlutterAbility, FlutterEngine, PlatformPlugin } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { ConfigurationConstant, Want } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { fileIo } from '@kit.CoreFileKit';
import { antifraudPicker } from '@kit.DeviceSecurityKit';
import { initDiagnostics } from 'core';
import AppPlugin from '../plugins/AppPlugin';
import LinkPlugin from '../plugins/LinkPlugin';
import PastePlugin from '../plugins/PastePlugin';
import ServicePlugin from '../plugins/ServicePlugin';
import WifiSsidPlugin from '../plugins/WifiSsidPlugin';
import NotificationManager from '../managers/NotificationManager';
import { errorMessage, logWarn } from '../utils/Log';
import { pasteCoordinator } from '../utils/PasteCoordinator';
import {
  CRASH_PREFIX,
  DIAG_LINE_MAX,
  FreshCrashTracker,
  latestCrashInfo,
  sanitizeDiagnosticLine,
} from '../utils/Diagnostics';

const DIAG_LOG_NAME = 'vpn_diag.log';
const DIAG_TAIL_MAX = 8;

export class SelectedPackage {
  packageName: string;
  label: string;
  system: boolean = false;
  internet: boolean = true;
  lastUpdateTime: number = 0;

  constructor(packageName: string, label: string) {
    this.packageName = packageName;
    this.label = label;
  }
}

export default class EntryAbility extends FlutterAbility {
  private readonly startedAtMs: number = Date.now();
  private readonly crashTracker: FreshCrashTracker = new FreshCrashTracker(
    this.startedAtMs,
  );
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
  private readonly keyboardHeightCallback: (height: number) => void = (height: number): void => {
    AppStorage.setOrCreate('keyboardHeight', height > 0 ? Math.trunc(height) : 0);
  };

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    this.servicePlugin = new ServicePlugin(this.context, this.notificationManager, this);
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

  providePlatformPlugin(flutterEngine: FlutterEngine): PlatformPlugin | undefined {
    return new PastePlugin(
      flutterEngine.getPlatformChannel()!,
      this.context,
      this,
      (): void => {
        this.syncKeyboardHeight();
      },
    );
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    if (this.notificationManager === undefined) {
      this.notificationManager = new NotificationManager(this.context);
    }
    AppStorage.setOrCreate('isDark', this.isDarkMode());
    AppStorage.setOrCreate('keyboardHeight', 0);
    this.prepareDiagnostics();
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
      this.entryWindow.on('keyboardHeightChange', this.keyboardHeightCallback);
      this.syncKeyboardHeight();
      this.applySystemBarStyle(this.isDarkMode());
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
      this.entryWindow?.off('keyboardHeightChange', this.keyboardHeightCallback);
    } catch (error) {
      logWarn(`window status unwatch failed: ${errorMessage(error as Error)}`);
    }
    this.entryWindow = null;
    AppStorage.setOrCreate('keyboardHeight', 0);
    if (this.foldListening) {
      this.foldListening = false;
      try {
        display.off('foldStatusChange', this.foldStatusCallback);
      } catch (error) {
        logWarn(`fold status unwatch failed: ${errorMessage(error as Error)}`);
      }
    }
  }

  onForeground(): void {
    super.onForeground();
    this.syncKeyboardHeight();
  }

  onBackground(): void {
    super.onBackground();
    pasteCoordinator.cancel();
    AppStorage.setOrCreate('keyboardHeight', 0);
    this.appPlugin?.clearKnockShare();
  }

  onDestroy(): void {
    pasteCoordinator.cancel();
    this.appPlugin?.clearKnockShare();
    super.onDestroy();
    this.servicePlugin?.shutdown();
    this.servicePlugin = undefined;
    this.appPlugin = undefined;
    this.notificationManager = undefined;
  }

  async applySystemBarStyle(isDark: boolean): Promise<boolean> {
    AppStorage.setOrCreate('isDark', isDark);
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

  private syncKeyboardHeight(): void {
    const mainWindow = this.entryWindow;
    if (mainWindow === null) {
      return;
    }
    try {
      const area = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
      const height = area.bottomRect.height;
      if (Number.isFinite(height) && height >= 0) {
        AppStorage.setOrCreate('keyboardHeight', Math.trunc(height));
      }
    } catch (_error) {
    }
  }

  private isDarkMode(): boolean {
    try {
      return this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (_error) {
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

  private prepareDiagnostics(): void {
    try {
      const answer = initDiagnostics(this.diagnosticsPath());
      if (answer !== 0) {
        logWarn(`diagnostics init failed: ${answer}`);
      }
    } catch (error) {
      logWarn(`diagnostics init failed: ${errorMessage(error as Error)}`);
    }
  }

  private diagnosticsPath(): string {
    return `${this.context.filesDir}/${DIAG_LOG_NAME}`;
  }

  private sanitizeDiagnostic(line: string): string {
    return sanitizeDiagnosticLine(line, DIAG_LINE_MAX);
  }

  private readDiagnosticLines(): string[] {
    try {
      const path = this.diagnosticsPath();
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const raw = fileIo.readTextSync(path).split('\n');
      const lines: string[] = [];
      for (let i = 0; i < raw.length; i++) {
        const line = this.sanitizeDiagnostic(raw[i]);
        if (line.length > 0) {
          lines.push(line);
        }
      }
      return lines;
    } catch (error) {
      logWarn(`unable to read diagnostics: ${errorMessage(error as Error)}`);
      return [];
    }
  }

  readCrashDiagnostics(maxLines: number = DIAG_TAIL_MAX): string[] {
    const lines = this.readDiagnosticLines();
    const crash: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].indexOf(CRASH_PREFIX) === 0) {
        crash.push(lines[i]);
      }
    }
    if (crash.length > maxLines) {
      return crash.slice(crash.length - maxLines);
    }
    return crash;
  }

  crashDiagnosticsText(maxLines: number = DIAG_TAIL_MAX): string {
    return this.readCrashDiagnostics(maxLines).join(' | ');
  }

  diagnosticsTail(maxLines: number = DIAG_TAIL_MAX): string[] {
    const lines = this.readDiagnosticLines();
    if (lines.length > maxLines) {
      return lines.slice(lines.length - maxLines);
    }
    return lines;
  }

  diagnosticTimestamp(): number {
    try {
      const path = this.diagnosticsPath();
      if (fileIo.accessSync(path)) {
        return Math.trunc(fileIo.statSync(path).mtime * 1000);
      }
    } catch (_error) {
    }
    return 0;
  }

  lastCrashTimestamp(): number {
    const summary = latestCrashInfo(this.readDiagnosticLines(), this.diagnosticTimestamp());
    if (summary.crashCount === 0) {
      return 0;
    }
    return summary.timestampMs;
  }

  recentCrashTail(): string {
    try {
      return this.crashTracker.report(
        this.readDiagnosticLines(),
        this.diagnosticTimestamp(),
      );
    } catch (_error) {
      return '';
    }
  }

  async selectPackages(): Promise<SelectedPackage[]> {
    const selected: SelectedPackage[] = [];
    try {
      const answer = await antifraudPicker.selectFraudApp(this.context);
      const appInfo = answer?.appInfo;
      if (appInfo === undefined || appInfo === null) {
        return selected;
      }
      const seen: string[] = [];
      for (let i = 0; i < appInfo.length; i++) {
        const info = appInfo[i];
        const packageName = info.bundleName;
        if (typeof packageName !== 'string' || packageName.length === 0 || seen.indexOf(packageName) !== -1) {
          continue;
        }
        seen.push(packageName);
        let label = packageName;
        if (typeof info.label === 'string' && info.label.length > 0) {
          label = info.label;
        } else if (typeof info.applicationName === 'string' && info.applicationName.length > 0) {
          label = info.applicationName;
        }
        selected.push(new SelectedPackage(packageName, label));
      }
    } catch (error) {
      logWarn(`fraud app picker failed: ${errorMessage(error as Error)}`);
    }
    return selected;
  }
}
