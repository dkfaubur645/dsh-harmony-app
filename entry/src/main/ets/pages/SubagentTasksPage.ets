/**
 * 子代理任务页（1.2.0，对齐安卓 1.1.15 SubagentTasksScreen）：宿主扩展汇总的子代理任务树（状态 / 耗时 / 产出），只读。
 * 与会话内的「子代理」页（能续话打断）不是一回事。有任务在跑时每 10 秒静默刷新、耗时每秒走。
 * 任务标题与产出是 agent 生成的，逐条带「AI 生成」标识。
 * 数据走宿主独立扩展 dsh-mobile-devtools（subagents）；没装扩展或任务源为空时如实提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import {
  devIsTerminal, devList, devStatusView, DevtoolsApi, devErrText, devTimeMs, FlatTask, flattenTasks,
  isDevtoolsMissing, pickWorkspaceId, taskDuration, taskHidden, wsTitleOf
} from '../common/Devtools';
import { jObjs, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { formatTime, openLinkOrCopy } from '../common/Util';
import { T, TF } from '../common/I18n';
import { AiTag, EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';
import { DevtoolsMissing, LoadOrError, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

@Entry
@Component
struct SubagentTasksPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State loading: boolean = true;
  @State loaded: boolean = false;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State flat: FlatTask[] = [];
  @State note: string = '';
  @State collapsed: string[] = [];
  @State now: number = Date.now();
  private client: ApiClient | null = null;
  private dev: DevtoolsApi | null = null;
  private tick: number = -1;
  private sinceRefresh: number = 0;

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
    this.tick = setInterval(() => {
      this.onTick();
    }, 1000);
  }

  aboutToDisappear(): void {
    if (this.tick >= 0) {
      clearInterval(this.tick);
      this.tick = -1;
    }
  }

  private anyRunning(): boolean {
    return this.flat.some((f: FlatTask) => jStr(f.task, 'status') !== '' && !devIsTerminal(jStr(f.task, 'status')));
  }

  private onTick(): void {
    if (!this.anyRunning()) {
      this.sinceRefresh = 0;
      return;
    }
    this.now = Date.now();
    this.sinceRefresh++;
    if (this.sinceRefresh >= 10 && !this.loading) {
      this.sinceRefresh = 0;
      void this.load();
    }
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
      const r: Record<string, Object> = await this.dev.getWs('subagents', forWs, []);
      if (forWs !== this.wsId) {
        return;
      }
      this.flat = flattenTasks(devList(r, ['tasks', 'items']));
      this.note = jStr(r, 'note');
      this.now = Date.now();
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

  private toggle(id: string): void {
    if (this.collapsed.indexOf(id) >= 0) {
      this.collapsed = this.collapsed.filter((x: string) => x !== id);
    } else {
      const next: string[] = this.collapsed.slice();
      next.push(id);
      this.collapsed = next;
    }
  }

  @Builder
  taskRow(f: FlatTask) {
    Row() {
      if (jObjs(f.task, 'children').length > 0) {
        Text(this.collapsed.indexOf(jStr(f.task, 'id')) >= 0 ? '▸' : '▾')
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_secondary'))
          .width(24)
          .onClick(() => {
            this.toggle(jStr(f.task, 'id'));
          })
      } else {
        Row().width(24)
      }
      Column() {
        Row() {
          Text(jStr(f.task, 'title') || jStr(f.task, 'name') || jStr(f.task, 'id').substring(0, 16) || T('sat_untitled'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          StatusChip({ text: devStatusView(jStr(f.task, 'status')).label, tone: devStatusView(jStr(f.task, 'status')).tone })
            .margin({ left: Space.XS })
        }
        .width('100%')
        Row({ space: Space.XS }) {
          AiTag()
          Text([
            devTimeMs(f.task, 'startedAt') > 0 ? formatTime(devTimeMs(f.task, 'startedAt')) :
              (devTimeMs(f.task, 'createdAt') > 0 ? formatTime(devTimeMs(f.task, 'createdAt')) : ''),
            taskDuration(f.task, this.now) ? TF('sat_took', taskDuration(f.task, this.now)) : '',
            jStr(f.task, 'id').substring(0, 12)
          ].filter((x: string) => x.length > 0).join(' · '))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 2 })
        if (jStr(f.task, 'outputUrl') || jStr(f.task, 'url')) {
          Text(jStr(f.task, 'outputUrl') || jStr(f.task, 'url'))
            .fontSize(FontSize.CAPTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.accent'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
            .onClick(() => {
              openLinkOrCopy(this.ctx(), jStr(f.task, 'outputUrl') || jStr(f.task, 'url'));
            })
        }
        if (jStr(f.task, 'outputPath') || jStr(f.task, 'output') || jStr(f.task, 'resultPath')) {
          Text(jStr(f.task, 'outputPath') || jStr(f.task, 'output') || jStr(f.task, 'resultPath'))
            .fontSize(FontSize.CAPTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice)
            .width('100%')
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: Space.PAGE + f.depth * 18, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_subagent_tasks'), subtitle: wsTitleOf(this.workspaces, this.wsId, T('sat_subtitle')),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            void this.loadWorkspaces('');
          }
        })
        WsChips({
          items: this.workspaces, selected: this.wsId, onPick: (id: string) => {
            this.wsId = id;
            this.loaded = false;
            this.flat = [];
            this.collapsed = [];
            void this.load();
          }
        })
        if (!this.wsId && !this.loading) {
          EmptyState({ glyph: '⑂', title: '', text: this.errorText ? this.errorText : T('dev_no_workspace') })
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
              Text(T('sat_intro')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
                .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
              if (this.note) {
                InfoBanner({ text: this.note, tone: 'info' })
              }
              if (this.flat.length === 0) {
                EmptyState({ glyph: '⑂', title: T('sat_empty_title'), text: this.note ? T('sat_empty_with_note') : T('sat_empty') })
              } else {
                SectionTitle({ text: this.anyRunning() ? TF('sat_count_running', this.flat.length) : TF('sat_count', this.flat.length) })
                ForEach(this.flat, (f: FlatTask) => {
                  if (!taskHidden(f, this.collapsed)) {
                    this.taskRow(f)
                  }
                }, (f: FlatTask, i: number) => (jStr(f.task, 'id') || 't') + '-' + i + '-' + jStr(f.task, 'status') + '-' +
                  this.now + '-' + this.collapsed.length)
              }
            }
            .width('100%')
            .padding({ bottom: Space.XXL })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
          .scrollBar(BarState.Off)
        }
        if (this.errorText && this.loaded) {
          InfoBanner({ text: this.errorText, tone: 'error' })
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      NavDrawerOverlay({
        current: 'pages/SubagentTasksPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
