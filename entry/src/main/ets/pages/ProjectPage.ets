/**
 * 项目信息页（1.2.0，对齐安卓 1.1.15 ProjectScreen）：项目类型 / 应用名 / 项目名 / 包名 / 版本展示与修改
 * （保存前宿主自动打快照，改错可到「快照」页回滚），加编辑器主题选择（本机偏好）。
 * 数据走宿主独立扩展 dsh-mobile-devtools（project/info、project/update）；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace, getSetting, putSetting } from '../common/Store';
import {
  DevtoolsApi, devErrText, EditorTheme, editorThemeById, editorThemes, isDevtoolsMissing, pickWorkspaceId,
  projectTypes, SETTING_EDITOR_THEME, validPackageName, workspacePathOf, wsTitleOf
} from '../common/Devtools';
import { jObj, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, Tag } from '../components/Ui';
import { DevtoolsMissing, LoadOrError, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const SANS_FONT: string = 'HarmonyOS Sans';

class FieldDef {
  fieldKey: string = '';
  labelKey: string = '';
  hintKey: string = '';
  mono: boolean = false;

  constructor(fieldKey: string, labelKey: string, hintKey: string, mono: boolean) {
    this.fieldKey = fieldKey;
    this.labelKey = labelKey;
    this.hintKey = hintKey;
    this.mono = mono;
  }
}

function fieldDefs(): FieldDef[] {
  return [
    new FieldDef('appName', 'pj_app_name', 'pj_app_name_hint', false),
    new FieldDef('name', 'pj_name', 'pj_name_hint', false),
    new FieldDef('packageName', 'pj_package', 'pj_package_hint', true),
    new FieldDef('version', 'pj_version', 'pj_version_hint', true)
  ];
}

@Entry
@Component
struct ProjectPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State loading: boolean = true;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State info: Record<string, Object> | null = null;
  @State busy: boolean = false;
  @State editing: string = '';
  @State editText: string = '';
  @State editError: string = '';
  @State themeId: string = 'midnight';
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
    this.themeId = editorThemeById(await getSetting(this.ctx(), SETTING_EDITOR_THEME, '')).themeId;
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
      const raw: Record<string, Object> = await this.dev.getWs('project/info', forWs, []);
      if (forWs !== this.wsId) {
        return;
      }
      const inner: Record<string, Object> | null = jObj(raw, 'project');
      this.info = inner !== null ? inner : raw;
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

  private startEdit(f: FieldDef): void {
    if (this.busy) {
      return;
    }
    this.editing = f.fieldKey;
    this.editText = jStr(this.info, f.fieldKey);
    this.editError = '';
  }

  async saveEdit(): Promise<void> {
    if (!this.dev || this.busy || !this.editing) {
      return;
    }
    const v: string = this.editText.trim();
    if (!v) {
      this.editError = T('pj_err_empty');
      return;
    }
    if (this.editing === 'packageName' && !validPackageName(v)) {
      this.editError = T('pj_err_package');
      return;
    }
    const field: string = this.editing;
    this.busy = true;
    try {
      const fields: Record<string, Object> = {};
      fields[field] = v;
      // 宽松形状：field/value、fields 表、顶层同名字段都带上，宿主认哪个用哪个（与安卓同）
      const body: Record<string, Object> = { 'field': field, 'value': v, 'fields': fields };
      body[field] = v;
      await this.dev.postWs('project/update', this.wsId, body);
      this.editing = '';
      promptAction.showToast({ message: T('pj_saved') });
      await this.load();
    } catch (e) {
      this.editError = devErrText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  async pickTheme(t: EditorTheme): Promise<void> {
    this.themeId = t.themeId;
    await putSetting(this.ctx(), SETTING_EDITOR_THEME, t.themeId);
    promptAction.showToast({ message: TF('pj_theme_set', T(t.nameKey)) });
  }

  @Builder
  fieldRow(f: FieldDef) {
    Row() {
      Column() {
        Text(jStr(this.info, f.fieldKey) || T('pj_not_set'))
          .fontSize(FontSize.ROW)
          .fontFamily(f.mono ? MONO_FONT : SANS_FONT)
          .fontColor(jStr(this.info, f.fieldKey) ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T(f.labelKey) + ' · ' + T(f.hintKey))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(2)
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('✎').fontSize(FontSize.ROW).fontColor($r('app.color.accent')).padding(Space.S)
    }
    .width('100%')
    .padding({ left: Space.M, right: Space.S, top: Space.S, bottom: Space.S })
    .onClick(() => {
      this.startEdit(f);
    })
  }

  @Builder
  themeRow(t: EditorTheme) {
    Column() {
      Row() {
        Radio({ value: t.themeId, group: 'editorTheme' })
          .checked(this.themeId === t.themeId)
          .onChange((on: boolean) => {
            if (on && this.themeId !== t.themeId) {
              void this.pickTheme(t);
            }
          })
        Text(T(t.nameKey)).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary')).layoutWeight(1)
        Tag({ text: t.dark ? T('pj_dark') : T('pj_light') })
        Row({ space: 4 }) {
          Circle({ width: 12, height: 12 }).fill(t.keyword)
          Circle({ width: 12, height: 12 }).fill(t.str)
          Circle({ width: 12, height: 12 }).fill(t.comment)
          Circle({ width: 12, height: 12 }).fill(t.num)
        }
        .margin({ left: Space.S })
      }
      .width('100%')
      Row() {
        Text('1\n2').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.lineNumber).lineHeight(17)
        Column() {
          Text('// ' + T(t.nameKey)).fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.comment).lineHeight(17)
          Row() {
            Text('fun ').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.keyword).lineHeight(17)
            Text('main() { val s = ').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.foreground).lineHeight(17)
            Text('"dsh"').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.str).lineHeight(17)
            Text('; ').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.foreground).lineHeight(17)
            Text('42').fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor(t.num).lineHeight(17)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: Space.M })
      }
      .width('100%')
      .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      .backgroundColor(t.background)
      .borderRadius(Radius.COMPACT)
      .margin({ top: Space.S })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.ROW)
    .border({ width: this.themeId === t.themeId ? 2 : 1,
      color: this.themeId === t.themeId ? $r('app.color.accent') : $r('app.color.card_border') })
    .margin({ bottom: Space.S })
    .onClick(() => {
      if (this.themeId !== t.themeId) {
        void this.pickTheme(t);
      }
    })
  }

  @Builder
  editDialog() {
    Column() {
      Column() {
        Text(T('edit') + ' · ' + T(this.editLabelKey())).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).width('100%')
        TextInput({ text: this.editText })
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .fontFamily(this.editing === 'packageName' || this.editing === 'version' ? MONO_FONT : SANS_FONT)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.M })
          .onChange((v: string) => {
            this.editText = v;
            this.editError = '';
          })
        if (this.editing === 'packageName') {
          Text(T('pj_package_warn')).fontSize(FontSize.CAPTION).fontColor($r('app.color.warning')).width('100%')
            .margin({ top: Space.S })
        }
        Text(T('pj_snapshot_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
          .margin({ top: Space.S })
        if (this.editError) {
          Text(this.editError).fontSize(FontSize.SECTION).fontColor($r('app.color.danger')).width('100%')
            .margin({ top: Space.S })
        }
        Row({ space: Space.S }) {
          Blank()
          Button(T('cancel'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.editing = '';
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

  private editLabelKey(): string {
    for (const f of fieldDefs()) {
      if (f.fieldKey === this.editing) {
        return f.labelKey;
      }
    }
    return 'pj_name';
  }

  @Builder
  content() {
    Scroll() {
      Column() {
        SectionTitle({ text: T('pj_info') })
        Column() {
          Row() {
            Column() {
              Text(T('pj_type')).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
              if (projectTypes(this.info).length === 0) {
                Text(T('pj_type_unknown')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .margin({ top: 2 })
              } else {
                Row({ space: Space.XS }) {
                  ForEach(projectTypes(this.info), (t: string) => {
                    Tag({ text: t })
                  }, (t: string) => t)
                }
                .margin({ top: Space.XS })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
          ForEach(fieldDefs(), (f: FieldDef) => {
            Column() {
              Divider().color($r('app.color.divider')).margin({ left: Space.M })
              this.fieldRow(f)
            }
          }, (f: FieldDef) => f.fieldKey + ':' + jStr(this.info, f.fieldKey))
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .margin({ left: Space.PAGE, right: Space.PAGE })
        Text(T('pj_edit_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S })
        if (workspacePathOf(this.workspaces, this.wsId)) {
          Text(T('pj_ws_path') + ' ' + workspacePathOf(this.workspaces, this.wsId))
            .fontSize(FontSize.CAPTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
        }
        SectionTitle({ text: T('pj_editor_theme') })
        Column() {
          ForEach(editorThemes(), (t: EditorTheme) => {
            this.themeRow(t)
          }, (t: EditorTheme) => t.themeId + ':' + (t.themeId === this.themeId))
          Text(T('pj_theme_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
        }
        .padding({ left: Space.PAGE, right: Space.PAGE })
      }
      .width('100%')
      .padding({ bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_project'), subtitle: wsTitleOf(this.workspaces, this.wsId, T('dev_via_devtools')),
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
            this.info = null;
            void this.load();
          }
        })
        if (!this.wsId && !this.loading) {
          EmptyState({ glyph: '▣', title: '', text: this.errorText ? this.errorText : T('dev_no_workspace') })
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
        } else if (this.info === null) {
          LoadOrError({
            loading: this.loading, error: this.errorText, onRetry: () => {
              void this.load();
            }
          })
        } else {
          if (this.errorText) {
            InfoBanner({ text: this.errorText, tone: 'error' })
          }
          this.content()
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.editing) {
        this.editDialog()
      }

      NavDrawerOverlay({
        current: 'pages/ProjectPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
