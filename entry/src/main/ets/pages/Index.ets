/**
 * 启动分发页：隐私同意由 AGC 平台标准化托管隐私声明弹窗统一呈现（1.1.4 起移除
 * 自建隐私弹窗，避免首次启动时出现两个隐私弹窗导致审核驳回）；本机存有当前宿主
 * 会话（已配对至少一台，含旧版单宿主迁移）→ 概览（1.1.0 起，对齐安卓）；没有 →
 * 首次先选界面语言（1.2.0），没看过引导进新手引导，否则配对页；系统分享暂存文字待消费时 → 划词页。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { getSetting, listHostSessions, loadHostSession } from '../common/Store';
import {
  SETTING_GUIDE_SEEN, SETTING_LANG_CHOSEN, guideShouldAutoShow, langPickerShouldShow
} from '../common/Onboarding';
import { SETTING_LANG } from '../common/I18n';
import { HostSession } from '../common/Models';
import { T } from '../common/I18n';

/** 与 EntryAbility / ClipHelpPage 的 KEY_PENDING_SHARE_TEXT 一致。 */
const KEY_PENDING_SHARE_TEXT: string = 'dsh_pending_share_text';

@Entry
@Component
struct Index {
  @State hint: string = T('opening');

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    await this.routeOnward();
  }

  private async routeOnward(): Promise<void> {
    const ctx = this.ctx();
    const pending: string | undefined = AppStorage.get<string>(KEY_PENDING_SHARE_TEXT);
    if (pending && pending.trim()) {
      router.replaceUrl({ url: 'pages/ClipHelpPage' });
      return;
    }
    const session: HostSession | null = await loadHostSession(ctx);
    if (session && session.credential) {
      router.replaceUrl({ url: 'pages/HomePage' });
    } else {
      // 首次启动（没有已配对电脑、没看过引导）先进新手引导（与安卓 1.1.4 对齐），看完 / 跳过进配对页
      let seen: string = '';
      let hostCount: number = 0;
      let lang: string = '';
      let chosen: string = '';
      try {
        seen = await getSetting(ctx, SETTING_GUIDE_SEEN, '');
        hostCount = (await listHostSessions(ctx)).length;
        lang = await getSetting(ctx, SETTING_LANG, '');
        chosen = await getSetting(ctx, SETTING_LANG_CHOSEN, '');
      } catch (e) {
        seen = '1';
        chosen = '1';
      }
      // 1.2.0（对齐安卓 1.1.14）：首次启动先选语言（双语页），选完再进新手引导
      if (langPickerShouldShow(hostCount, lang, chosen)) {
        router.replaceUrl({ url: 'pages/LanguagePickerPage' });
        return;
      }
      router.replaceUrl({ url: guideShouldAutoShow(hostCount, seen) ? 'pages/WelcomeGuidePage' : 'pages/PairPage' });
    }
  }

  build() {
    Column() {
      Text(T('dsh_mobile'))
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
      Text(this.hint)
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
