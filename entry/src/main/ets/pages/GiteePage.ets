/**
 * Gitee 页（1.2.0，对齐安卓 1.1.15 / 1.1.17 GiteeScreen）：仓库列表（可「克隆到工作区」）→ 点仓库看
 * Pull Requests / Issues / 流水线。令牌在服务器凭据库（连接器页配置），手机不碰；
 * 未连接时提示去「连接器」页。流水线（Gitee Go）无公开 OpenAPI，只给状态占位 + 跳转链接，不编造状态。
 * 克隆到宿主 ~/code/<repo>：已存在提示已有路径；私有仓（AUTH_FAILED）弹公钥 + Gitee SSH 设置页。
 * 数据走宿主独立扩展 dsh-mobile-devtools 的 /gitee/*；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  CloneOutcome, cloneOutcomeOf, devEnc, devList, DevtoolsApi, devErrText, isDevtoolsMissing, RepoRef, repoRef
} from '../common/Devtools';
import { jBool, jNum, jObj, jStr, jStrs } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, StatusChip } from '../components/Ui';
import { DevtoolsMissing, LoadOrError } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const GITEE_SSH_SETTINGS: string = 'https://gitee.com/profile/sshkeys';
const TAB_PULLS: number = 0;
const TAB_ISSUES: number = 1;
const TAB_PIPES: number = 2;
const PULL_STATES: string[] = ['open', 'merged', 'closed', 'all'];
const PULL_LABELS: string[] = ['gt_open', 'gt_merged', 'gt_closed', 'gt_all'];
const ISSUE_STATES: string[] = ['open', 'progressing', 'closed', 'all'];
const ISSUE_LABELS: string[] = ['gt_open', 'gt_progressing', 'gt_closed', 'gt_all'];

/** 用户名字段兼容字符串 / { login | name } 两种。 */
function userOf(o: Record<string, Object>): string {
  const s: string = jStr(o, 'user');
  if (s) {
    return s;
  }
  const u: Record<string, Object> | null = jObj(o, 'user');
  return jStr(u, 'login') || jStr(u, 'name');
}

function urlOf(o: Record<string, Object> | null): string {
  return jStr(o, 'htmlUrl') || jStr(o, 'html_url') || jStr(o, 'url');
}

