import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { WatchHandle } from '../core/CoreClient';
import { CoreOperations } from '../core/CoreOperations';
import {
  TRAFFIC_NOTIFICATION_ID,
  TRAFFIC_NOTIFICATION_TITLE,
  trafficNotificationText,
} from '../managers/TrafficNotification';
import { PACKAGE_NAME } from '../utils/Protocol';
import { errorMessage, logWarn } from '../utils/Log';

const RECONNECT_DELAY_MILLIS = 1000;
const ERROR_LOG_INTERVAL_MILLIS = 60_000;
const WANT_AGENT_REQUEST_CODE = 1;
const TRAFFIC_SAMPLE_INTERVAL_MILLIS = 3000;
const INITIAL_PUBLISH_FALLBACK_MILLIS = 350;
const MIN_PUBLISH_INTERVAL_MILLIS = 2500;

export class TrafficNotifier {
  private core: CoreOperations;
  private active: boolean = false;
  private onlyProxy: boolean = false;
  private up: number = 0;
  private down: number = 0;
  private lastTitle: string = '';
  private lastText: string = '';
  private lastPublishAt: number = 0;
  private hasPublished: boolean = false;
  private publishSeq: number = 0;
  private slotReady: boolean = false;
  private agent: WantAgent | null = null;
  private watch: WatchHandle | null = null;
  private watchGeneration: number = 0;
  private fallbackTimer: number = -1;
  private throttleTimer: number = -1;
  private retryTimer: number = -1;
  private screenSubscriber: commonEventManager.CommonEventSubscriber | null = null;
  private screenGeneration: number = 0;
  private screenOff: boolean = false;
  private generation: number = 0;
  private tail: Promise<void> = Promise.resolve();
  private lastError: string = '';
  private lastErrorAt: number = 0;

  constructor(core: CoreOperations) {
    this.core = core;
  }

  start(onlyProxy: boolean): void {
    if (this.active) {
      this.update(onlyProxy);
      return;
    }
    this.active = true;
    this.generation++;
    this.onlyProxy = onlyProxy;
    this.up = 0;
    this.down = 0;
    this.screenOff = false;
    this.lastTitle = '';
    this.lastText = '';
    this.lastPublishAt = 0;
    this.hasPublished = false;
    this.startWatch();
    this.fallbackTimer = setTimeout((): void => {
      this.fallbackTimer = -1;
      if (this.active && !this.hasPublished) {
        this.publishNow(TRAFFIC_NOTIFICATION_TITLE, trafficNotificationText(this.up, this.down));
      }
    }, INITIAL_PUBLISH_FALLBACK_MILLIS);
    this.subscribeScreen();
  }

  update(onlyProxy: boolean): void {
    if (!this.active) {
      return;
    }
    if (onlyProxy === this.onlyProxy) {
      return;
    }
    this.onlyProxy = onlyProxy;
    if (!this.screenOff) {
      this.stopWatch();
      this.startWatch();
    }
  }

  republish(): void {
    if (!this.active) {
      return;
    }
    this.clearFallback();
    this.clearThrottle();
    this.lastTitle = '';
    this.lastText = '';
    this.publishNow(TRAFFIC_NOTIFICATION_TITLE, trafficNotificationText(this.up, this.down));
  }

  stop(): Promise<void> {
    this.active = false;
    this.generation++;
    this.publishSeq++;
    this.clearFallback();
    this.clearThrottle();
    this.stopWatch();
    this.clearReconnect();
    this.unsubscribeScreen();
    this.screenOff = false;
    this.lastTitle = '';
    this.lastText = '';
    this.lastPublishAt = 0;
    this.hasPublished = false;
    this.up = 0;
    this.down = 0;
    this.tail = this.tail.then((): Promise<void> => this.cancelNotification()).catch((): void => {});
    return this.tail;
  }

  private publishCurrent(): void {
    if (!this.active) {
      return;
    }
    const text = trafficNotificationText(this.up, this.down);
    if (text === this.lastText) {
      return;
    }
    const now = Date.now();
    if ((!this.hasPublished && this.lastPublishAt === 0) ||
      now - this.lastPublishAt >= MIN_PUBLISH_INTERVAL_MILLIS) {
      this.publishNow(TRAFFIC_NOTIFICATION_TITLE, text);
      return;
    }
    if (this.throttleTimer !== -1) {
      return;
    }
    const delay = MIN_PUBLISH_INTERVAL_MILLIS - (now - this.lastPublishAt);
    this.throttleTimer = setTimeout((): void => {
      this.throttleTimer = -1;
      if (!this.active) {
        return;
      }
      const latest = trafficNotificationText(this.up, this.down);
      if (latest === this.lastText) {
        return;
      }
      this.publishNow(TRAFFIC_NOTIFICATION_TITLE, latest);
    }, delay);
  }

  private publishNow(title: string, text: string): void {
    this.lastPublishAt = Date.now();
    const lifecycle = this.generation;
    const seq = ++this.publishSeq;
    this.tail = this.tail.then((): Promise<void> => {
      if (!this.active || this.generation !== lifecycle || seq !== this.publishSeq) {
        return Promise.resolve();
      }
      if (title === this.lastTitle && text === this.lastText) {
        return Promise.resolve();
      }
      return this.publishNotification(title, text, lifecycle);
    }).catch((): void => {});
  }

