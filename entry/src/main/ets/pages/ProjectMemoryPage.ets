/**
 * 项目记忆页（1.2.0，对齐安卓 1.1.15 / 1.1.16 ProjectMemoryScreen）：两个页签——
 *  记忆：检索 / 新增 / 编辑 / 删除（memory/list|save|delete）；
 *  技能：只读列表（skills/list，首次切到这个页签才拉）。同名技能可同时出现在宿主与工作区两处，
 *  列表键带下标唯一化（安卓 1.1.16 修过的闪退）。
 * 记忆正文可能由 agent 写入，列表上方持续提示「可能含 AI 生成内容」。
 * 数据走宿主独立扩展 dsh-mobile-devtools；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import {
  devList, DevtoolsApi, devErrText, devTimeMs, isDevtoolsMissing, memoryMatches, memoryTags, pickWorkspaceId,
  skillKey, splitTags, wsTitleOf
} from '../common/Devtools';
import { jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { formatTime } from '../common/Util';
import { T, TF } from '../common/I18n';
import { AiTag, EmptyState, InfoBanner, PageHeader, SectionTitle, Tag } from '../components/Ui';
import { DevtoolsMissing, LoadOrError, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const TAB_MEMORY: number = 0;
const TAB_SKILLS: number = 1;

@Entry
@Component
struct ProjectMemoryPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State tab: number = TAB_MEMORY;
  @State loading: boolean = true;
  @State loaded: boolean = false;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State memories: Record<string, Object>[] = [];
  @State query: string = '';
  @State applied: string = '';
  @State expanded: string = '';
  @State skills: Record<string, Object>[] = [];
  @State skillsLoaded: boolean = false;
  @State skillsLoading: boolean = false;
  @State skillsError: string = '';
  @State busy: boolean = false;
  // 编辑
  @State editOpen: boolean = false;
  @State editId: string = '';
  @State fTitle: string = '';
  @State fBody: string = '';
  @State fTags: string = '';
  @State fError: string = '';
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
      await this.loadMemory();
      if (this.tab === TAB_SKILLS) {
        await this.loadSkills();
      }
    } catch (e) {
      this.errorText = devErrText(e as Object);
      this.loading = false;
    }
  }

  async loadMemory(): Promise<void> {
    if (!this.dev || !this.wsId) {
      this.loading = false;
      return;
    }
    const forWs: string = this.wsId;
    this.loading = true;
    try {
      const extra: Array<[string, string]> = [];
      if (this.applied) {
        extra.push(['q', this.applied]);
      }
      const r: Record<string, Object> = await this.dev.getWs('memory/list', forWs, extra);
      if (forWs !== this.wsId) {
        return;
      }
      this.memories = devList(r, ['items', 'memories', 'entries']);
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

  async loadSkills(): Promise<void> {
    if (!this.dev || !this.wsId) {
      return;
    }
    const forWs: string = this.wsId;
    this.skillsLoading = true;
    try {
      const r: Record<string, Object> = await this.dev.getWs('skills/list', forWs, []);
      if (forWs !== this.wsId) {
        return;
      }
      this.skills = devList(r, ['skills', 'items']);
      this.skillsLoaded = true;
      this.skillsError = '';
    } catch (e) {
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.skillsError = devErrText(e as Object);
    } finally {
      this.skillsLoading = false;
    }
  }

  private shown(): Record<string, Object>[] {
    return this.memories.filter((m: Record<string, Object>) => memoryMatches(m, this.applied));
  }

  private openEdit(m: Record<string, Object> | null): void {
    this.editId = m !== null ? jStr(m, 'id') : '';
    this.fTitle = m !== null ? jStr(m, 'title') : '';
    this.fBody = m !== null ? jStr(m, 'body') : '';
    this.fTags = m !== null ? memoryTags(m).join(', ') : '';
    this.fError = '';
    this.editOpen = true;
  }

  async saveEdit(): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    if (!this.fTitle.trim()) {
      this.fError = T('mem_err_title');
      return;
    }
    if (!this.fBody.trim()) {
      this.fError = T('mem_err_body');
      return;
    }
    this.busy = true;
    try {
      const body: Record<string, Object> = { 'title': this.fTitle.trim(), 'body': this.fBody.trim(), 'tags': splitTags(this.fTags) };
      if (this.editId) {
        body['id'] = this.editId;
      }
      await this.dev.postWs('memory/save', this.wsId, body);
      this.editOpen = false;
      promptAction.showToast({ message: T('mem_saved') });
      await this.loadMemory();
    } catch (e) {
      this.fError = devErrText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  async remove(m: Record<string, Object>): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('mem_delete_title'),
        message: TF('mem_delete_msg', jStr(m, 'title')),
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
      await this.dev.postWs('memory/delete', this.wsId, { 'id': jStr(m, 'id') });
      promptAction.showToast({ message: T('mem_deleted') });
      await this.loadMemory();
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
        .padding({ left: Space.L, right: Space.L, top: Space.S, bottom: Space.S })
      Row()
        .width('60%')
        .height(2)
        .borderRadius(1)
        .backgroundColor(this.tab === idx ? $r('app.color.accent') : Color.Transparent)
    }
    .onClick(() => {
      this.tab = idx;
      if (idx === TAB_SKILLS && !this.skillsLoaded && !this.skillsLoading) {
        void this.loadSkills();
      }
    })
  }

  @Builder
  memoryRow(m: Record<string, Object>) {
    Column() {
      Row() {
        Text(jStr(m, 'title') || T('mem_untitled'))
          .fontSize(FontSize.ROW)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(T('edit')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).padding(Space.XS)
          .onClick(() => {
            this.openEdit(m);
          })
        Text(T('delete')).fontSize(FontSize.SECTION).fontColor($r('app.color.danger')).padding(Space.XS)
          .onClick(() => {
            void this.remove(m);
          })
      }
      .width('100%')
      if (jStr(m, 'body')) {
        Text(jStr(m, 'body'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(this.expanded === jStr(m, 'id') ? 200 : 2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
          .margin({ top: 2 })
      }
      if (memoryTags(m).length > 0 || devTimeMs(m, 'updatedAt') > 0) {
        Row({ space: Space.XS }) {
          ForEach(memoryTags(m), (t: string) => {
            Tag({ text: t })
          }, (t: string) => t)
          if (devTimeMs(m, 'updatedAt') > 0) {
            Text(formatTime(devTimeMs(m, 'updatedAt'))).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
          }
        }
        .margin({ top: Space.XS })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.ROW)
    .margin({ bottom: Space.S })
    .onClick(() => {
      this.expanded = this.expanded === jStr(m, 'id') ? '' : jStr(m, 'id');
    })
  }

  @Builder
  memoryTab() {
    Row({ space: Space.S }) {
      TextInput({ text: this.query, placeholder: T('mem_search_ph') })
        .layoutWeight(1)
        .height(Size.INLINE)
        .fontSize(FontSize.ROW)
        .enterKeyType(EnterKeyType.Search)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .onChange((v: string) => {
          this.query = v;
          if (!v) {
            this.applied = '';
          }
        })
        .onSubmit(() => {
          this.applied = this.query.trim();
          void this.loadMemory();
        })
      Button(T('search'))
        .fontSize(FontSize.COMPACT)
        .height(Size.INLINE)
        .backgroundColor($r('app.color.accent_surface'))
        .fontColor($r('app.color.accent'))
        .onClick(() => {
          this.applied = this.query.trim();
          void this.loadMemory();
        })
      Button(T('mem_new'))
        .fontSize(FontSize.COMPACT)
        .height(Size.INLINE)
        .enabled(!this.busy)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .onClick(() => {
          this.openEdit(null);
        })
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
    if (!this.loaded) {
      LoadOrError({
        loading: this.loading, error: this.errorText, onRetry: () => {
          void this.loadMemory();
        }
      })
    } else {
      Scroll() {
        Column() {
          Row() {
            Text(TF('mem_count', this.shown().length)).fontSize(FontSize.COMPACT).fontColor($r('app.color.section_text'))
              .layoutWeight(1)
            AiTag()
          }
          .width('100%')
          .padding({ top: Space.M, bottom: Space.XS })
          Text(T('mem_ai_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
            .margin({ bottom: Space.S })
          if (this.shown().length === 0) {
            EmptyState({ glyph: '✎', title: '', text: this.applied ? TF('mem_no_match', this.applied) : T('mem_empty') })
          }
          ForEach(this.shown(), (m: Record<string, Object>) => {
            this.memoryRow(m)
          }, (m: Record<string, Object>, i: number) => `m-${i}-${jStr(m, 'id')}-${jStr(m, 'title')}-${jStr(m, 'body').length}-` +
            (this.expanded === jStr(m, 'id')))
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  skillsTab() {
    if (!this.skillsLoaded) {
      LoadOrError({
        loading: this.skillsLoading, error: this.skillsError, onRetry: () => {
          void this.loadSkills();
        }
      })
    } else {
      Scroll() {
        Column() {
          SectionTitle({ text: TF('mem_skills_count', this.skills.length) })
          if (this.skills.length === 0) {
            EmptyState({ glyph: '✦', title: '', text: T('mem_skills_empty') })
          }
          Column() {
            ForEach(this.skills, (s: Record<string, Object>) => {
              Column() {
                Text(jStr(s, 'name')).fontSize(FontSize.ROW).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                if (jStr(s, 'description')) {
                  Text(jStr(s, 'description')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
                    .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').margin({ top: 2 })
                }
                if (jStr(s, 'path')) {
                  Text([jStr(s, 'source'), jStr(s, 'path')].filter((x: string) => x.length > 0).join(' · '))
                    .fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_tertiary'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').margin({ top: 2 })
                }
              }
              .padding({ top: Space.S, bottom: Space.S })
            }, (s: Record<string, Object>, i: number) => skillKey(s, i))
          }
          .padding({ left: Space.PAGE, right: Space.PAGE })
          Text(T('mem_skills_readonly')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S })
        }
        .width('100%')
        .padding({ bottom: Space.XXL })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  editDialog() {
    Column() {
      Column() {
        Text(this.editId ? T('mem_edit') : T('mem_new')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).width('100%')
        TextInput({ text: this.fTitle, placeholder: T('mem_title_ph') })
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.M })
          .onChange((v: string) => {
            this.fTitle = v;
            this.fError = '';
          })
        TextArea({ text: this.fBody, placeholder: T('mem_body_ph') })
          .height(160)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.S })
          .onChange((v: string) => {
            this.fBody = v;
            this.fError = '';
          })
        TextInput({ text: this.fTags, placeholder: T('mem_tags_ph') })
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.S })
          .onChange((v: string) => {
            this.fTags = v;
          })
        if (this.fError) {
          Text(this.fError).fontSize(FontSize.SECTION).fontColor($r('app.color.danger')).width('100%')
            .margin({ top: Space.S })
        }
        Row({ space: Space.S }) {
          Blank()
          Button(T('cancel'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.editOpen = false;
            })
          Button(this.busy ? T('working') : T('save'))
            .fontSize(FontSize.ROW)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              void this.saveEdit();
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('90%')
      .onClick(() => {
        // 吞掉点击
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_project_memory'), subtitle: wsTitleOf(this.workspaces, this.wsId, T('dev_via_devtools')),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            void this.loadWorkspaces('');
          }
        })
        if (this.busy) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        WsChips({
          items: this.workspaces, selected: this.wsId, locked: this.busy, onPick: (id: string) => {
            this.wsId = id;
            this.loaded = false;
            this.memories = [];
            this.skills = [];
            this.skillsLoaded = false;
            void this.loadMemory();
            if (this.tab === TAB_SKILLS) {
              void this.loadSkills();
            }
          }
        })
        Row() {
          this.tabChip(TAB_MEMORY, T('mem_tab_memory'))
          this.tabChip(TAB_SKILLS, T('mem_tab_skills'))
        }
        .width('100%')
        .padding({ left: Space.S })
        if (!this.wsId && !this.loading) {
          EmptyState({ glyph: '✎', title: '', text: this.errorText ? this.errorText : T('dev_no_workspace') })
        } else if (this.notInstalled) {
          Scroll() {
            DevtoolsMissing({
              onRetry: () => {
                void this.loadMemory();
              }
            })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
        } else if (this.tab === TAB_MEMORY) {
          this.memoryTab()
        } else {
          this.skillsTab()
        }
        if (this.errorText && this.loaded && this.tab === TAB_MEMORY) {
          InfoBanner({ text: this.errorText, tone: 'error' })
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.editOpen) {
        this.editDialog()
      }

      NavDrawerOverlay({
        current: 'pages/ProjectMemoryPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