@Entry
@Component
struct GiteePage {
  @State showDrawer: boolean = false;
  @State loading: boolean = true;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State connected: number = -1;
  @State account: string = '';
  @State repos: Record<string, Object>[] = [];
  @State selected: Record<string, Object> | null = null;
  @State tab: number = TAB_PULLS;
  @State pullState: string = 'open';
  @State issueState: string = 'open';
  @State items: Record<string, Object>[] = [];
  @State pipelines: Record<string, Object> | null = null;
  @State cloning: string = '';
  @State cloneDone: string = '';
  @State authKey: string = '';
  @State authUrl: string = '';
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
    await this.loadRepos();
  }

  private fail(e: Object): void {
    this.notInstalled = isDevtoolsMissing(e);
    this.errorText = devErrText(e);
  }

  async loadRepos(): Promise<void> {
    if (!this.dev) {
      return;
    }
    this.loading = true;
    this.errorText = '';
    try {
      const s: Record<string, Object> = await this.dev.call('GET', 'gitee/status', null);
      this.connected = jBool(s, 'connected') ? 1 : 0;
      this.account = jStr(s, 'account');
      this.repos = this.connected === 1 ? devList(await this.dev.call('GET', 'gitee/repos?perPage=50', null), ['repos']) : [];
      this.notInstalled = false;
    } catch (e) {
      this.fail(e as Object);
    } finally {
      this.loading = false;
    }
  }

  async loadTab(): Promise<void> {
    if (!this.dev || this.selected === null) {
      return;
    }
    const ref: RepoRef = repoRef(this.selected);
    if (!ref.owner || !ref.name) {
      return;
    }
    const q: string = `owner=${devEnc(ref.owner)}&repo=${devEnc(ref.name)}`;
    const which: number = this.tab;
    this.loading = true;
    this.errorText = '';
    try {
      if (which === TAB_PULLS) {
        this.items = devList(await this.dev.call('GET', `gitee/pulls?${q}&state=${this.pullState}&perPage=50`, null), ['pulls']);
      } else if (which === TAB_ISSUES) {
        this.items = devList(await this.dev.call('GET', `gitee/issues?${q}&state=${this.issueState}&perPage=50`, null), ['issues']);
      } else {
        this.pipelines = await this.dev.call('GET', `gitee/pipelines?${q}`, null);
      }
    } catch (e) {
      this.fail(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private openRepo(r: Record<string, Object>): void {
    this.selected = r;
    this.tab = TAB_PULLS;
    this.items = [];
    this.pipelines = null;
    void this.loadTab();
  }

  private setTab(t: number): void {
    this.tab = t;
    this.items = [];
    void this.loadTab();
  }

  async clone(r: Record<string, Object>): Promise<void> {
    if (!this.dev || this.cloning) {
      return;
    }
    const ref: RepoRef = repoRef(r);
    if (!ref.owner || !ref.name) {
      return;
    }
    this.cloning = ref.fullName;
    try {
      const res: Record<string, Object> = await this.dev.giteeClone(ref.owner, ref.name);
      this.cloneDone = jStr(res, 'path') || ('~/code/' + ref.name);
    } catch (e) {
      const o: CloneOutcome = cloneOutcomeOf(e as Object, GITEE_SSH_SETTINGS);
      if (o.kind === 'already') {
        this.cloneDone = o.path || ('~/code/' + ref.name);
      } else if (o.kind === 'auth') {
        this.authKey = o.publicKey;
        this.authUrl = o.settingsUrl;
      } else {
        promptAction.showToast({ message: devErrText(e as Object) });
      }
    } finally {
      this.cloning = '';
    }
  }

  @Builder
  chipRow(values: string[], labels: string[], current: string, onPick: (v: string) => void) {
    Row() {
      ForEach(values, (v: string, i: number) => {
        Text(T(labels[i]))
          .fontSize(FontSize.SECTION)
          .fontColor(current === v ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
          .backgroundColor(current === v ? $r('app.color.accent') : $r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
          .margin({ right: Space.S })
          .onClick(() => {
            onPick(v);
          })
      }, (v: string) => v + (current === v))
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }

  @Builder
  repoCard(r: Record<string, Object>) {
    Column() {
      Row() {
        Column() {
          Text(repoRef(r).fullName).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (jStr(r, 'description')) {
            Text(jStr(r, 'description')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 2 })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (jBool(r, 'private')) {
          StatusChip({ text: T('gt_private'), tone: 'neutral' })
        }
        Text('›').fontSize(22).fontColor($r('app.color.text_tertiary')).margin({ left: Space.S })
      }
      .width('100%')
      Text([
        jStr(r, 'language'),
        (jStr(r, 'defaultBranch') || jStr(r, 'default_branch')) ?
          TF('gt_default_branch', jStr(r, 'defaultBranch') || jStr(r, 'default_branch')) : '',
        '★ ' + jNum(r, 'stars', jNum(r, 'stargazers_count', 0)),
        TF('gt_open_issues', jNum(r, 'openIssues', jNum(r, 'open_issues_count', 0)))
      ].filter((x: string) => x.length > 0).join(' · '))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: Space.S })
      Row() {
        Button(this.cloning === repoRef(r).fullName ? T('gt_cloning') : T('gt_clone'))
          .fontSize(FontSize.SECTION)
          .height(30)
          .enabled(!this.cloning)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            void this.clone(r);
          })
      }
      .width('100%')
      .margin({ top: Space.S })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    .onClick(() => {
      this.openRepo(r);
    })
  }

  @Builder
  itemRow(o: Record<string, Object>) {
    Column() {
      Text(`#${jNum(o, 'number', 0)} ${jStr(o, 'title')}`).fontSize(FontSize.ROW).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Text([
        jStr(o, 'state'), userOf(o),
        this.tab === TAB_PULLS ? [jStr(o, 'head'), jStr(o, 'base')].filter((x: string) => x.length > 0).join(' → ') :
          jStrs(o, 'labels').join(', '),
        jBool(o, 'draft') ? T('gt_draft') : ''
      ].filter((x: string) => x.length > 0).join(' · '))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 4 })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.ROW)
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    .onClick(() => {
      if (urlOf(o)) {
        openLinkOrCopy(this.ctx(), urlOf(o));
      }
    })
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
      this.setTab(idx);
    })
  }

  @Builder
  repoDetail() {
    Row() {
      Text('‹ ' + T('gt_back_repos')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
        .onClick(() => {
          this.selected = null;
          this.errorText = '';
        })
      Blank()
      if (urlOf(this.selected)) {
        Text(T('gt_open_web')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => {
            openLinkOrCopy(this.ctx(), urlOf(this.selected));
          })
      }
    }
    .width('100%')
    .padding({ left: Space.S, right: Space.S })
    Row() {
      this.tabChip(TAB_PULLS, 'Pull Requests')
      this.tabChip(TAB_ISSUES, 'Issues')
      this.tabChip(TAB_PIPES, T('gt_pipelines'))
    }
    .width('100%')
    .padding({ left: Space.S })
    if (this.errorText) {
      InfoBanner({ text: this.errorText, tone: 'error' })
    }
    if (this.tab === TAB_PULLS) {
      this.chipRow(PULL_STATES, PULL_LABELS, this.pullState, (v: string) => {
        this.pullState = v;
        void this.loadTab();
      })
    } else if (this.tab === TAB_ISSUES) {
      this.chipRow(ISSUE_STATES, ISSUE_LABELS, this.issueState, (v: string) => {
        this.issueState = v;
        void this.loadTab();
      })
    }
    if (this.tab === TAB_PIPES) {
      Column() {
        InfoBanner({ text: T('gt_pipes_note'), tone: 'info' })
        Button(T('gt_pipes_open'))
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.M })
          .onClick(() => {
            openLinkOrCopy(this.ctx(), jStr(this.pipelines, 'url') || urlOf(this.selected));
          })
        if (jStr(this.pipelines, 'note')) {
          Text(jStr(this.pipelines, 'note')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
            .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
        }
        if (jStr(this.pipelines, 'url')) {
          Text(jStr(this.pipelines, 'url')).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_tertiary')).width('100%').padding({ left: Space.PAGE, right: Space.PAGE, top: 4 })
        }
      }
      .width('100%')
    } else if (this.items.length === 0 && !this.loading) {
      EmptyState({ glyph: '∅', title: '', text: this.tab === TAB_PULLS ? T('gt_no_pulls') : T('gt_no_issues') })
    } else {
      List() {
        ForEach(this.items, (o: Record<string, Object>) => {
          ListItem() {
            this.itemRow(o)
          }
        }, (o: Record<string, Object>, i: number) => this.tab + ':' + i + ':' + jNum(o, 'number', 0) + ':' + jStr(o, 'title'))
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  modal(title: string, body: string, mono: boolean, primary: string, onPrimary: () => void, secondary: string,
    onSecondary: () => void) {
    Column() {
      Column() {
        Text(title).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          .width('100%')
        Text(body)
          .fontSize(mono ? FontSize.SECTION : FontSize.ROW)
          .fontFamily(mono ? MONO_FONT : 'HarmonyOS Sans')
          .fontColor($r('app.color.text_primary'))
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
          .margin({ top: Space.M })
        Row({ space: Space.S }) {
          Blank()
          if (secondary) {
            Button(secondary)
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.field'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => {
                onSecondary();
              })
          }
          Button(primary)
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              onPrimary();
            })
        }
        .width('100%')
        .margin({ top: Space.M })
        Text(T('close')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
          .onClick(() => {
            this.cloneDone = '';
            this.authKey = '';
          })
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
          title: 'Gitee',
          subtitle: this.selected !== null ? repoRef(this.selected).fullName :
            (this.connected === 1 ? T('connected_2') + this.account : T('gt_subtitle')),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.selected === null) {
              void this.loadRepos();
            } else {
              void this.loadTab();
            }
          }
        })
        if (this.loading) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        if (this.notInstalled) {
          Scroll() {
            DevtoolsMissing({
              onRetry: () => {
                void this.loadRepos();
              }
            })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
        } else if (this.connected === 0) {
          EmptyState({ glyph: '⑂', title: T('gt_not_connected_title'), text: T('gt_not_connected') })
          Button(T('gt_go_connectors'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              router.pushUrl({ url: 'pages/ConnectorsPage' });
            })
        } else if (this.connected === -1) {
          LoadOrError({
            loading: this.loading, error: this.errorText, onRetry: () => {
              void this.loadRepos();
            }
          })
        } else if (this.selected === null) {
          if (this.errorText) {
            InfoBanner({ text: this.errorText, tone: 'error' })
          }
          if (this.repos.length === 0 && !this.loading && !this.errorText) {
            EmptyState({ glyph: '⑂', title: '', text: T('gt_no_repos') })
          }
          List() {
            ForEach(this.repos, (r: Record<string, Object>) => {
              ListItem() {
                this.repoCard(r)
              }
            }, (r: Record<string, Object>, i: number) => i + ':' + repoRef(r).fullName + ':' + (this.cloning === repoRef(r).fullName))
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .padding({ bottom: Space.L })
        } else {
          this.repoDetail()
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.cloneDone) {
        this.modal(T('gt_on_host'), TF('gt_clone_done', this.cloneDone), false, T('gt_copy_path'), () => {
          copyText(this.cloneDone, T('build_path_copied'));
        }, T('gt_go_workspaces'), () => {
          this.cloneDone = '';
          router.pushUrl({ url: 'pages/WorkspacesPage' });
        })
      }
      if (this.authKey) {
        this.modal(T('gt_need_key'), T('gt_need_key_text') + '\n\n' + this.authKey, true, T('gt_copy_key'), () => {
          copyText(this.authKey, T('gt_key_copied'));
        }, T('gt_open_ssh'), () => {
          openLinkOrCopy(this.ctx(), this.authUrl || GITEE_SSH_SETTINGS);
        })
      }

      NavDrawerOverlay({
        current: 'pages/GiteePage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
