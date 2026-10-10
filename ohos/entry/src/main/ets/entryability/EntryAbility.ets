import { UIAbility, Want, AbilityConstant } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { storageUtils } from '../core/StorageUtils'
import { powerManager } from '../core/PowerManager'
import { LocaleManager, bindLocaleContext } from '../common/Locale'

export default class EntryAbility extends UIAbility {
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
