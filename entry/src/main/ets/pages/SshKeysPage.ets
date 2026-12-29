/**
 * SSH 密钥页（1.2.0，对齐安卓 1.1.17 SshKeysScreen）：Gitee / GitHub 各一把宿主机钥匙
 * （~/.ssh/dsh_<platform>_ed25519，无口令，已有不覆盖），生成 / 复制公钥 / 指纹 / 测试连接 / 打开平台 SSH 设置页。
 * 私钥不出宿主机，这里只显示公钥与指纹。GitHub 没有仓库列表页：页底手填 owner / repo 克隆到宿主 ~/code/<repo>。
 * 数据走宿主独立扩展 dsh-mobile-devtools 0.3.3+ 的 ssh/*、github/clone；没装扩展时降级提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { CloneOutcome, cloneOutcomeOf, DevtoolsApi, devErrText, isDevtoolsMissing } from '../common/Devtools';
import { jBool, jObj, jStr } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { T, TF } from '../common/I18n';
import { InfoBanner, PageHeader, StatusChip } from '../components/Ui';
import { DevtoolsMissing } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

class PlatformDef {
  platform: string = '';
  label: string = '';
  settingsUrl: string = '';

  constructor(platform: string, label: string, settingsUrl: string) {
    this.platform = platform;
    this.label = label;
    this.settingsUrl = settingsUrl;
  }
}

function platforms(): PlatformDef[] {
  return [
    new PlatformDef('gitee', 'Gitee', 'https://gitee.com/profile/sshkeys'),
    new PlatformDef('github', 'GitHub', 'https://github.com/settings/keys')
  ];
}

@Entry
@Component
struct SshKeysPage {
  @State showDrawer: boolean = false;
  @State status: Record<string, Object> | null = null;
  @State busy: string = '';
  @State giteeTest: string = '';
  @State githubTest: string = '';
  @State errorText: string = '';
  @State notInstalled: boolean = false;
  @State ghOwner: string = '';
  @State ghRepo: string = '';
  @State cloneMsg: string = '';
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

  private fail(e: Object): void {
    this.notInstalled = isDevtoolsMissing(e);
    this.errorText = devErrText(e);
  }

  async load(): Promise<void> {
    if (!this.dev) {
      return;
    }
    try {
      this.status = jObj(await this.dev.sshStatus(), 'platforms');
      this.notInstalled = false;
      this.errorText = '';
    } catch (e) {
      this.fail(e as Object);
    }
  }

  async generate(p: string): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    this.busy = 'gen-' + p;
    this.errorText = '';
    try {
      await this.dev.sshGenerate(p);
      this.status = jObj(await this.dev.sshStatus(), 'platforms');
    } catch (e) {
      this.fail(e as Object);
    } finally {
      this.busy = '';
    }
  }

  async test(p: string): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    this.busy = 'test-' + p;
    this.errorText = '';
    try {
      const r: Record<string, Object> = await this.dev.sshTest(p);
      const msg: string = jBool(r, 'authorized') ? T('ssh_authorized') : T('ssh_not_authorized');
      if (p === 'gitee') {
        this.giteeTest = msg;
      } else {
        this.githubTest = msg;
      }
    } catch (e) {
      this.fail(e as Object);
    } finally {
      this.busy = '';
    }
  }

  async cloneGithub(): Promise<void> {
    if (!this.dev || this.busy || !this.ghOwner.trim() || !this.ghRepo.trim()) {
      return;
    }
    this.busy = 'clone-github';
    this.errorText = '';
    this.cloneMsg = '';
    try {
      const r: Record<string, Object> = await this.dev.githubClone(this.ghOwner.trim(), this.ghRepo.trim());
      this.cloneMsg = TF('ssh_cloned_to', jStr(r, 'path'));
    } catch (e) {
      const o: CloneOutcome = cloneOutcomeOf(e as Object, 'https://github.com/settings/keys');
      if (o.kind === 'already') {
        this.cloneMsg = TF('ssh_already_on_host', o.path);
      } else if (o.kind === 'auth') {
        await this.load();
        this.cloneMsg = T('ssh_private_repo');
      } else {
        this.fail(e as Object);
      }
    } finally {
      this.busy = '';
    }
  }

  @Builder
  platformCard(d: PlatformDef) {
    Column() {
      Row() {
        Text('⚿').fontSize(18).fontColor($r('app.color.accent')).width(32)
        Text(d.label).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        StatusChip({
          text: jBool(jObj(this.status, d.platform), 'exists') ? T('ssh_generated') : T('ssh_not_generated'),
          tone: jBool(jObj(this.status, d.platform), 'exists') ? 'ok' : 'neutral'
        })
      }
      .width('100%')
      if (jBool(jObj(this.status, d.platform), 'exists')) {
        if (jStr(jObj(this.status, d.platform), 'fingerprint')) {
          Text(T('ssh_fingerprint') + ' ' + jStr(jObj(this.status, d.platform), 'fingerprint'))
            .fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_tertiary')).width('100%')
            .margin({ top: Space.S })
        }
        Text(jStr(jObj(this.status, d.platform), 'publicKey'))
          .fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary'))
          .copyOption(CopyOptions.LocalDevice).width('100%').margin({ top: Space.XS })
      }
      if ((d.platform === 'gitee' ? this.giteeTest : this.githubTest)) {
        Text(d.platform === 'gitee' ? this.giteeTest : this.githubTest).fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary')).width('100%').margin({ top: Space.S })
      }
      Flex({ wrap: FlexWrap.Wrap }) {
        if (!jBool(jObj(this.status, d.platform), 'exists')) {
          Button(this.busy === 'gen-' + d.platform ? T('working') : T('ssh_generate'))
            .fontSize(FontSize.SECTION)
            .height(30)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ right: Space.S, top: Space.S })
            .onClick(() => {
              void this.generate(d.platform);
            })
        } else {
          Button(T('ssh_copy_key'))
            .fontSize(FontSize.SECTION)
            .height(30)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .margin({ right: Space.S, top: Space.S })
            .onClick(() => {
              copyText(jStr(jObj(this.status, d.platform), 'publicKey'), T('gt_key_copied'));
            })
          Button(this.busy === 'test-' + d.platform ? T('working') : T('ssh_test'))
            .fontSize(FontSize.SECTION)
            .height(30)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .margin({ right: Space.S, top: Space.S })
            .onClick(() => {
              void this.test(d.platform);
            })
        }
        Button(T('ssh_open_settings'))
          .fontSize(FontSize.SECTION)
          .height(30)
          .backgroundColor($r('app.color.field'))
          .fontColor($r('app.color.text_primary'))
          .margin({ top: Space.S })
          .onClick(() => {
            openLinkOrCopy(this.ctx(), jStr(jObj(this.status, d.platform), 'settingsUrl') || d.settingsUrl);
          })
      }
      .width('100%')
      .margin({ top: Space.XS })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_ssh_keys'), subtitle: T('ssh_subtitle'), actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            void this.load();
          }
        })
        if (this.busy) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        Scroll() {
          Column() {
            if (this.notInstalled) {
              DevtoolsMissing({
                onRetry: () => {
                  void this.load();
                }
              })
            } else {
              if (this.errorText) {
                InfoBanner({ text: this.errorText, tone: 'error' })
              }
              Text(T('ssh_intro')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).width('100%')
                .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS, bottom: Space.S })
              ForEach(platforms(), (d: PlatformDef) => {
                this.platformCard(d)
              }, (d: PlatformDef) => d.platform + ':' + JSON.stringify(jObj(this.status, d.platform)) + this.busy +
                this.giteeTest + this.githubTest)
              Column() {
                Text(T('ssh_clone_github')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary')).width('100%')
                Text(T('ssh_clone_github_hint')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
                  .width('100%').margin({ top: Space.XS })
                Row({ space: Space.S }) {
                  TextInput({ text: this.ghOwner, placeholder: 'owner' })
                    .layoutWeight(1)
                    .height(Size.INLINE)
                    .backgroundColor($r('app.color.field'))
                    .borderRadius(Radius.CONTROL)
                    .onChange((v: string) => {
                      this.ghOwner = v;
                    })
                  TextInput({ text: this.ghRepo, placeholder: 'repo' })
                    .layoutWeight(1)
                    .height(Size.INLINE)
                    .backgroundColor($r('app.color.field'))
                    .borderRadius(Radius.CONTROL)
                    .onChange((v: string) => {
                      this.ghRepo = v;
                    })
                }
                .width('100%')
                .margin({ top: Space.S })
                if (this.cloneMsg) {
                  Text(this.cloneMsg).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_primary'))
                    .copyOption(CopyOptions.LocalDevice).width('100%').margin({ top: Space.S })
                }
                Button(this.busy === 'clone-github' ? T('gt_cloning') : T('gt_clone'))
                  .fontSize(FontSize.ROW)
                  .height(Size.INLINE)
                  .enabled(!this.busy && this.ghOwner.trim().length > 0 && this.ghRepo.trim().length > 0)
                  .backgroundColor($r('app.color.accent'))
                  .fontColor($r('app.color.text_on_accent'))
                  .margin({ top: Space.S })
                  .onClick(() => {
                    void this.cloneGithub();
                  })
              }
              .padding(Space.M)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.L })
            }
          }
          .width('100%')
          .padding({ bottom: Space.XXL })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      NavDrawerOverlay({
        current: 'pages/SshKeysPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