  private async publishNotification(title: string, text: string, lifecycle: number): Promise<void> {
    try {
      await this.ensureSlot();
      const agent = await this.resolveWantAgent();
      if (agent === null || !this.active) {
        return;
      }
      const normal: notificationManager.NotificationBasicContent = {
        title: title,
        text: text,
      };
      const content: notificationManager.NotificationContent = {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: normal,
      };
      const request: notificationManager.NotificationRequest = {
        id: TRAFFIC_NOTIFICATION_ID,
        notificationSlotType: notificationManager.SlotType.CONTENT_INFORMATION,
        isAlertOnce: true,
        tapDismissed: false,
        wantAgent: agent,
        content: content,
      };
      await notificationManager.publish(request);
      if (this.active && this.generation === lifecycle) {
        this.hasPublished = true;
        this.lastTitle = title;
        this.lastText = text;
      }
      this.lastError = '';
    } catch (error) {
      this.reportPublishFailure(errorMessage(error as Error));
    }
  }

  private async ensureSlot(): Promise<void> {
    if (this.slotReady) {
      return;
    }
    this.slotReady = true;
    try {
      await notificationManager.addSlot(notificationManager.SlotType.CONTENT_INFORMATION);
    } catch (_error) {
    }
  }

  private async cancelNotification(): Promise<void> {
    try {
      await notificationManager.cancel(TRAFFIC_NOTIFICATION_ID);
    } catch (_error) {
    }
  }

  private async resolveWantAgent(): Promise<WantAgent | null> {
    if (this.agent !== null) {
      return this.agent;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: PACKAGE_NAME,
          abilityName: 'EntryAbility',
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: WANT_AGENT_REQUEST_CODE,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent = await wantAgent.getWantAgent(info);
      this.agent = agent;
      return agent;
    } catch (error) {
      this.reportPublishFailure(`wantAgent failed: ${errorMessage(error as Error)}`);
      return null;
    }
  }

  private reportPublishFailure(message: string): void {
    const now = Date.now();
    if (message === this.lastError && now - this.lastErrorAt < ERROR_LOG_INTERVAL_MILLIS) {
      return;
    }
    this.lastError = message;
    this.lastErrorAt = now;
    logWarn(`traffic notification: ${message}`);
  }

  private startWatch(): void {
    if (!this.active || this.screenOff || this.watch !== null) {
      return;
    }
    const generation = ++this.watchGeneration;
    let lost = false;
    const handle = this.core.watchTraffic(this.onlyProxy, (): void => {
      if (generation !== this.watchGeneration) {
        return;
      }
      lost = true;
      this.watch = null;
      this.scheduleReconnect();
    }, (up: number, down: number): void => {
      if (generation !== this.watchGeneration) {
        return;
      }
      this.clearFallback();
      this.up = up;
      this.down = down;
      this.publishCurrent();
    }, TRAFFIC_SAMPLE_INTERVAL_MILLIS);
    if (!lost && generation === this.watchGeneration) {
      this.watch = handle;
    } else if (!lost) {
      handle.close();
    }
  }

  private stopWatch(): void {
    this.watchGeneration++;
    this.clearReconnect();
    const handle = this.watch;
    this.watch = null;
    if (handle !== null) {
      handle.close();
    }
  }

  private clearFallback(): void {
    if (this.fallbackTimer !== -1) {
      clearTimeout(this.fallbackTimer);
      this.fallbackTimer = -1;
    }
  }

  private clearThrottle(): void {
    if (this.throttleTimer !== -1) {
      clearTimeout(this.throttleTimer);
      this.throttleTimer = -1;
    }
  }

  private clearReconnect(): void {
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }

  private scheduleReconnect(): void {
    if (!this.active || this.screenOff || this.retryTimer !== -1) {
      return;
    }
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      if (this.active && !this.screenOff) {
        this.startWatch();
      }
    }, RECONNECT_DELAY_MILLIS);
  }

  private subscribeScreen(): void {
    if (this.screenSubscriber !== null) {
      return;
    }
    const generation = ++this.screenGeneration;
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [
        commonEventManager.Support.COMMON_EVENT_SCREEN_OFF,
        commonEventManager.Support.COMMON_EVENT_SCREEN_ON,
        commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED,
      ],
    };
    commonEventManager.createSubscriber(info).then((subscriber: commonEventManager.CommonEventSubscriber): void => {
      if (!this.active || generation !== this.screenGeneration) {
        return;
      }
      try {
        commonEventManager.subscribe(subscriber, (error: BusinessError, data: commonEventManager.CommonEventData): void => {
          if (error !== undefined && error !== null) {
            return;
          }
          if (data !== undefined && data !== null) {
            this.handleScreenEvent(data.event);
          }
        });
        this.screenSubscriber = subscriber;
      } catch (error) {
        this.reportScreenFailure(`subscribe failed: ${errorMessage(error as Error)}`);
      }
    }).catch((error: Error): void => {
      this.reportScreenFailure(`createSubscriber failed: ${errorMessage(error)}`);
    });
  }

  private unsubscribeScreen(): void {
    this.screenGeneration++;
    const subscriber = this.screenSubscriber;
    this.screenSubscriber = null;
    if (subscriber !== null) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (error) {
        logWarn(`screen event unsubscribe failed: ${errorMessage(error as Error)}`);
      }
    }
  }

  private reportScreenFailure(message: string): void {
    logWarn(`screen events: ${message}`);
    this.screenOff = false;
  }

  private handleScreenEvent(event: string): void {
    if (!this.active) {
      return;
    }
    if (event === commonEventManager.Support.COMMON_EVENT_SCREEN_OFF) {
      if (!this.screenOff) {
        this.screenOff = true;
        this.clearFallback();
        this.clearThrottle();
        this.stopWatch();
      }
      return;
    }
    if (
      event === commonEventManager.Support.COMMON_EVENT_SCREEN_ON ||
      event === commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED
    ) {
      if (!this.screenOff && this.watch !== null) {
        return;
      }
      this.screenOff = false;
      this.startWatch();
    }
  }
}
