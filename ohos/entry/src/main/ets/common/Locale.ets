// 应用语言: 三档(跟随系统 / 简体中文 / English), 选择落盘, 冷启动生效。
//
import { i18n } from '@kit.LocalizationKit'
import { common, wantAgent } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { storageUtils } from '../core/StorageUtils'

const LANG_KEY = 'appLanguage'
// wantAgent 要指回入口 Ability 才能把应用重新拉起; 与 core/TunnelControl.ts 保持一致。
const ENTRY_BUNDLE = 'com.arkmesh.client'

// accessibilityText)靠它。语言在冷启动时就定死了, 解析结果整个进程内不变,
// 所以不需要响应式跟踪, 每次渲染现算也没成本。
export function textOf(context: common.BaseContext | undefined, value: ResourceStr): string {
  if (typeof value === 'string') {
    return value
  }
  if (context === undefined) {
    return ''
  }
  try {
    // Context 上 —— 类型上没有继承关系, 只能在取用时转一次。
    return (context as common.Context).resourceManager.getStringSync(value as Resource)
  } catch (err) {
    const e = err as BusinessError
    console.warn(`[Locale] 解析资源失败: ${e.code} ${e.message}`)
    return ''
  }
}

// 存的是这三档之一。'default' 交给系统语言, 不锁死应用。
export const LANG_SYSTEM: string = 'default'
export const LANG_ZH: string = 'zh-CN'
export const LANG_EN: string = 'en-US'

export class LocaleManager {
  static applySaved(): void {
    LocaleManager.write(LocaleManager.saved())
  }

  static saved(): string {
    return storageUtils.getString(LANG_KEY, LANG_SYSTEM)
  }

  static setPreference(pref: string): void {
    storageUtils.setString(LANG_KEY, pref)
    LocaleManager.write(pref)
  }

  private static write(pref: string): void {
    try {
      i18n.System.setAppPreferredLanguage(pref)
    } catch (err) {
      const e = err as BusinessError
      console.error(`[Locale] setAppPreferredLanguage(${pref}) 失败: ${e.code} ${e.message}`)
    }
  }

  // 冷重启当前应用。wantAgent 指回 EntryAbility, 由系统重新拉起进程 —— 只有真的换一次
  static restart(context: common.UIAbilityContext): void {
    const info: wantAgent.WantAgentInfo = {
      wants: [{ bundleName: ENTRY_BUNDLE, abilityName: 'EntryAbility' }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    }
    wantAgent.getWantAgent(info)
      .then((agent) => {
        context.restartApp(agent)
      })
      .catch((err: Error) => {
        console.error(`[Locale] 重启失败: ${err.message}`)
      })
  }
}
