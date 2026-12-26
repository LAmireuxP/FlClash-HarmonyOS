import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { PACKAGE_NAME } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

const MAX_RESTART_ATTEMPTS = 3;
const RESTART_DELAY_MS = 1000;

export default class NotificationManager {
  private context: common.UIAbilityContext;
  private active: boolean = false;
  private restarts: number = 0;
  private cancelListener: ((info: backgroundTaskManager.ContinuousTaskCancelInfo) => void) | null = null;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private wantAgentInfo(): wantAgent.WantAgentInfo {
    return {
      wants: [{
        bundleName: PACKAGE_NAME,
        abilityName: 'EntryAbility',
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
  }

  private clearCancelListener(): void {
    const listener = this.cancelListener;
    if (listener === null) {
      return;
    }
    this.cancelListener = null;
    try {
      backgroundTaskManager.off('continuousTaskCancel', listener);
    } catch (error) {
      logWarn(`continuousTaskCancel off failed: ${errorMessage(error as Error)}`);
    }
  }

  private handleCancel(info: backgroundTaskManager.ContinuousTaskCancelInfo): void {
    this.clearCancelListener();
    if (!this.active) {
      return;
    }
    const reason = info.reason;
    if (reason === backgroundTaskManager.ContinuousTaskCancelReason.USER_CANCEL) {
      this.active = false;
      logWarn('continuous task canceled by user; keep-alive stopped');
      return;
    }
    logWarn(`continuous task canceled (reason=${reason})`);
    if (this.restarts >= MAX_RESTART_ATTEMPTS) {
      this.active = false;
      logWarn(`continuous task restart limit reached (${MAX_RESTART_ATTEMPTS})`);
      return;
    }
    this.restarts = this.restarts + 1;
    const delay = RESTART_DELAY_MS * this.restarts;
    setTimeout((): void => {
      if (!this.active) {
        return;
      }
      this.active = false;
      this.startContinuousTask().catch((error: Error): void => {
        logWarn(`continuous task restart failed: ${errorMessage(error)}`);
      });
    }, delay);
  }

  async startContinuousTask(): Promise<void> {
    if (this.active) {
      return;
    }
    this.active = true;
    try {
      const agent = await wantAgent.getWantAgent(this.wantAgentInfo());
      this.clearCancelListener();
      const listener = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        this.handleCancel(info);
      };
      this.cancelListener = listener;
      backgroundTaskManager.on('continuousTaskCancel', listener);
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.TASK_KEEPING,
        agent,
      );
      this.restarts = 0;
    } catch (error) {
      this.active = false;
      this.clearCancelListener();
      logWarn(`startBackgroundRunning failed: ${errorMessage(error as Error)}`);
      throw error as Error;
    }
  }

  async stopContinuousTask(): Promise<void> {
    if (!this.active) {
      return;
    }
    this.active = false;
    this.restarts = 0;
    this.clearCancelListener();
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (error) {
      logWarn(`stopBackgroundRunning failed: ${errorMessage(error as Error)}`);
    }
  }
}
