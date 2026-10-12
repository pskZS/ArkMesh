import { UIAbility, Want, AbilityConstant, Configuration } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { storageUtils } from '../core/StorageUtils'
import { powerManager } from '../core/PowerManager'
import { LocaleManager, bindLocaleContext, LANG_SYSTEM } from '../common/Locale'

export default class EntryAbility extends UIAbility {
  private windowStageRef: window.WindowStage | null = null

  onConfigurationUpdate(newConfig: Configuration): void {
    if (LocaleManager.saved() !== LANG_SYSTEM) {
      return
    }
    console.info('[EntryAbility] 系统配置变化, 重取语言: ' + newConfig.language)
    LocaleManager.applySaved()
    const stage = this.windowStageRef
    if (stage !== null) {
      stage.loadContent('pages/Index', (err) => {
        if (err.code) {
          console.error('Failed to reload content after language change: ' + JSON.stringify(err))
        }
      })
    }
  }
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam) {
    console.info('EntryAbility onCreate')
    powerManager.init(this.context)
    try {
      storageUtils.init(this.context)
    } catch (err) {
      console.error('Failed to init storage:', err)
    }
    bindLocaleContext(this.context)
    LocaleManager.applySaved()
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    console.info('EntryAbility onWindowStageCreate')
    this.windowStageRef = windowStage

    try {
      const mainWindow = windowStage.getMainWindowSync()
      if (mainWindow) {
        mainWindow.setWindowLayoutFullScreen(false)
      }
    } catch (err) {
      console.error('Failed to configure window:', err)
    }

    windowStage.loadContent('pages/Index', (err, data) => {
      if (err.code) {
        console.error('Failed to load content:', JSON.stringify(err))
        return
      }
      console.info('Content loaded successfully')
    })
  }

  onWindowStageDestroy() {
    console.info('EntryAbility onWindowStageDestroy')
  }

  onForeground() {
    console.info('EntryAbility onForeground')
  }

  onBackground() {
    console.info('EntryAbility onBackground')
  }
}
