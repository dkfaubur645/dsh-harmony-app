/**
 * 1.2.0 devtools 各页共用件（对齐安卓 WorkspacePicker.kt / DevtoolsMissingBox / DevtoolsLogBox）：
 * 工作区横向选择条、「宿主未装 devtools 扩展」降级卡（带安装命令）、等宽日志框、整页加载 / 出错占位。
 */
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { WorkspaceItem } from '../common/Models';
import { devtoolsInstall, wsLabel } from '../common/Devtools';
import { T } from '../common/I18n';
import { CmdBox, EmptyState, InfoBanner } from './Ui';

/** 工作区选择条：横向胶囊，当前选中高亮；只有一个时也显示，便于看出在哪个工作区。 */
@Component
export struct WsChips {
  @Prop items: WorkspaceItem[] = [];
  @Prop selected: string = '';
  @Prop locked: boolean = false;
  onPick: (id: string) => void = (id: string) => {
  };

  build() {
    Column() {
      if (this.items.length > 0) {
        Scroll() {
          Row() {
            ForEach(this.items, (w: WorkspaceItem) => {
              Text(wsLabel(w))
                .fontSize(FontSize.SECTION)
                .fontColor(w.workspaceId === this.selected ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                .backgroundColor(w.workspaceId === this.selected ? $r('app.color.accent') : $r('app.color.field'))
                .borderRadius(Radius.CHIP)
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .margin({ right: Space.S })
                .opacity(this.locked && w.workspaceId !== this.selected ? 0.5 : 1)
                .onClick(() => {
                  if (!this.locked && w.workspaceId !== this.selected) {
                    this.onPick(w.workspaceId);
                  }
                })
            }, (w: WorkspaceItem) => w.workspaceId)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
    }
    .width('100%')
  }
}

/** 宿主没装 dsh-mobile-devtools：说明 + 安装命令 + 重新检测。 */
@Component
export struct DevtoolsMissing {
  onRetry: () => void = () => {
  };

  build() {
    Column() {
      EmptyState({ glyph: '⚙', title: T('dev_missing_title'), text: T('dev_missing_text') })
      CmdBox({ cmd: devtoolsInstall('web') })
      Text(T('dev_missing_bundles'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
      Button(T('dev_check_again'))
        .fontSize(FontSize.ROW)
        .height(36)
        .fontColor($r('app.color.accent'))
        .backgroundColor($r('app.color.accent_surface'))
        .margin({ top: Space.M })
        .onClick(() => {
          this.onRetry();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

/** 等宽日志框：可选中复制，限高后内部滚动。 */
@Component
export struct LogBox {
  @Prop log: string = '';
  @Prop maxH: number = 340;

  build() {
    Scroll() {
      Text(this.log ? this.log : T('dev_no_log'))
        .fontSize(FontSize.SECTION)
        .fontFamily(MONO_FONT)
        .fontColor($r('app.color.text_primary'))
        .copyOption(CopyOptions.LocalDevice)
        .width('100%')
        .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
    }
    .width('100%')
    .constraintSize({ minHeight: 72, maxHeight: this.maxH })
    .align(Alignment.TopStart)
    .backgroundColor($r('app.color.code_bg'))
    .border({ width: 1, color: $r('app.color.code_border') })
    .borderRadius(Radius.CONTROL)
    .scrollBar(BarState.Auto)
  }
}

/** 整页加载中 / 出错占位。 */
@Component
export struct LoadOrError {
  @Prop loading: boolean = false;
  @Prop error: string = '';
  onRetry: () => void = () => {
  };

  build() {
    Column() {
      if (this.loading) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.error) {
        InfoBanner({
          text: this.error, tone: 'error', actionText: T('retry'), onAction: () => {
            this.onRetry();
          }
        })
      }
    }
    .width('100%')
  }
}
