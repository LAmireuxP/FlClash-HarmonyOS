import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'FlClash';

export function logInfo(message: string): void {
  hilog.info(DOMAIN, TAG, '%{public}s', message);
}

export function logWarn(message: string): void {
  hilog.warn(DOMAIN, TAG, '%{public}s', message);
}

export function logError(message: string, error: Object | null = null): void {
  const detail = error === null ? '' : `: ${error}`;
  hilog.error(DOMAIN, TAG, '%{public}s', `${message}${detail}`);
}

export function errorMessage(error: Object | null | undefined): string {
  if (error instanceof Error) {
    return error.message;
  }
  return `${error}`;
}
