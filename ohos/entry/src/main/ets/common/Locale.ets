// 应用语言: 三档(跟随系统 / 简体中文 / English), 选择落盘, 切换即时生效。
import { i18n } from '@kit.LocalizationKit'
import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { storageUtils } from '../core/StorageUtils'

const LANG_KEY = 'appLanguage'

// 存的是这三档之一。'default' 交给系统语言, 不锁死应用。
export const LANG_SYSTEM: string = 'default'
export const LANG_ZH: string = 'zh-CN'
export const LANG_EN: string = 'en-US'

// 将资源解析为当前语言的字符串。
export function textOf(context: common.BaseContext | undefined, value: ResourceStr): string {
  if (typeof value === 'string') {
    return value
  }
  if (context === undefined) {
    return ''
  }
  try {
    const rm = (context as common.Context).resourceManager
    const res = value as Resource
    const params: Array<string | number> | undefined = res.params
    if (params === undefined || params.length === 0) {
      return rm.getStringSync(res.id)
    }
    if (params.length === 1) {
      return rm.getStringSync(res.id, params[0])
    }
    if (params.length === 2) {
      return rm.getStringSync(res.id, params[0], params[1])
    }
    return rm.getStringSync(res.id, params[0], params[1], params[2])
  } catch (err) {
    const e = err as BusinessError
    console.warn(`[Locale] 解析资源失败: ${e.code} ${e.message}`)
    return ''
  }
}

// 应用级资源上下文。
let appContext: common.Context | undefined = undefined

export function bindLocaleContext(context: common.Context): void {
  appContext = context
}

export function tr(value: ResourceStr): string {
  return textOf(appContext, value)
}

export class LocaleManager {
  // 在页面加载前应用已保存的语言。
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
      // 跟随系统时使用当前系统语言。
      const target: string = pref === LANG_SYSTEM ? i18n.System.getSystemLanguage() : pref
      i18n.System.setAppPreferredLanguage(target)
    } catch (err) {
      const e = err as BusinessError
      console.error(`[Locale] setAppPreferredLanguage(${pref}) 失败: ${e.code} ${e.message}`)
    }
  }
}
