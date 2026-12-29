/**
 * 依赖页（1.2.0，对齐安卓 1.1.15 DepsScreen）：按生态分组的依赖清单 + 锁文件状态，
 * 验证 / 更新在宿主上跑（命令白名单、120 秒超时）并回显日志尾部。
 * 数据走宿主独立扩展 dsh-mobile-devtools（deps/list、deps/run）；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import {
  DepEcosystem, DepItem, DevtoolsApi, devErrText, ecosystemLabel, isDevtoolsMissing, parseEcosystems, pickWorkspaceId,
  wsTitleOf
} from '../common/Devtools';
import { jNum, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip, Tag } from '../components/Ui';
import { DevtoolsMissing, LoadOrError, LogBox, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const NO_EXIT: number = -99999;

@Entry
@Component
struct DepsPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State loading: boolean = true;
  @State loaded: boolean = false;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State ecosystems: DepEcosystem[] = [];
  @State filter: string = '';
  @State runningKey: string = '';
  @State runTitle: string = '';
  @State runLog: string = '';
  @State runExit: number = NO_EXIT;
  @State runError: string = '';
  @State hasRun: boolean = false;
  private client: ApiClient | null = null;
  private dev: DevtoolsApi | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.dev = new DevtoolsApi(this.client);
    const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
    await this.loadWorkspaces(cur ? cur.workspaceId : '');
  }

  async loadWorkspaces(wanted: string): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      this.workspaces = await this.client.getWorkspaces(false);
      this.wsId = pickWorkspaceId(this.workspaces, wanted || this.wsId);
      await this.load();
    } catch (e) {
      this.errorText = devErrText(e as Object);
      this.loading = false;
    }
  }

  async load(): Promise<void> {
    if (!this.dev || !this.wsId) {
      this.loading = false;
      return;
    }
    const forWs: string = this.wsId;
    this.loading = true;
    try {
      const r: Record<string, Object> = await this.dev.getWs('deps/list', forWs, []);
      if (forWs !== this.wsId) {
        return;
      }
      this.ecosystems = parseEcosystems(r);
      this.loaded = true;
      this.notInstalled = false;
      this.errorText = '';
    } catch (e) {
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.errorText = devErrText(e as Object);
    } finally {
      if (forWs === this.wsId) {
        this.loading = false;
      }
    }
  }

  async run(kind: string, action: string): Promise<void> {
    if (!this.dev || this.runningKey) {
      return;
    }
    if (action === 'update') {
      let ok: boolean = false;
      try {
        const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
          title: TF('dep_update_title', ecosystemLabel(kind)),
          message: T('dep_update_msg'),
          buttons: [{ text: T('cancel'), color: '#7A7D83' }, { text: T('dep_update'), color: '#4F5BD5' }]
        });
        ok = res.index === 1;
      } catch (e) {
        ok = false;
      }
      if (!ok) {
        return;
      }
    }
    this.runningKey = kind + '/' + action;
    this.runTitle = (action === 'verify' ? T('dep_verify') : T('dep_update')) + ' · ' + ecosystemLabel(kind);
    this.runError = '';
    this.hasRun = false;
    try {
      const r: Record<string, Object> = await this.dev.postWs('deps/run', this.wsId,
        { 'action': action, 'kind': kind, 'ecosystem': kind });
      this.runLog = jStr(r, 'log') || jStr(r, 'output');
      this.runExit = jNum(r, 'exitCode', NO_EXIT);
      this.hasRun = true;
      await this.load();
    } catch (e) {
      this.runError = devErrText(e as Object);
    } finally {
      this.runningKey = '';
    }
  }

  private shown(eco: DepEcosystem): DepItem[] {
    const f: string = this.filter.trim().toLowerCase();
    if (!f) {
      return eco.deps;
    }
    return eco.deps.filter((d: DepItem) => d.name.toLowerCase().indexOf(f) >= 0);
  }

  @Builder
  ecoBlock(eco: DepEcosystem) {
    Column() {
      Row() {
        Text(TF('dep_eco_count', ecosystemLabel(eco.kind), eco.deps.length))
          .fontSize(FontSize.COMPACT)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.section_text'))
          .layoutWeight(1)
        StatusChip({ text: eco.lockExists ? T('dep_lock_yes') : T('dep_lock_no'), tone: eco.lockExists ? 'ok' : 'bad' })
      }
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.SECTION, bottom: Space.S })
      Row({ space: Space.S }) {
        Text(eco.lockName)
          .fontSize(FontSize.CAPTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Button(T('dep_verify'))
          .fontSize(FontSize.SECTION)
          .height(30)
          .enabled(!this.runningKey)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            void this.run(eco.kind, 'verify');
          })
        Button(T('dep_update'))
          .fontSize(FontSize.SECTION)
          .height(30)
          .enabled(!this.runningKey)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.run(eco.kind, 'update');
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE })
      if (this.shown(eco).length === 0) {
        Text(eco.deps.length === 0 ? T('dep_eco_empty') : TF('dep_no_match', this.filter))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      } else {
        Column() {
          ForEach(this.shown(eco), (d: DepItem, i: number) => {
            Row() {
              Text(d.name)
                .fontSize(FontSize.COMPACT)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (d.scope) {
                Tag({ text: d.scope }).margin({ right: Space.S })
              }
              Text(d.version)
                .fontSize(FontSize.CAPTION)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
            }
            .width('100%')
            .height(Size.ROW)
          }, (d: DepItem, i: number) => eco.kind + ':' + i + ':' + d.name)
        }
        .padding({ left: Space.PAGE, right: Space.PAGE })
      }
    }
    .width('100%')
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_deps'), subtitle: wsTitleOf(this.workspaces, this.wsId, T('dev_via_devtools')),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            void this.loadWorkspaces('');
          }
        })
        if (this.runningKey || (this.loading && this.loaded)) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        WsChips({
          items: this.workspaces, selected: this.wsId, locked: this.runningKey.length > 0, onPick: (id: string) => {
            this.wsId = id;
            this.loaded = false;
            this.ecosystems = [];
            this.hasRun = false;
            void this.load();
          }
        })
        if (!this.wsId && !this.loading) {
          EmptyState({ glyph: '◫', title: '', text: this.errorText ? this.errorText : T('dev_no_workspace') })
        } else if (this.notInstalled) {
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
        } else {
          Scroll() {
            Column() {
              if (this.ecosystems.length === 0) {
                EmptyState({ glyph: '◫', title: T('dep_none_title'), text: T('dep_none_text') })
              } else {
                TextInput({ text: this.filter, placeholder: T('dep_filter') })
                  .height(Size.INLINE)
                  .fontSize(FontSize.ROW)
                  .backgroundColor($r('app.color.field'))
                  .borderRadius(Radius.CONTROL)
                  .margin({ left: Space.PAGE, right: Space.PAGE })
                  .onChange((v: string) => {
                    this.filter = v;
                  })
                ForEach(this.ecosystems, (eco: DepEcosystem) => {
                  this.ecoBlock(eco)
                }, (eco: DepEcosystem, i: number) => i + ':' + eco.kind + ':' + eco.deps.length + ':' + this.filter +
                  ':' + this.runningKey)
              }
              if (this.runningKey) {
                Row() {
                  LoadingProgress().width(20).height(20)
                  Text(TF('dep_running', this.runTitle)).fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_secondary')).margin({ left: Space.S }).layoutWeight(1)
                }
                .width('100%')
                .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
              }
              if (this.runError) {
                InfoBanner({ text: this.runError, tone: 'error' })
              }
              if (this.hasRun) {
                Row() {
                  Text(this.runTitle).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary')).layoutWeight(1)
                  if (this.runExit !== NO_EXIT) {
                    StatusChip({ text: TF('dev_exit_code', this.runExit), tone: this.runExit === 0 ? 'ok' : 'bad' })
                  }
                }
                .width('100%')
                .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.S })
                Column() {
                  LogBox({ log: this.runLog })
                }
                .padding({ left: Space.PAGE, right: Space.PAGE })
              }
            }
            .width('100%')
            .padding({ bottom: Space.XXL })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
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
        current: 'pages/DepsPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
