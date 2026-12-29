import { notificationManager } from '@kit.NotificationKit';

export const TRAFFIC_NOTIFICATION_ID: number = 0x464c4c01;
export const TRAFFIC_NOTIFICATION_TITLE: string = 'FlClash';

const BYTE_UNITS: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];

export function formatTrafficBytes(bytes: number): string {
  const safe = bytes > 0 ? bytes : 0;
  let value = safe;
  let unit = 0;
  while (value >= 1024 && unit < BYTE_UNITS.length - 1) {
    value = value / 1024;
    unit++;
  }
  if (unit === 0) {
    return `${Math.trunc(value)}${BYTE_UNITS[unit]}`;
  }
  return `${value.toFixed(1)}${BYTE_UNITS[unit]}`;
}

export function trafficNotificationText(up: number, down: number): string {
  return `${formatTrafficBytes(up)}/s↑  ${formatTrafficBytes(down)}/s↓`;
}

export function cancelTrafficNotification(): void {
  notificationManager.cancel(TRAFFIC_NOTIFICATION_ID).catch((): void => {});
}
