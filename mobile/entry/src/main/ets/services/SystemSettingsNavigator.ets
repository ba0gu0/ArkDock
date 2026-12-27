import { common, Want } from '@kit.AbilityKit';

export interface SettingsJumpResult {
  ok: boolean;
  message: string;
}

async function tryStartSettingsUri(ctx: common.UIAbilityContext, uri: string): Promise<boolean> {
  try {
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri
    };
    await ctx.startAbility(want);
    return true;
  } catch (err) {
    console.warn(`startAbility settings uri=${uri} failed: ${String(err)}`);
    return false;
  }
}

export async function openSystemAboutPage(): Promise<SettingsJumpResult> {
  const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
  if (!ctx) {
    return { ok: false, message: '应用上下文未就绪，请手动打开系统设置 -> 关于本机' };
  }
  const candidates: Array<string> = [
    'about_device',
    'device_info',
    'system_info',
    ''
  ];
  for (let i = 0; i < candidates.length; i++) {
    const ok = await tryStartSettingsUri(ctx, candidates[i]);
    if (ok) {
      return {
        ok: true,
        message: i < 3
          ? '已跳转系统信息页，连点「软件版本」7 次即可开启开发者模式'
          : '已打开系统设置，请进入「关于本机」连点软件版本 7 次'
      };
    }
  }
  return { ok: false, message: '无法拉起系统设置，请手动前往「设置 -> 关于本机」' };
}

export async function openDeveloperOptionsPage(): Promise<SettingsJumpResult> {
  const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
  if (!ctx) {
    return { ok: false, message: '应用上下文未就绪，请手动打开系统设置 -> 开发者选项' };
  }
  const candidates: Array<string> = [
    'developer_options_settings',
    'developer_options',
    'system_and_updates',
    ''
  ];
  for (let i = 0; i < candidates.length; i++) {
    const ok = await tryStartSettingsUri(ctx, candidates[i]);
    if (ok) {
      return {
        ok: true,
        message: i < 2
          ? '已直达开发者选项，请开启「无线调试」后返回方舟坞'
          : '已打开系统设置，请进入「系统和更新 -> 开发者选项」开启无线调试'
      };
    }
  }
  return { ok: false, message: '无法拉起系统设置，请手动前往「开发者选项 -> 无线调试」' };
}
