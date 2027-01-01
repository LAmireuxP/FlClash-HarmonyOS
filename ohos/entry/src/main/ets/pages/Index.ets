
import common from '@ohos.app.ability.common'
import { FlutterPage } from '@ohos/flutter_ohos'
import { BusinessError } from '@kit.BasicServicesKit'
import { pasteCoordinator } from '../utils/PasteCoordinator'
import { readClipboardTextSyncStart } from '../utils/PasteText'
import { errorMessage, logWarn } from '../utils/Log'

let storage = LocalStorage.getShared()
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS'
const MASK_DARK = '#66000000'
const MASK_LIGHT = '#33000000'
const CARD_DARK = '#2C2C2E'
const CARD_LIGHT = '#FFFFFF'
const TEXT_DARK = '#FFFFFF'
const TEXT_LIGHT = '#000000'
const TEXT_DARK_SECONDARY = '#B0B0B8'
const TEXT_LIGHT_SECONDARY = '#6B6B70'
const CANCEL_DARK = '#3A3A3C'
const CANCEL_LIGHT = '#E9E9EB'

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext
  @LocalStorageLink('viewId') viewId: string = ''
  @StorageLink('isDark') isDark: boolean = false
  @StorageLink('keyboardHeight') keyboardHeight: number = 0
  @State pastePromptVisible: boolean = false

  aboutToAppear(): void {
    pasteCoordinator.setPromptListener((visible: boolean): void => {
      this.pastePromptVisible = visible
    })
  }

  aboutToDisappear(): void {
    pasteCoordinator.setPromptListener(null)
    pasteCoordinator.cancel()
  }

  private completePaste(): void {
    let text: Promise<string>
    try {
      text = readClipboardTextSyncStart()
    } catch (error) {
      logWarn(`clipboard read after paste grant failed: ${errorMessage(error)}`)
      pasteCoordinator.cancel()
      return
    }
    text.then((value: string): void => {
      pasteCoordinator.complete(value)
    }).catch((error: BusinessError): void => {
      logWarn(`clipboard extract after paste grant failed: ${errorMessage(error)}`)
      pasteCoordinator.cancel()
    })
  }

  private overlayBottomPadding(): number {
    return this.keyboardHeight > 0 ? this.keyboardInsetVp() + 12 : 24
  }

  private keyboardInsetVp(): number {
    try {
      const inset = this.getUIContext().px2vp(this.keyboardHeight)
      return inset > 0 ? inset : 0
    } catch (_error) {
      return 0
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        FlutterPage({ viewId: this.viewId })
      }
      .width('100%')
      .height('100%')

      if (this.pastePromptVisible) {
        Column() {
          Column() {
            Text($r('app.string.paste_prompt_title'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.isDark ? TEXT_DARK : TEXT_LIGHT)
            Text($r('app.string.paste_prompt_message'))
              .fontSize(14)
              .lineHeight(20)
              .fontColor(this.isDark ? TEXT_DARK_SECONDARY : TEXT_LIGHT_SECONDARY)
              .margin({ top: 8 })
            Row({ space: 8 }) {
              Button($r('app.string.paste_prompt_cancel'), { type: ButtonType.Capsule })
                .layoutWeight(1)
                .constraintSize({ minHeight: 40 })
                .fontSize(15)
                .fontColor(this.isDark ? TEXT_DARK : TEXT_LIGHT)
                .backgroundColor(this.isDark ? CANCEL_DARK : CANCEL_LIGHT)
                .onClick((): void => {
                  pasteCoordinator.cancel()
                })
              PasteButton({
                icon: PasteIconStyle.LINES,
                text: PasteDescription.PASTE,
                buttonType: ButtonType.Capsule,
              })
                .constraintSize({ minWidth: 120, minHeight: 40 })
                .fontSize(15)
                .iconSize(16)
                .padding({ left: 20, right: 20, top: 10, bottom: 10 })
                .onClick((event: ClickEvent, result: PasteButtonOnClickResult, error?: BusinessError<void>): void => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.completePaste()
                    return
                  }
                  const code = error === undefined ? -1 : error.code
                  const detail = error === undefined ? 'no error detail' : error.message
                  logWarn(`paste button authorization failed: code=${code} message=${detail}`)
                  pasteCoordinator.cancel()
                })
            }
            .width('100%')
            .margin({ top: 20 })
          }
          .width('100%')
          .constraintSize({ maxWidth: 360 })
          .padding(20)
          .borderRadius(24)
          .backgroundColor(this.isDark ? CARD_DARK : CARD_LIGHT)
          .onClick((): void => {
          })
        }
        .width('100%')
        .height('100%')
        .padding({ left: 24, right: 24, top: 24, bottom: this.overlayBottomPadding() })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(this.isDark ? MASK_DARK : MASK_LIGHT)
        .onClick((): void => {
          pasteCoordinator.cancel()
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    if (this.pastePromptVisible) {
      pasteCoordinator.cancel()
      return true
    }
    this.context.eventHub.emit(EVENT_BACK_PRESS)
    return true
  }
}
