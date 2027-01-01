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

interface ErrorLike {
  code?: number;
  message?: string;
}

export function errorMessage(error: Object | null | undefined): string {
  if (error instanceof Error) {
    return error.message;
  }
  if (error !== null && error !== undefined) {
    const like = error as ErrorLike;
    const code = like.code;
    const message = like.message;
    if (typeof code === 'number') {
      if (typeof message === 'string' && message.length > 0) {
        return `code=${code} ${message}`;
      }
      return `code=${code}`;
    }
    if (typeof message === 'string' && message.length > 0) {
      return message;
    }
  }
  return `${error}`;
}
