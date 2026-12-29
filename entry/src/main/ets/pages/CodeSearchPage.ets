/**
 * 代码搜索页（1.2.0，对齐安卓 1.1.15 CodeSearchScreen）：选工作区 + 关键字 + 文件类型 / 子目录过滤，
 * 结果 path:line + 文本，点开文件预览并定位到那一行。
 * 搜索在宿主独立扩展 dsh-mobile-devtools 里跑（ripgrep 优先、grep 兜底，8 秒超时回部分结果）；
 * 宿主没装扩展时降级为安装说明。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import {
  DevtoolsApi, devErrText, isDevtoolsMissing, pickWorkspaceId, resolveArtifactPath, workspacePathOf, wsLabel
} from '../common/Devtools';
import { jBool, jNum, jObjs, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle } from '../components/Ui';
import { DevtoolsMissing, LoadOrError, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface CodeSearchParams {
  workspaceId?: string;
}

@Entry
@Component
struct CodeSearchPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State wsLoading: boolean = true;
  @State wsError: string = '';
  @State q: string = '';
  @State fileType: string = '';
  @State dir: string = '';
  @State limitText: string = '200';
  @State searching: boolean = false;
  @State searched: boolean = false;
  @State results: Record<string, Object>[] = [];
  @State truncated: boolean = false;
  @State errorText: string = '';
  @State notInstalled: boolean = false;
  private dev: DevtoolsApi | null = null;
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as CodeSearchParams;
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.dev = new DevtoolsApi(this.client);
    let wanted: string = params && params.workspaceId ? params.workspaceId : '';
    if (!wanted) {
      const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
      wanted = cur ? cur.workspaceId : '';
    }
    await this.loadWorkspaces(wanted);
  }

  async loadWorkspaces(wanted: string): Promise<void> {
    if (!this.client) {
      return;
    }
    this.wsLoading = true;
    try {
      this.workspaces = await this.client.getWorkspaces(false);
      this.wsId = pickWorkspaceId(this.workspaces, wanted || this.wsId);
      this.wsError = '';
    } catch (e) {
      this.wsError = devErrText(e as Object);
    } finally {
      this.wsLoading = false;
    }
  }

  private wsTitle(): string {
    for (const w of this.workspaces) {
      if (w.workspaceId === this.wsId) {
        return wsLabel(w);
      }
    }
    return T('dev_via_devtools');
  }

  private limit(): number {
    const n: number = Number(this.limitText.trim());
    if (isNaN(n) || n < 1) {
      return 200;
    }
    return Math.min(Math.floor(n), 1000);
  }

  async search(): Promise<void> {
    if (!this.dev || this.searching) {
      return;
    }
    if (!this.wsId) {
      promptAction.showToast({ message: T('cs_pick_ws') });
      return;
    }
    if (!this.q.trim()) {
      promptAction.showToast({ message: T('cs_enter_keyword') });
      return;
    }
    this.searching = true;
    this.errorText = '';
    this.notInstalled = false;
    try {
      const r: Record<string, Object> = await this.dev.search(this.wsId, this.q.trim(), this.fileType, this.dir, this.limit());
      this.results = jObjs(r, 'results');
      this.truncated = jBool(r, 'truncated');
    } catch (e) {
      this.results = [];
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.errorText = devErrText(e as Object);
    } finally {
      this.searched = true;
      this.searching = false;
    }
  }

  private openHit(hit: Record<string, Object>): void {
    const rel: string = jStr(hit, 'path');
    const abs: string = resolveArtifactPath(rel, workspacePathOf(this.workspaces, this.wsId));
    router.pushUrl({ url: 'pages/FilePreviewPage', params: { 'path': abs ? abs : rel, 'line': jNum(hit, 'line', 0) } });
  }

  @Builder
  input(placeholder: string, value: string, w: string, onChange: (v: string) => void) {
    TextInput({ text: value, placeholder: placeholder })
      .width(w)
      .height(Size.INLINE)
      .fontSize(FontSize.COMPACT)
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CONTROL)
      .onChange((v: string) => {
        onChange(v);
      })
  }

  @Builder
  hitRow(hit: Record<string, Object>) {
    Column() {
      Text(`${jStr(hit, 'path')}:${jNum(hit, 'line', 0)}`)
        .fontSize(FontSize.SECTION)
        .fontFamily(MONO_FONT)
        .fontColor($r('app.color.accent'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .ellipsisMode(EllipsisMode.START)
        .width('100%')
      Text(jStr(hit, 'text').trim())
        .fontSize(FontSize.SECTION)
        .fontFamily(MONO_FONT)
        .fontColor($r('app.color.text_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 2 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
    .onClick(() => {
      this.openHit(hit);
    })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_code_search'),
          subtitle: this.wsTitle(),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            void this.loadWorkspaces('');
          }
        })
        if (this.searching) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        WsChips({
          items: this.workspaces, selected: this.wsId, locked: this.searching, onPick: (id: string) => {
            this.wsId = id;
            this.results = [];
            this.searched = false;
            this.errorText = '';
          }
        })
        if (this.wsError) {
          InfoBanner({
            text: this.wsError, tone: 'error', actionText: T('retry'), onAction: () => {
              void this.loadWorkspaces('');
            }
          })
        }
        Column() {
          TextInput({ text: this.q, placeholder: T('cs_keyword_ph') })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .enterKeyType(EnterKeyType.Search)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.q = v;
            })
            .onSubmit(() => {
              void this.search();
            })
          Row({ space: Space.S }) {
            this.input(T('cs_type_ph'), this.fileType, '30%', (v: string) => {
              this.fileType = v;
            })
            this.input(T('cs_dir_ph'), this.dir, '40%', (v: string) => {
              this.dir = v;
            })
            TextInput({ text: this.limitText })
              .type(InputType.Number)
              .layoutWeight(1)
              .height(Size.INLINE)
              .textAlign(TextAlign.Center)
              .fontSize(FontSize.COMPACT)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.limitText = v;
              })
          }
          .width('100%')
          .margin({ top: Space.S })
          Button(this.searching ? T('cs_searching') : T('search'))
            .width('100%')
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .enabled(!this.searching && this.wsId.length > 0)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ top: Space.S })
            .onClick(() => {
              void this.search();
            })
          Text(T('cs_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
            .margin({ top: Space.XS })
        }
        .padding({ left: Space.PAGE, right: Space.PAGE })

        if (this.notInstalled) {
          Scroll() {
            DevtoolsMissing({
              onRetry: () => {
                void this.search();
              }
            })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
        } else if (this.errorText) {
          LoadOrError({
            loading: false, error: this.errorText, onRetry: () => {
              void this.search();
            }
          })
        } else if (this.workspaces.length === 0 && !this.wsLoading) {
          EmptyState({ glyph: '⌕', title: '', text: T('cs_no_workspace') })
        } else if (!this.searched) {
          EmptyState({ glyph: '⌕', title: T('cs_intro_title'), text: T('cs_intro_text') })
        } else if (this.results.length === 0) {
          EmptyState({ glyph: '∅', title: T('cs_no_results'), text: TF('cs_no_results_text', this.q.trim()) })
        } else {
          if (this.truncated) {
            InfoBanner({ text: TF('cs_truncated', this.results.length), tone: 'warn' })
          }
          SectionTitle({ text: TF('cs_results', this.results.length) })
          List() {
            ForEach(this.results, (hit: Record<string, Object>) => {
              ListItem() {
                this.hitRow(hit)
              }
            }, (hit: Record<string, Object>, i: number) => i + ':' + jStr(hit, 'path') + ':' + jNum(hit, 'line', 0))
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

      NavDrawerOverlay({
        current: 'pages/CodeSearchPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
