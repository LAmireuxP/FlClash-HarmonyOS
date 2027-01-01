export type PastePromptListener = (visible: boolean) => void;

export const PASTE_PROMPT_TIMEOUT_MS = 60000;

export class PasteCoordinator {
  private resolve: ((text: string | null) => void) | null = null;
  private timer: number = -1;
  private listener: PastePromptListener | null = null;

  setPromptListener(listener: PastePromptListener | null): void {
    this.listener = listener;
    if (listener !== null && this.isPending()) {
      listener(true);
    }
  }

  hasListener(): boolean {
    return this.listener !== null;
  }

  isPending(): boolean {
    return this.resolve !== null;
  }

  request(timeoutMs: number = PASTE_PROMPT_TIMEOUT_MS): Promise<string | null> {
    this.settle(null);
    return new Promise<string | null>((resolve: (text: string | null) => void): void => {
      this.resolve = resolve;
      if (timeoutMs > 0) {
        this.timer = setTimeout((): void => {
          this.settle(null);
        }, timeoutMs);
      }
      this.notify(true);
    });
  }

  complete(text: string | null): void {
    this.settle(text);
  }

  cancel(): void {
    this.settle(null);
  }

  private settle(text: string | null): void {
    const resolve = this.resolve;
    if (resolve === null) {
      return;
    }
    this.resolve = null;
    this.disarm();
    this.notify(false);
    resolve(text);
  }

  private disarm(): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private notify(visible: boolean): void {
    const listener = this.listener;
    if (listener !== null) {
      listener(visible);
    }
  }
}

export const pasteCoordinator: PasteCoordinator = new PasteCoordinator();
