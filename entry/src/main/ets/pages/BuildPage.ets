/**
 * 远端构建页（1.2.0，对齐安卓 1.1.15 / 1.1.16 BuildScreen）：在宿主上触发构建（kind 只认白名单
 * auto / android / harmony / maven / node）、每 2 秒轮询状态与日志、看结构检查与产物、把产物下载到手机。
 * 进页拉最近一次构建：扩展回 status:idle 当没记录；旧扩展无 jobId 回 400「需要 jobId」也当没记录，不报错。
 * 产物下载走现有文件口径：readFile 读宿主文件 → 系统保存面板选位置写入。
 * 数据走宿主独立扩展 dsh-mobile-devtools（build/run、build/status）；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { picker } from '@kit.CoreFileKit';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, FileBytes, WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import {
  BuildCheck, buildChecks, buildKindOf, BUILD_KINDS, devIsTerminal, devList, devStatusView, DevtoolsApi, devErrText,
  formatDurationMs, isDevtoolsMissing, isNoJobError, joinParts, pickWorkspaceId, resolveArtifactPath, workspacePathOf, wsTitleOf
} from '../common/Devtools';
import { jNum, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { baseName, copyText, formatSize } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';
import { DevtoolsMissing, LogBox, WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const NO_EXIT: number = -99999;
const MAX_POLLS: number = 900;

@Entry
@Component
struct BuildPage {
  @State showDrawer: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  @State kind: string = 'auto';
  @State jobId: string = '';
  @State status: Record<string, Object> | null = null;
  @State loadingStatus: boolean = false;
  @State starting: boolean = false;
  @State errorText: string = '';
  @State notInstalled: boolean = false;
  @State startedAt: number = 0;
  @State now: number = Date.now();
  @State downloading: string = '';
  private client: ApiClient | null = null;
  private dev: DevtoolsApi | null = null;
  private pollTimer: number = -1;
  private clockTimer: number = -1;
  private polls: number = 0;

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
    try {
      this.workspaces = await this.client.getWorkspaces(false);
      this.wsId = pickWorkspaceId(this.workspaces, cur ? cur.workspaceId : '');
    } catch (e) {
      this.errorText = devErrText(e as Object);
    }
    await this.loadLatest();
  }

  aboutToDisappear(): void {
    this.stopTimers();
  }

  private stopTimers(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
  }

  private statusText(): string {
    return jStr(this.status, 'status');
  }

  private running(): boolean {
    if (this.starting) {
      return true;
    }
    const s: string = this.statusText().trim().toLowerCase();
    if (this.jobId && this.status !== null && !devIsTerminal(s)) {
      return true;
    }
    return ['running', 'building', 'queued', 'pending'].indexOf(s) >= 0;
  }

  private async fetchStatus(job: string): Promise<Record<string, Object>> {
    if (!this.dev) {
      throw new ApiError(0, 'network', T('network_unreachable'));
    }
    const extra: Array<[string, string]> = [];
    if (job) {
      extra.push(['jobId', job]);
    }
    return await this.dev.getWs('build/status', this.wsId, extra);
  }

  /** 进页 / 切工作区：拉最近一次构建状态（idle / 404 / 旧扩展 400 都当没有记录）。 */
  async loadLatest(): Promise<void> {
    if (!this.wsId) {
      return;
    }
    this.stopTimers();
    this.jobId = '';
    this.status = null;
    this.errorText = '';
    this.notInstalled = false;
    this.loadingStatus = true;
    try {
      const s: Record<string, Object> = await this.fetchStatus('');
      if (jStr(s, 'status') !== 'idle') {
        this.status = s;
        this.jobId = jStr(s, 'jobId') || jStr(s, 'id');
        if (this.running()) {
          this.startPolling();
        }
      }
    } catch (e) {
      if (isDevtoolsMissing(e as Object)) {
        this.notInstalled = true;
      } else if (!(e instanceof ApiError && (e as ApiError).httpStatus === 404) && !isNoJobError(e as Object)) {
        this.errorText = devErrText(e as Object);
      }
    } finally {
      this.loadingStatus = false;
    }
  }

  private startPolling(): void {
    this.stopTimers();
    this.polls = 0;
    this.pollTimer = setInterval(() => {
      void this.pollOnce();
    }, 2000);
    this.clockTimer = setInterval(() => {
      this.now = Date.now();
    }, 1000);
  }

  async pollOnce(): Promise<void> {
    if (!this.jobId || devIsTerminal(this.statusText()) || this.polls >= MAX_POLLS) {
      this.stopTimers();
      return;
    }
    this.polls++;
    try {
      this.status = await this.fetchStatus(this.jobId);
      this.errorText = '';
      if (devIsTerminal(this.statusText())) {
        this.stopTimers();
      }
    } catch (e) {
      if (isDevtoolsMissing(e as Object)) {
        this.notInstalled = true;
        this.stopTimers();
      } else {
        this.errorText = devErrText(e as Object);
      }
    }
  }

  async startBuild(): Promise<void> {
    if (!this.dev || this.running() || !this.wsId) {
      return;
    }
    this.starting = true;
    this.errorText = '';
    this.notInstalled = false;
    try {
      const body: Record<string, Object> = {};
      const k: string = buildKindOf(this.kind);
      if (k) {
        body['kind'] = k;
      }
      const r: Record<string, Object> = await this.dev.postWs('build/run', this.wsId, body);
      const job: string = jStr(r, 'jobId') || jStr(r, 'id');
      if (!job) {
        // 宿主没回 jobId：可能同步跑完直接回了状态，整包当状态显示
        this.status = r;
        this.jobId = '';
      } else {
        this.jobId = job;
        this.startedAt = Date.now();
        this.now = Date.now();
        const st: Record<string, Object> = { 'status': 'running', 'jobId': job, 'log': jStr(r, 'log') };
        this.status = st;
        promptAction.showToast({ message: T('build_started') });
        this.startPolling();
      }
    } catch (e) {
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.errorText = devErrText(e as Object);
    } finally {
      this.starting = false;
    }
  }

  async download(path: string): Promise<void> {
    if (!this.client || this.downloading) {
      return;
    }
    const abs: string = resolveArtifactPath(path, workspacePathOf(this.workspaces, this.wsId));
    if (!abs) {
      promptAction.showToast({ message: TF('build_relative_path', path) });
      return;
    }
    const name: string = baseName(abs) || 'artifact';
    this.downloading = path;
    try {
      const f: FileBytes = await this.client.readFile(abs, '', 256 * 1024 * 1024);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [name];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.ctx());
      const uris: string[] = await documentPicker.save(options);
      if (!uris || uris.length === 0) {
        promptAction.showToast({ message: T('cancelled') });
        return;
      }
      const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, f.bytes.buffer.slice(f.bytes.byteOffset, f.bytes.byteOffset + f.bytes.byteLength) as ArrayBuffer);
      } finally {
        fs.closeSync(file);
      }
      promptAction.showToast({
        message: f.truncated ? TF('build_saved_truncated', name, formatSize(f.bytes.length)) :
          TF('build_saved', name, formatSize(f.bytes.length))
      });
    } catch (e) {
      promptAction.showToast({ message: TF('build_download_failed', devErrText(e as Object)) });
    } finally {
      this.downloading = '';
    }
  }

  @Builder
  checkRow(c: BuildCheck) {
    Row() {
      Text(c.result === 'ok' ? '✓' : (c.result === 'bad' ? '✕' : 'i'))
        .fontSize(FontSize.ROW)
        .fontColor(c.result === 'ok' ? $r('app.color.success') : (c.result === 'bad' ? $r('app.color.danger') :
          $r('app.color.text_secondary')))
        .width(24)
      Column() {
        Text(c.name).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_primary')).maxLines(2)
        if (c.detail) {
          Text(c.detail).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary')).maxLines(3).margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: Space.XS, bottom: Space.XS })
  }

  @Builder
  artifactRow(a: Record<string, Object>) {
    Row() {
      Column() {
        Text(baseName(jStr(a, 'path') || jStr(a, 'name'))).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(joinParts([jStr(a, 'path') || jStr(a, 'name'), jNum(a, 'size', -1) >= 0 ? formatSize(jNum(a, 'size', 0)) : '']))
          .fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_tertiary')).maxLines(2)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(T('copy')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).padding(Space.XS)
        .onClick(() => {
          copyText(jStr(a, 'path') || jStr(a, 'name'), T('build_path_copied'));
        })
      if (this.downloading === (jStr(a, 'path') || jStr(a, 'name'))) {
        LoadingProgress().width(20).height(20)
      } else {
        Text(T('build_download')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).padding(Space.XS)
          .opacity(this.downloading ? 0.4 : 1)
          .onClick(() => {
            void this.download(jStr(a, 'path') || jStr(a, 'name'));
          })
      }
    }
    .width('100%')
    .padding({ top: Space.S, bottom: Space.S })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_build'), subtitle: wsTitleOf(this.workspaces, this.wsId, T('dev_via_devtools')),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.jobId && this.running()) {
              void this.pollOnce();
            } else {
              void this.loadLatest();
            }
          }
        })
        if (this.running() || this.loadingStatus) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        WsChips({
          items: this.workspaces, selected: this.wsId, locked: this.running(), onPick: (id: string) => {
            this.wsId = id;
            void this.loadLatest();
          }
        })
        if (!this.wsId) {
          EmptyState({ glyph: '⚒', title: '', text: this.errorText ? this.errorText : T('dev_no_workspace') })
        } else if (this.notInstalled) {
          Scroll() {
            DevtoolsMissing({
              onRetry: () => {
                void this.loadLatest();
              }
            })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
        } else {
          Scroll() {
            Column() {
            Column() {
              Text(T('build_kind')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
              Row() {
                ForEach(BUILD_KINDS, (k: string) => {
                  Text(k)
                    .fontSize(FontSize.SECTION)
                    .fontFamily(MONO_FONT)
                    .fontColor(this.kind === k ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                    .backgroundColor(this.kind === k ? $r('app.color.accent') : $r('app.color.field'))
                    .borderRadius(Radius.CHIP)
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .margin({ right: Space.S, top: Space.XS })
                    .opacity(this.running() && this.kind !== k ? 0.5 : 1)
                    .onClick(() => {
                      if (!this.running()) {
                        this.kind = k;
                      }
                    })
                }, (k: string) => k + (this.kind === k))
              }
              .width('100%')
              Row({ space: Space.S }) {
                Button(this.running() ? T('build_building') : T('build_start'))
                  .fontSize(FontSize.ROW)
                  .height(Size.INLINE)
                  .enabled(!this.running())
                  .backgroundColor($r('app.color.accent'))
                  .fontColor($r('app.color.text_on_accent'))
                  .onClick(() => {
                    void this.startBuild();
                  })
                if (this.status !== null && this.statusText()) {
                  StatusChip({ text: devStatusView(this.statusText()).label, tone: devStatusView(this.statusText()).tone })
                }
                if (jNum(this.status, 'exitCode', NO_EXIT) !== NO_EXIT) {
                  StatusChip({ text: TF('dev_exit_code', jNum(this.status, 'exitCode', 0)),
                    tone: jNum(this.status, 'exitCode', 0) === 0 ? 'ok' : 'bad' })
                }
                if (this.running() && this.startedAt > 0) {
                  Text(formatDurationMs(this.now - this.startedAt)).fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.text_secondary'))
                }
              }
              .width('100%')
              .margin({ top: Space.M })
              if (this.jobId) {
                Text(TF('build_job', this.jobId)).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT)
                  .fontColor($r('app.color.text_tertiary')).width('100%').margin({ top: Space.XS })
              }
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
            if (this.errorText) {
              InfoBanner({ text: this.errorText, tone: 'error' })
            }
            if (this.status === null && !this.loadingStatus && !this.errorText) {
              EmptyState({ glyph: '⚒', title: '', text: T('build_none') })
            }
            if (this.status !== null) {
              SectionTitle({ text: T('build_log') })
              Column() {
                LogBox({ log: jStr(this.status, 'log') || jStr(this.status, 'output'), maxH: 420 })
              }
              .padding({ left: Space.PAGE, right: Space.PAGE })
              if (buildChecks(this.status).length > 0) {
                SectionTitle({ text: TF('build_checks', buildChecks(this.status).length) })
                Column() {
                  ForEach(buildChecks(this.status), (c: BuildCheck) => {
                    this.checkRow(c)
                  }, (c: BuildCheck, i: number) => 'check-' + i + '-' + c.name + c.result)
                }
                .padding({ left: Space.PAGE, right: Space.PAGE })
              }
              SectionTitle({ text: TF('build_artifacts', devList(this.status, ['artifacts', 'outputs', 'files']).length) })
              if (devList(this.status, ['artifacts', 'outputs', 'files']).length === 0) {
                Text(this.running() ? T('build_no_artifacts_yet') : T('build_no_artifacts'))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
                  .padding({ left: Space.PAGE, right: Space.PAGE })
              }
              Column() {
                ForEach(devList(this.status, ['artifacts', 'outputs', 'files']), (a: Record<string, Object>) => {
                  this.artifactRow(a)
                }, (a: Record<string, Object>, i: number) => 'art-' + i + '-' + jStr(a, 'path') + '-' + this.downloading)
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
        current: 'pages/BuildPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
