/**
 * 首启语言选择（1.2.0，对齐安卓 1.1.14 LanguagePickerScreen）：没有已配对的电脑且从没选过语言时，
 * 在新手引导之前显示。页面本身双语呈现（两种语言同时显示，与当前界面语言无关），默认高亮跟随系统语言的选项；
 * 选定后持久化（saveLanguage：覆盖资源管理器 + 应用偏好语言），之后可在 设置 → 语言 里切换。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { saveLanguage } from '../common/Theme';
import { isEnglish, LANG_EN, LANG_SYSTEM, LANG_ZH, T } from '../common/I18n';
import { getSetting, listHostSessions, putSetting } from '../common/Store';
import { guideShouldAutoShow, SETTING_GUIDE_SEEN, SETTING_LANG_CHOSEN } from '../common/Onboarding';
import { FontSize, Radius, Space } from '../common/Design';

@Entry
@Component
struct LanguagePickerPage {
  @State systemEn: boolean = false;
  @State busy: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    // 设置里还没存语言 = 跟随系统，此时 isEnglish() 就是系统语言是否英文
    this.systemEn = isEnglish();
  }

  async pick(lang: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const ctx = this.ctx();
    try {
      await saveLanguage(ctx, lang);
      await putSetting(ctx, SETTING_LANG_CHOSEN, '1');
    } catch (e) {
      // 存不进也继续往下走，下次启动会再问
    }
    let seen: string = '1';
    let hosts: number = 0;
    try {
      seen = await getSetting(ctx, SETTING_GUIDE_SEEN, '');
      hosts = (await listHostSessions(ctx)).length;
    } catch (e) {
      seen = '1';
    }
    router.replaceUrl({ url: guideShouldAutoShow(hosts, seen) ? 'pages/WelcomeGuidePage' : 'pages/PairPage' });
  }

  @Builder
  option(title: string, subtitle: string, highlighted: boolean, lang: string) {
    Row() {
      Column() {
        Text(title)
          .fontSize(FontSize.H3)
          .fontWeight(FontWeight.Medium)
          .fontColor(highlighted ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
        Text(subtitle)
          .fontSize(FontSize.COMPACT)
          .fontColor(highlighted ? $r('app.color.text_on_accent') : $r('app.color.text_secondary'))
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (highlighted) {
        Text('✓').fontSize(FontSize.H2).fontColor($r('app.color.text_on_accent'))
      }
    }
    .width('100%')
    .height(64)
    .padding({ left: Space.L, right: Space.L })
    .borderRadius(Radius.ROW)
    .backgroundColor(highlighted ? $r('app.color.accent') : $r('app.color.surface_raised'))
    .border({ width: highlighted ? 0 : 1, color: $r('app.color.card_border') })
    .opacity(this.busy ? 0.6 : 1)
    .margin({ bottom: Space.M })
    .onClick(() => {
      void this.pick(lang);
    })
  }

  build() {
    Column() {
      Text(T('lp_glyph'))
        .fontSize(26)
        .fontColor($r('app.color.text_on_accent'))
        .width(64)
        .height(64)
        .textAlign(TextAlign.Center)
        .borderRadius(20)
        .backgroundColor($r('app.color.accent'))
      Text(T('lp_title_zh'))
        .fontSize(FontSize.H1 + 2)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: Space.XL })
      Text(T('lp_title_en'))
        .fontSize(FontSize.H3)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: Space.XS })
      Text(T('lp_hint'))
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .margin({ top: Space.M, bottom: Space.XXL })
      this.option(T('lp_zh'), T('lp_zh_sub'), !this.systemEn, LANG_ZH)
      this.option('English', T('lp_en_sub'), this.systemEn, LANG_EN)
      Text(T('lp_follow_system'))
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.accent'))
        .padding(Space.M)
        .margin({ top: Space.S })
        .onClick(() => {
          void this.pick(LANG_SYSTEM);
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ left: Space.XXL, right: Space.XXL })
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
