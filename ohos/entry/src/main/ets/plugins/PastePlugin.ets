import { PlatformChannel, MethodResult, Any } from '@ohos/flutter_ohos';
import PlatformPlugin, {
  PlatformPluginCallback,
  PlatformPluginDelegate,
} from '@ohos/flutter_ohos/src/main/ets/plugin/PlatformPlugin';
import common from '@ohos.app.ability.common';
import { BusinessError } from '@kit.BasicServicesKit';
import { errorMessage, logWarn } from '../utils/Log';
import { pasteCoordinator } from '../utils/PasteCoordinator';
import { hasClipboardData, readClipboardText } from '../utils/PasteText';

class PasteAwareCallback extends PlatformPluginCallback {
  beforePrompt: (() => void) | null = null;

  getClipboardData(result: MethodResult): void {
    if (!hasClipboardData()) {
      result.success(null);
      return;
    }
    readClipboardText().then((text: string): void => {
      if (text.length === 0) {
        result.success(null);
        return;
      }
      PasteAwareCallback.reply(result, text);
    }).catch((error: BusinessError): void => {
      logWarn(`clipboard read failed: ${errorMessage(error)}`);
      this.askForPasteButton(result);
    });
  }

  private askForPasteButton(result: MethodResult): void {
    if (!pasteCoordinator.hasListener()) {
      result.success(null);
      return;
    }
    const beforePrompt = this.beforePrompt;
    if (beforePrompt !== null) {
      beforePrompt();
    }
    pasteCoordinator.request().then((text: string | null): void => {
      if (text === null || text.length === 0) {
        result.success(null);
        return;
      }
      PasteAwareCallback.reply(result, text);
    });
  }

  private static reply(result: MethodResult, text: string): void {
    const response: Any = new Map().set('text', text);
    result.success(response);
  }
}

export default class PastePlugin extends PlatformPlugin {
  constructor(
    platformChannel: PlatformChannel,
    context: common.Context,
    delegate: PlatformPluginDelegate,
    beforePrompt?: () => void,
  ) {
    super(platformChannel, context, delegate);
    const callback = new PasteAwareCallback();
    callback.beforePrompt = beforePrompt ?? null;
    callback.platform = this;
    callback.platformChannel = platformChannel;
    callback.context = context;
    callback.applicationContext = context.getApplicationContext();
    callback.platformPluginDelegate = delegate;
    this.callback = callback;
    platformChannel.setPlatformMessageHandler(callback);
  }
}
