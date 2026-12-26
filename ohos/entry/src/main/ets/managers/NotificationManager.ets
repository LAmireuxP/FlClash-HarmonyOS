import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { PACKAGE_NAME } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

export default class NotificationManager {
  private context: common.UIAbilityContext;
  private active: boolean = false;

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
    try {
      backgroundTaskManager.off('continuousTaskCancel');
    } catch (_error) {
    }
  }

  async startContinuousTask(): Promise<void> {
    if (this.active) {
      return;
    }
    this.active = true;
    try {
      const agent = await wantAgent.getWantAgent(this.wantAgentInfo());
      this.clearCancelListener();
      backgroundTaskManager.on('continuousTaskCancel', (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        if (!this.active) {
          return;
        }
        setTimeout((): void => {
          if (this.active) {
            this.active = false;
            this.startContinuousTask().catch((error: Error): void => {
              logWarn(`continuous task restart failed: ${errorMessage(error)}`);
            });
          }
        }, 1000);
      });
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.TASK_KEEPING,
        agent,
      );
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
    this.clearCancelListener();
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (error) {
      logWarn(`stopBackgroundRunning failed: ${errorMessage(error as Error)}`);
    }
  }
}
