/**
 * 隐私政策链接与历史同意状态记录（1.1.4 起不再弹出自建隐私弹窗）。
 *
 * 首次启动的隐私同意由 AGC 平台标准化托管隐私声明服务统一呈现，避免与
 * 应用内自建弹窗叠加出现两个隐私弹窗（1.1.2 上架审核驳回项）。完整政策见
 * docs/privacy-policy.md（中英，与安卓共用口径），关于页保留查看入口。
 */
import common from '@ohos.app.ability.common';
import { getSetting, putSetting } from './Store';

export const PRIVACY_POLICY_VERSION: string = '2026-12-23';
export const PRIVACY_POLICY_URL: string =
  'https://github.com/qdmz/dsh-harmony-app/blob/main/docs/privacy-policy.md';

const SETTING_PRIVACY_CONSENT: string = 'privacy_consent';

export async function hasPrivacyConsent(context: common.Context): Promise<boolean> {
  const v: string = await getSetting(context, SETTING_PRIVACY_CONSENT, '');
  return v.startsWith(PRIVACY_POLICY_VERSION + ':');
}

export async function recordPrivacyConsent(context: common.Context): Promise<void> {
  await putSetting(context, SETTING_PRIVACY_CONSENT,
    PRIVACY_POLICY_VERSION + ':' + String(Date.now()));
}
