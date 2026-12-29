import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { errorMessage, logWarn } from '../utils/Log';

let notificationPermissionRequested: boolean = false;

export default class NotificationManager {
  private context: common.UIAbilityContext;
  private permissionGrantedListener: (() => void) | null = null;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  setPermissionGrantedListener(listener: (() => void) | null): void {
    this.permissionGrantedListener = listener;
  }

  ensureNotificationPermission(): void {
    notificationManager.isNotificationEnabled().then((enabled: boolean): void => {
      if (enabled || notificationPermissionRequested) {
        return;
      }
      notificationPermissionRequested = true;
      notificationManager.requestEnableNotification(this.context).then((): void => {
        const listener = this.permissionGrantedListener;
        if (listener !== null) {
          listener();
        }
      }).catch((error: Error): void => {
        logWarn(`requestEnableNotification failed: ${errorMessage(error)}`);
      });
    }).catch((error: Error): void => {
      logWarn(`isNotificationEnabled failed: ${errorMessage(error)}`);
    });
  }
}
