import { UIAbility, Want, AbilityConstant, Configuration } from '@kit.AbilityKit'
import { rpc } from '@kit.IPCKit'
import { window } from '@kit.ArkUI'
import { storageUtils } from '../core/StorageUtils'
import { powerManager } from '../core/PowerManager'
import { LocaleManager, bindLocaleContext, LANG_SYSTEM } from '../common/Locale'
import { initMotionPreference } from '../common/Motion'
import { formProvider } from '@kit.FormKit'
import { statusCardBinding } from '../form/StatusCardData'
import { TunnelControl } from '../core/TunnelControl'
import {
  GoCoreStatus, TunnelSnapshot, TunnelStatusStore, SNAPSHOT_STALE_MS
} from '../core/TunnelStatusStore'

interface TunnelCommand {
  method: string
  command: string
  ip?: string
  name?: string
}

class TunnelParcelable implements rpc.Parcelable {
  marshalling(_dataOut: rpc.MessageSequence): boolean {
    return true
  }

  unmarshalling(_dataIn: rpc.MessageSequence): boolean {
    return true
  }
}

export default class EntryAbility extends UIAbility {
  private windowStageRef: window.WindowStage | null = null
  private commandBusy = false
  private tunnelCallee = (data: rpc.MessageSequence): rpc.Parcelable => {
    try {
      const command = JSON.parse(data.readString()) as TunnelCommand
      this.startTunnelCommand(command)
    } catch (err) {
      const e = err as Error
      console.error(`[EntryAbility] 卡片 RPC 参数无效: ${e.message}`)
    }
    return new TunnelParcelable()
  }

  // 跟随系统语言变化时重新加载页面。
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
    initMotionPreference()
    // 初始化电源与后台管理上下文。
    powerManager.init(this.context)
    try {
      storageUtils.init(this.context)
    } catch (err) {
      console.error('Failed to init storage:', err)
    }
    // 在加载页面前应用已保存的语言。
    bindLocaleContext(this.context)
    LocaleManager.applySaved()
    try {
      this.callee.on('tunnel', this.tunnelCallee)
    } catch (err) {
      console.error('[EntryAbility] 注册卡片 RPC 失败: ' + JSON.stringify(err))
    }
    this.executeTunnelCommand(want)
  }

  onNewWant(want: Want): void {
    this.executeTunnelCommand(want)
  }

  private executeTunnelCommand(want: Want): void {
    if (this.commandBusy || want.parameters === undefined || want.parameters['method'] !== 'tunnel') {
      return
    }
    const command = want.parameters['command']
    if (typeof command !== 'string') {
      return
    }
    const parsed: TunnelCommand = {
      method: 'tunnel',
      command: command,
      ip: typeof want.parameters['ip'] === 'string' ? want.parameters['ip'] as string : '',
      name: typeof want.parameters['name'] === 'string' ? want.parameters['name'] as string : ''
    }
    this.startTunnelCommand(parsed)
  }

  private startTunnelCommand(command: TunnelCommand): void {
    if (this.commandBusy) {
      return
    }
    this.commandBusy = true
    this.runTunnelCommand(command)
      .catch((err: Error) => console.error(`[EntryAbility] 卡片命令 ${command.command} 失败: ${err.message}`))
      .then(() => {
        this.commandBusy = false
      })
  }

  private async runTunnelCommand(command: TunnelCommand): Promise<void> {
    const snapshot: TunnelSnapshot | null = new TunnelStatusStore(this.context.filesDir).read()
    const core: GoCoreStatus | null = snapshot === null ? null : snapshot.core
    const fresh = snapshot !== null && Date.now() - snapshot.updatedAt <= SNAPSHOT_STALE_MS
    const active = fresh && core !== null && (core.state === 'up' || core.state === 'boot'
      || core.state === 'starting' || core.state === 'registered' || core.state === 'reattaching')
    const wanted = storageUtils.getString('wantConnected', '0') === '1'

    if (command.command === 'toggle') {
      storageUtils.setString('wantConnected', active ? '0' : '1')
      storageUtils.flush()
      if (active) {
        await TunnelControl.stop()
      } else {
        await TunnelControl.start()
      }
      return
    }

    if (command.command === 'clear_exit' || command.command === 'set_exit') {
      const ip = command.command === 'clear_exit' ? '' : (command.ip !== undefined ? command.ip : '')
      if (ip !== '' && !TunnelControl.isPlausibleHost(ip)) {
        return
      }
      const name = command.name !== undefined ? command.name : ''
      TunnelControl.setExitNode(ip, ip === '' ? '' : name)
      if (active || wanted) {
        await TunnelControl.start()
      }
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    console.info('EntryAbility onWindowStageCreate')
    this.windowStageRef = windowStage

    // 配置窗口布局。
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

  onDestroy(): void {
    try {
      this.callee.off('tunnel')
    } catch (err) {
      console.warn('[EntryAbility] 注销卡片 RPC 失败: ' + JSON.stringify(err))
    }
  }

  onForeground() {
    console.info('EntryAbility onForeground')
    const store = new TunnelStatusStore(this.context.filesDir)
    for (const formId of store.readFormIds()) {
      formProvider.updateForm(formId, statusCardBinding(this.context.filesDir))
        .catch((err: Error) => console.warn(`[EntryAbility] 刷新卡片失败: ${err.message}`))
    }
  }

  onBackground() {
    console.info('EntryAbility onBackground')
  }
}
