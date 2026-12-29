/**
 * 服务器浏览器开发面板（1.2.0，对齐安卓 1.1.15 BrowserDevPanel）：控制台 / 网络 / Cookie 三个页签 + 在当前页执行 JS。
 * 作用于服务器浏览器（服务器上那台 Chromium）当前打开的页面；从服务器浏览器页右上角「开发」进入。
 * 数据走宿主独立扩展 dsh-mobile-devtools（browser/*）；没装扩展时降级提示。
 * 扩展默认连 CDP 127.0.0.1:9223，与 server-browser / Companion 的 9222 不一致时回 BROWSER_UNAVAILABLE，
 * 错误文案会提示在电脑上设置 DSH_BROWSER_CDP（安卓 1.1.19 同口径）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { devCellText, devList, DevtoolsApi, devErrText, isDevtoolsMissing } from '../common/Devtools';
import { jBool, jNum, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { formatSize, formatTime } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, Tag } from '../components/Ui';
import { DevtoolsMissing, LoadOrError } from '../components/DevKit';

const TAB_CONSOLE: number = 0;
const TAB_NETWORK: number = 1;
const TAB_COOKIES: number = 2;
const LIST_KEYS: string[] = ['entries', 'logs', 'items', 'console', 'network', 'cookies', 'results'];

function entryTime(e: Record<string, Object>): number {
  for (const k of ['ts', 'time', 'timestamp']) {
    const n: number = jNum(e, k, 0);
    if (n > 0) {
      return n < 100000000000 ? n * 1000 : n;
    }
  }
  return 0;
}

@Entry
@Component
struct BrowserDevPage {
  @State tab: number = TAB_CONSOLE;
  @State loading: boolean = true;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State entries: Record<string, Object>[] = [];
  @State loaded: boolean = false;
  @State expression: string = '';
  @State evalBusy: boolean = false;
  @State evalResult: string = '';
  @State evalError: string = '';
  @State busy: boolean = false;
  private dev: DevtoolsApi | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const client: ApiClient | null = await openClient(this.ctx());
    if (!client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.dev = new DevtoolsApi(client);
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.dev) {
      return;
    }
    const which: number = this.tab;
    this.loading = true;
    try {
      let r: Record<string, Object>;
      if (which === TAB_CONSOLE) {
        r = await this.dev.browserConsole();
      } else if (which === TAB_NETWORK) {
        r = await this.dev.browserNetwork();
      } else {
        r = await this.dev.browserCookies();
      }
      if (which !== this.tab) {
        return;
      }
      this.entries = devList(r, LIST_KEYS);
      this.loaded = true;
      this.notInstalled = false;
      this.errorText = '';
    } catch (e) {
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.errorText = devErrText(e as Object);
      this.loaded = false;
    } finally {
      if (which === this.tab) {
        this.loading = false;
      }
    }
  }

  async runEval(): Promise<void> {
    if (!this.dev || this.evalBusy) {
      return;
    }
    if (!this.expression.trim()) {
      promptAction.showToast({ message: T('bd_enter_js') });
      return;
    }
    this.evalBusy = true;
    this.evalError = '';
    try {
      const r: Record<string, Object> = await this.dev.browserEval(this.expression.trim());
      let v: Object | undefined = r['result'];
      if (v === undefined) {
        v = r['value'];
      }
      if (v === undefined) {
        v = r['output'];
      }
      if (v !== undefined) {
        const t: string = devCellText(v);
        this.evalResult = t ? t : 'undefined';
      } else {
        const keys: string[] = Object.keys(r).filter((k: string) => k !== 'ok');
        const lines: string[] = keys.map((k: string) => k + ' = ' + devCellText(r[k]));
        this.evalResult = lines.length > 0 ? lines.join('\n') : T('bd_eval_no_value');
      }
      if (this.tab === TAB_CONSOLE) {
        await this.load();
      }
    } catch (e) {
      this.evalResult = '';
      this.evalError = isDevtoolsMissing(e as Object) ? T('bd_eval_missing') : devErrText(e as Object);
    } finally {
      this.evalBusy = false;
    }
  }

  async deleteCookie(c: Record<string, Object>): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('bd_cookie_delete_title'),
        message: TF('bd_cookie_delete_msg', jStr(c, 'name'), jStr(c, 'domain') + jStr(c, 'path')),
        buttons: [{ text: T('cancel'), color: '#7A7D83' }, { text: T('delete'), color: '#B3261E' }]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      await this.dev.browserCookieDelete(jStr(c, 'name'), jStr(c, 'domain'), jStr(c, 'path'));
      promptAction.showToast({ message: T('bd_cookie_deleted') });
      await this.load();
    } catch (e) {
      promptAction.showToast({ message: devErrText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  tabChip(idx: number, label: string) {
    Column() {
      Text(label)
        .fontSize(FontSize.ROW)
        .fontWeight(this.tab === idx ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.tab === idx ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      Row()
        .width('60%')
        .height(2)
        .borderRadius(1)
        .backgroundColor(this.tab === idx ? $r('app.color.accent') : Color.Transparent)
    }
    .onClick(() => {
      if (this.tab !== idx) {
        this.tab = idx;
        this.entries = [];
        this.loaded = false;
        void this.load();
      }
    })
  }

  @Builder
  consoleRow(e: Record<string, Object>) {
    Row() {
      Tag({ text: jStr(e, 'level') || jStr(e, 'type') || 'log' })
      Column() {
        Text(jStr(e, 'text') || jStr(e, 'message') || devCellText(e['args']))
          .fontSize(FontSize.SECTION)
          .fontFamily(MONO_FONT)
          .fontColor((jStr(e, 'level') || jStr(e, 'type')).toLowerCase() === 'error' ? $r('app.color.danger') :
            $r('app.color.text_primary'))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
        if (entryTime(e) > 0) {
          Text(formatTime(entryTime(e))).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: Space.S })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }

  @Builder
  networkRow(e: Record<string, Object>) {
    Row() {
      Tag({ text: (jStr(e, 'method') || 'GET') + (jNum(e, 'status', 0) > 0 ? ' ' + jNum(e, 'status', 0) : '') })
      Column() {
        Text(jStr(e, 'url'))
          .fontSize(FontSize.SECTION)
          .fontFamily(MONO_FONT)
          .fontColor(jNum(e, 'status', 0) >= 400 ? $r('app.color.danger') : $r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text([
          jStr(e, 'type') || jStr(e, 'resourceType'),
          jNum(e, 'durationMs', jNum(e, 'duration', -1)) >= 0 ? jNum(e, 'durationMs', jNum(e, 'duration', 0)) + 'ms' : '',
          jNum(e, 'size', -1) >= 0 ? formatSize(jNum(e, 'size', 0)) : '',
          jStr(e, 'error')
        ].filter((x: string) => x.length > 0).join(' · '))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: Space.S })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }

  @Builder
  cookieRow(e: Record<string, Object>) {
    Row() {
      Column() {
        Row({ space: Space.XS }) {
          Text(jStr(e, 'name')).fontSize(FontSize.ROW).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (jBool(e, 'httpOnly')) {
            Tag({ text: 'HttpOnly' })
          }
          if (jBool(e, 'secure')) {
            Tag({ text: 'Secure' })
          }
        }
        Text(jStr(e, 'domain') + jStr(e, 'path')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary'))
          .maxLines(1).margin({ top: 2 })
        if (jStr(e, 'value')) {
          Text(jStr(e, 'value')).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_tertiary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(T('delete')).fontSize(FontSize.SECTION).fontColor($r('app.color.danger')).padding(Space.S)
        .opacity(this.busy ? 0.4 : 1)
        .onClick(() => {
          void this.deleteCookie(e);
        })
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.S, top: Space.S, bottom: Space.S })
  }

  build() {
    Column() {
      PageHeader({
        title: T('bd_title'), subtitle: T('bd_subtitle'), actionText: T('refresh'),
        onBack: () => {
          router.back();
        },
        onAction: () => {
          void this.load();
        }
      })
      Row({ space: Space.S }) {
        TextInput({ text: this.expression, placeholder: 'document.title' })
          .layoutWeight(1)
          .height(Size.INLINE)
          .fontSize(FontSize.COMPACT)
          .fontFamily(MONO_FONT)
          .enterKeyType(EnterKeyType.Go)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.expression = v;
          })
          .onSubmit(() => {
            void this.runEval();
          })
        Button(this.evalBusy ? T('working') : T('bd_run_js'))
          .fontSize(FontSize.COMPACT)
          .height(Size.INLINE)
          .enabled(!this.evalBusy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.runEval();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE })
      Text(T('bd_run_js_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
      if (this.evalError) {
        InfoBanner({ text: this.evalError, tone: 'error' })
      }
      if (this.evalResult) {
        Column() {
          Text(this.evalResult)
            .fontSize(FontSize.SECTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_primary'))
            .copyOption(CopyOptions.LocalDevice)
            .maxLines(12)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding(Space.M)
            .backgroundColor($r('app.color.code_bg'))
            .borderRadius(Radius.CONTROL)
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      }
      Row() {
        this.tabChip(TAB_CONSOLE, T('bd_console'))
        this.tabChip(TAB_NETWORK, T('bd_network'))
        this.tabChip(TAB_COOKIES, 'Cookie')
      }
      .width('100%')
      .padding({ left: Space.S, top: Space.S })
      if (this.loading && this.loaded) {
        Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
      }
      if (this.notInstalled) {
        Scroll() {
          DevtoolsMissing({
            onRetry: () => {
              void this.load();
            }
          })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
      } else if (!this.loaded) {
        LoadOrError({
          loading: this.loading, error: this.errorText, onRetry: () => {
            void this.load();
          }
        })
      } else if (this.entries.length === 0) {
        EmptyState({
          glyph: '∅', title: '',
          text: this.tab === TAB_CONSOLE ? T('bd_console_empty') : (this.tab === TAB_NETWORK ? T('bd_network_empty') :
            T('bd_cookies_empty'))
        })
      } else {
        List() {
          ForEach(this.entries, (e: Record<string, Object>) => {
            ListItem() {
              if (this.tab === TAB_CONSOLE) {
                this.consoleRow(e)
              } else if (this.tab === TAB_NETWORK) {
                this.networkRow(e)
              } else {
                this.cookieRow(e)
              }
            }
          }, (e: Record<string, Object>, i: number) => this.tab + ':' + i + ':' + jStr(e, 'name') + jStr(e, 'url') +
            jStr(e, 'text'))
        }
        .layoutWeight(1)
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
