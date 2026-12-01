import { storageUtils } from '../core/StorageUtils'
import { arkmeshNative } from '../core/ArkMeshNative'
import { TunnelControl } from '../core/TunnelControl'
import { TunnelStatusStore, TunnelSnapshot } from '../core/TunnelStatusStore'
import { bundleManager, common, Want } from '@kit.AbilityKit'
import { updateManager } from '@kit.AppGalleryKit'
import { LocaleManager, LANG_SYSTEM, LANG_ZH, LANG_EN, tr } from '../common/Locale'
import { vpnExtension } from '@kit.NetworkKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { promptAction } from '@kit.ArkUI'
import {
  Card,
  SectionHead,
  ActionButton,
  FormField,
  KeyValueRow,
  DiagSection,
  InlineAction,
  ButtonVariant,
  hasDiag
} from '../common/Components'
import { Palette, Type, Space, Radius, Size, Icon, Tone } from '../common/Theme'
import { copyText } from '../common/Clipboard'
import {
  setSubPageOpen, requestHomeTab, clearFocusIntent,
  DIAG_FOCUS_KEY, CONNECTION_FOCUS_KEY, ADVISOR_FOCUS_KEY
} from '../common/UiBus'
import { AdvisorView } from './AdvisorView'

// 设置页。
const VERSION_FALLBACK = '0.9.3'
const UPDATE_CHECK_TIMEOUT_MS: number = 10000

@Component
export struct SettingsView {
  @State serverUrl: string = ''
  @State authKey: string = ''
  @State machineName: string = ''
  @State versionName: string = ''
  @State updateChecking: boolean = false
  // 当前界面语言。
  @State langPref: string = LANG_SYSTEM
  @State profileMode: string = 'intranet'

  // 三个探针的原始输出。
  @State coreResult: string = ''
  @State netResult: string = ''
  @State ifResult: string = ''
  @State controlResult: string = ''
  @State diagStage: string = ''
  @State diagBusy: boolean = false
  // 诊断时间与过期状态。
  @State diagAtMs: number = 0
  @State diagRunText: string = ''
  @State diagIsStale: boolean = false
  private diagAgeSec: number = 0
  private diagClockId: number = -1
  private probeSuppressed: boolean = false

  @Prop @Watch('onTabVisible') tabVisible: boolean = false
  @State dnsProbeName: string = ''
  @State dnsProbeResult: string = ''
  @State dnsProbePending: boolean = false

  // 高级诊断展开意图。
  @StorageProp('arkmeshDiagFocus') @Watch('onDiagFocus') diagFocus: number = 0
  // 概览页点"去设置"时, 直接落在连接配置页而不是设置首页。
  @StorageProp('arkmeshConnFocus') @Watch('onConnFocus') connFocus: number = 0
  @StorageProp('arkmeshAdvisorFocus') @Watch('onAdvisorFocus') advisorFocus: number = 0
  @StorageProp('arkmeshHomeReturn') homeReturn: number = 0

  private savedServerUrl: string = ''
  private savedAuthKey: string = ''
  private savedMachineName: string = ''
  private store: TunnelStatusStore | null = null
  private probeSeq: number = 0
  private probeTimerId: number = -1

  aboutToAppear() {
    this.loadSettings()
    this.langPref = LocaleManager.saved()
    this.profileMode = storageUtils.getString('profileMode', 'intranet')
    const latestFocus = Math.max(this.diagFocus, this.connFocus, this.advisorFocus)
    if (latestFocus > 0 && latestFocus === this.diagFocus) {
      this.onDiagFocus()
    } else if (latestFocus > 0 && latestFocus === this.connFocus) {
      this.onConnFocus()
    } else if (latestFocus > 0) {
      this.onAdvisorFocus()
    }
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
      this.versionName = info.versionName
    } catch (err) {
      const e = err as BusinessError
      console.warn('[Settings] 读版本号失败: ' + e.message)
    }
  }

  aboutToDisappear() {
    this.stopProbePoll()
    this.stopDiagClock()
  }

  // 页面可见时同步自动探针结果。
  onTabVisible() {
    this.syncSubPageOpen()
    if (this.tabVisible && !this.dnsProbePending) {
      this.loadLatestProbe()
    }
  }

  // 二级页打开时禁用主页面的左右划切 Tab。
  private syncSubPageOpen(): void {
    setSubPageOpen(this.tabVisible && this.pathStack.size() > 0)
  }

  onDiagFocus() {
    if (this.diagFocus > 0) {
      clearFocusIntent(DIAG_FOCUS_KEY)
      this.pathStack.pushPath({ name: 'diagnostics' })
    }
  }

  onConnFocus() {
    if (this.connFocus > 0) {
      clearFocusIntent(CONNECTION_FOCUS_KEY)
      this.pathStack.pushPath({ name: 'connection' })
    }
  }

  onAdvisorFocus() {
    if (this.advisorFocus > 0) {
      clearFocusIntent(ADVISOR_FOCUS_KEY)
      this.pathStack.pushPath({ name: 'advisor' })
    }
  }

  private statusStore(): TunnelStatusStore | null {
    if (this.store !== null) {
      return this.store
    }
    try {
      const ctx = this.getUIContext().getHostContext()
      if (ctx === undefined) {
        return null
      }
      this.store = new TunnelStatusStore(ctx.filesDir)
    } catch (err) {
      const e = err as Error
      console.warn('[Settings] 拿不到 filesDir: ' + e.message)
      return null
    }
    return this.store
  }

  private loadLatestProbe(): void {
    if (this.probeSuppressed) {
      return
    }
    const store = this.statusStore()
    if (store === null) {
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null) {
      return
    }
    const probe: string = snap.core.dnsProbe !== undefined ? snap.core.dnsProbe : ''
    if (probe !== '') {
      const seq: number = snap.core.dnsProbeSeq !== undefined ? snap.core.dnsProbeSeq : 0
      this.dnsProbeResult = (seq === 0 ? tr($r('app.string.set_dns_auto_prefix')) : '') + probe
    }
  }

  // 发起一次针对指定名字的隧道内解析测试。留空则让 Go 自动挑目标。
  runDnsProbe(): void {
    this.probeSuppressed = false
    const store = this.statusStore()
    if (store === null) {
      this.dnsProbeResult = tr($r('app.string.set_status_file_unavailable'))
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null || snap.core.state !== 'up') {
      this.dnsProbeResult = tr($r('app.string.set_dns_connect_first'))
      return
    }
    this.probeSeq = Date.now()
    store.writeDnsProbeRequest(this.dnsProbeName.trim(), this.probeSeq)
    this.dnsProbePending = true
    this.dnsProbeResult = tr($r('app.string.set_dns_running_detail'))
    this.markDiagRun()
    this.pollProbeResult(0)
  }

  // 在 12 秒内轮询探针结果。
  private pollProbeResult(elapsed: number): void {
    this.stopProbePoll()
    if (elapsed > 12000) {
      this.dnsProbePending = false
      this.dnsProbeResult = tr($r('app.string.set_dns_timeout'))
      return
    }
    this.probeTimerId = setTimeout(() => {
      this.probeTimerId = -1
      const store = this.statusStore()
      if (store !== null) {
        const snap: TunnelSnapshot | null = store.read()
        if (snap !== null && snap.core.dnsProbeSeq === this.probeSeq
          && snap.core.dnsProbe !== undefined) {
          this.dnsProbePending = false
          this.dnsProbeResult = snap.core.dnsProbe
          return
        }
      }
      this.pollProbeResult(elapsed + 700)
    }, 700)
  }

  private stopProbePoll(): void {
    if (this.probeTimerId !== -1) {
      clearTimeout(this.probeTimerId)
      this.probeTimerId = -1
    }
  }

  loadSettings() {
    this.serverUrl = storageUtils.getString('serverUrl', '')
    this.authKey = storageUtils.getString('authKey', '')
    this.machineName = TunnelControl.machineName()
    this.savedServerUrl = this.serverUrl
    this.savedAuthKey = this.authKey
    this.savedMachineName = this.machineName
  }

  private dirty(): boolean {
    return this.serverUrl !== this.savedServerUrl
      || this.authKey !== this.savedAuthKey
      || this.machineName !== this.savedMachineName
  }

  saveSettings() {
    if (!this.dirty() || this.urlError() !== '') {
      return
    }
    const url = this.serverUrl.trim()
    const key = this.authKey.trim()
    const name = this.machineName.trim()
    storageUtils.setString('serverUrl', url)
    storageUtils.setString('authKey', key)
    storageUtils.setString('machineName', name)
    storageUtils.flush()
    this.savedServerUrl = url
    this.savedAuthKey = key
    this.savedMachineName = name
    this.serverUrl = url
    this.authKey = key
    this.machineName = name
    this.toast($r('app.string.set_saved_toast'))
  }

  private applyProfile(mode: string): void {
    if (mode === 'privacy' && TunnelControl.exitNodeIP() === '') {
      this.toast($r('app.string.profile_need_exit'))
      return
    }
    if (mode === 'intranet') {
      TunnelControl.setExitNode('', '')
    }
    this.profileMode = mode
    storageUtils.setString('profileMode', mode)
    storageUtils.setBoolean('lowDataMode', mode === 'low_data')
    storageUtils.flush()
    this.toast($r('app.string.profile_applied'))
  }

  private confirmDiscardChanges(): boolean {
    if (!this.dirty()) {
      return false
    }
    try {
      this.getUIContext().getPromptAction().showDialog({
        title: $r('app.string.unsaved_title'),
        message: $r('app.string.unsaved_message'),
        buttons: [
          { text: tr($r('app.string.btn_cancel')), color: Palette.textSecondary },
          { text: tr($r('app.string.unsaved_discard')), color: Palette.danger }
        ]
      }).then((resp: promptAction.ShowDialogSuccessResponse) => {
        if (resp.index === 1) {
          this.loadSettings()
          this.pathStack.pop()
          if (this.homeReturn > 0) {
            requestHomeTab()
          }
        }
      })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Settings] 未保存确认弹窗失败: ' + e.message)
      return false
    }
    return true
  }

  // 控制面地址行内校验。
  private urlError(): ResourceStr {
    const url = this.serverUrl.trim()
    if (url === '') {
      return ''
    }
    const schemeAt = url.indexOf('://')
    if (schemeAt > 0) {
      const scheme = url.substring(0, schemeAt).toLowerCase()
      if (scheme !== 'https' && scheme !== 'http') {
        return $r('app.string.set_err_scheme')
      }
    }
    const host = TunnelControl.extractHost(url)
    if (host === '') {
      return $r('app.string.set_err_host')
    }
    if (!TunnelControl.isPlausibleHost(host)) {
      return $r('app.string.set_err_ascii')
    }
    return ''
  }

  // 记下"这次诊断是什么时候跑的", 并让年龄开始走动。
  private markDiagRun(): void {
    this.diagAtMs = Date.now()
    this.diagAgeSec = 0
    this.refreshDiagAgeText()
    this.startDiagClock()
  }

  // 时间戳与"是否过期"都在状态里, build 只负责显示。
  private refreshDiagAgeText(): void {
    if (this.diagAtMs === 0) {
      this.diagRunText = ''
      this.diagIsStale = false
      return
    }
    const d: Date = new Date(this.diagAtMs)
    const hh: string = d.getHours().toString().padStart(2, '0')
    const mm: string = d.getMinutes().toString().padStart(2, '0')
    const ss: string = d.getSeconds().toString().padStart(2, '0')
    const ago: string = this.diagAgeSec < 60 ? tr($r('app.string.set_ago_now'))
      : tr($r('app.string.set_ago_minutes', Math.round(this.diagAgeSec / 60)))
    this.diagRunText = tr($r('app.string.set_run_line', `${hh}:${mm}:${ss}`, ago))
    this.diagIsStale = this.diagAgeSec > 300
  }

  // 只在结果还摊在界面上时走这个 5s 定时器, 清空或离开页面就停。
  private startDiagClock(): void {
    if (this.diagClockId !== -1) {
      return
    }
    this.diagClockId = setInterval(() => {
      if (this.diagAtMs === 0) {
        this.stopDiagClock()
        return
      }
      this.diagAgeSec = Math.round((Date.now() - this.diagAtMs) / 1000)
      this.refreshDiagAgeText()
    }, 5000)
  }

  private stopDiagClock(): void {
    if (this.diagClockId !== -1) {
      clearInterval(this.diagClockId)
      this.diagClockId = -1
    }
  }

  private clearDiag(): void {
    this.coreResult = ''
    this.netResult = ''
    this.ifResult = ''
    this.controlResult = ''
    this.dnsProbeResult = ''
    this.probeSuppressed = true
    this.diagAtMs = 0
    this.diagAgeSec = 0
    this.refreshDiagAgeText()
    this.stopDiagClock()
    this.toast($r('app.string.diag_cleared_toast'))
  }

  // 异步运行诊断探针，避免阻塞 UI 主线程。
  async runDiagnostics() {
    if (this.diagBusy) {
      return
    }
    this.diagBusy = true
    try {
      this.coreResult = ''
      this.netResult = ''
      this.ifResult = ''

      this.diagStage = tr($r('app.string.set_stage_core'))
      this.coreResult = await arkmeshNative.coreSelfTest()
      console.info('[TsCore] ' + this.coreResult)

      this.diagStage = tr($r('app.string.set_stage_ifprobe'))
      this.ifResult = await arkmeshNative.coreIfProbe()
      console.info('[TsCore] ifprobe: ' + this.ifResult)

      const host = TunnelControl.extractHost(this.serverUrl)
      if (host === '') {
        this.netResult = tr($r('app.string.set_net_no_server'))
        console.warn('[TsCore] ' + this.netResult)
        return
      }
      if (!TunnelControl.isPlausibleHost(host)) {
        this.netResult = tr($r('app.string.set_net_bad_host'))
        console.warn('[TsCore] 非法 host, 跳过 netcheck')
        return
      }
      this.diagStage = tr($r('app.string.set_stage_net'))
      this.netResult = await arkmeshNative.coreNetCheck(host)
      console.info('[TsCore] netcheck ' + host + ': ' + this.netResult)
    } catch (err) {
      const e = err as BusinessError
      console.error('[TsCore] 自检异常: ' + e.message)
      if (this.coreResult === '') {
        this.coreResult = tr($r('app.string.set_err_selftest', e.message))
      }
    } finally {
      this.diagStage = ''
      this.diagBusy = false
      this.markDiagRun()
    }
  }

  startControlTest() {
    if (this.diagBusy) {
      return
    }
    if (this.serverUrl.trim() === '' || this.authKey.trim() === '') {
      this.controlResult = tr($r('app.string.set_ctl_need_config'))
      return
    }
    const host = TunnelControl.extractHost(this.serverUrl)
    if (host === '' || !TunnelControl.isPlausibleHost(host)) {
      this.controlResult = tr($r('app.string.set_ctl_bad_host'))
      this.markDiagRun()
      return
    }
    this.markDiagRun()
    try {
      const want: Want = {
        bundleName: 'com.arkmesh.client',
        abilityName: 'ArkMeshVpnAbility',
        parameters: {
          serverUrl: this.serverUrl.trim(),
          authKey: this.authKey.trim(),
          hostname: this.machineName !== '' ? this.machineName : TunnelControl.defaultMachineName(),
          goCore: 1
        }
      }
      vpnExtension.startVpnExtensionAbility(want)
        .then(() => {
          this.controlResult = tr($r('app.string.set_ctl_started'))
          console.info('[GoCore] VPN 扩展已启动(goCore 模式)')
        })
        .catch((e: Error) => {
          this.controlResult = tr($r('app.string.set_ctl_start_failed', e.message))
          console.error('[GoCore] VPN 扩展启动失败: ' + e.message)
        })
    } catch (err) {
      const e = err as BusinessError
      this.controlResult = tr($r('app.string.set_ctl_start_exception', e.message))
      console.error('[GoCore] startVpnExtensionAbility 异常: ' + e.message)
    }
  }

  private allDiagText(): string {
    const blocks: string[] = []
    if (this.coreResult !== '') {
      blocks.push(`${tr($r('app.string.diag_tag_core'))} ${this.coreResult}`)
    }
    if (this.ifResult !== '') {
      blocks.push(`${tr($r('app.string.diag_tag_ifprobe'))} ${this.ifResult}`)
    }
    if (this.netResult !== '') {
      blocks.push(`${tr($r('app.string.diag_tag_net'))} ${this.netResult}`)
    }
    if (this.controlResult !== '') {
      blocks.push(`${tr($r('app.string.diag_tag_control'))} ${this.controlResult}`)
    }
    if (this.dnsProbeResult !== '') {
      blocks.push(`${tr($r('app.string.diag_tag_dns'))} ${this.dnsProbeResult}`)
    }
    return blocks.join('\n\n')
  }

  private copyAll(): void {
    const text = this.allDiagText()
    if (text === '') {
      this.toast($r('app.string.diag_none_toast'))
      return
    }
    copyText(text)
      .then(() => this.toast($r('app.string.diag_copied_toast')))
      .catch((e: Error) => this.toast($r('app.string.home_copy_failed', e.message)))
  }

  // 按配置项 UTF-8 字节数估算清除大小。
  private clearSizeText(): ResourceStr {
    const parts: string[] = [
      this.serverUrl, this.authKey, this.machineName,
      TunnelControl.exitNodeIP(), TunnelControl.exitNodeName()
    ]
    let bytes = 0
    for (const p of parts) {
      for (let i = 0; i < p.length; i++) {
        bytes += p.charCodeAt(i) > 127 ? 3 : 1
      }
    }
    if (bytes <= 0) {
      return tr($r('app.string.clear_none'))
    }
    return bytes < 1024 ? tr($r('app.string.clear_size_b', bytes)) : tr($r('app.string.clear_size_kb', (bytes / 1024).toFixed(1)))
  }

  confirmClear() {
    try {
      this.getUIContext().getPromptAction().showDialog({
        title: $r('app.string.clear_dialog_title'),
        message: tr($r('app.string.clear_dialog_msg', this.clearSizeText())),
        buttons: [
          { text: tr($r('app.string.btn_cancel')), color: Palette.textSecondary },
          { text: tr($r('app.string.btn_clear')), color: Palette.danger }
        ]
      }).then((resp: promptAction.ShowDialogSuccessResponse) => {
        if (resp.index !== 1) {
          return
        }
        storageUtils.clear()
        storageUtils.flush()
        this.profileMode = 'intranet'
        const context = this.getUIContext().getHostContext()
        if (context !== undefined) {
          new TunnelStatusStore(context.filesDir).clearProfile()
        }
        this.loadSettings()
        this.toast($r('app.string.clear_done_toast'))
      })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Settings] 弹窗失败: ' + e.message)
    }
  }

  pickLanguage(pref: string): void {
    if (pref === this.langPref) {
      return
    }
    this.langPref = pref
    LocaleManager.setPreference(pref)
    this.toast($r('app.string.language_saved_toast'))
  }

  // 删除身份前需停止隧道。
  private forgetIdentity(): void {
    const store = this.statusStore()
    let state: string = ''
    if (store !== null) {
      const snap: TunnelSnapshot | null = store.read()
      if (snap !== null) {
        state = snap.core.state
      }
    }
    if (state === 'up' || state === 'starting' || state === 'registered' || state === 'reattaching') {
      this.toast($r('app.string.set_identity_busy'))
      return
    }
    try {
      const ctx = this.getUIContext().getHostContext()
      if (ctx === undefined) {
        this.toast($r('app.string.set_identity_failed'))
        return
      }
      // 用已保存的地址定位身份目录, 而不是输入框里正在编辑的值。
      if (TunnelControl.eraseIdentity(ctx.filesDir, storageUtils.getString('serverUrl', ''))) {
        new TunnelStatusStore(ctx.filesDir).clearProfile()
        this.toast($r('app.string.set_identity_forgotten'))
      } else {
        this.toast($r('app.string.set_identity_failed'))
      }
    } catch (err) {
      const e = err as BusinessError
      console.error('[Settings] 忘记本机身份失败: ' + e.message)
      this.toast($r('app.string.set_identity_failed'))
    }
  }

  private async checkForUpdates(): Promise<void> {
    if (this.updateChecking) {
      return
    }
    this.updateChecking = true
    let timeoutId: number = -1
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      const timeout = new Promise<updateManager.CheckUpdateResult | null>((resolve) => {
        timeoutId = setTimeout(() => resolve(null), UPDATE_CHECK_TIMEOUT_MS)
      })
      const result = await Promise.race([updateManager.checkAppUpdate(context), timeout])
      if (result === null) {
        this.toast($r('app.string.about_update_network_failed'))
        return
      }
      if (result.updateAvailable !== updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        this.toast($r('app.string.about_update_latest'))
        return
      }
      const showResult = await updateManager.showUpdateDialog(context)
      if (showResult === updateManager.ShowUpdateResultCode.SHOW_DIALOG_FAILURE) {
        this.toast($r('app.string.about_update_dialog_failed'))
      }
    } catch (err) {
      const e = err as BusinessError
      console.warn('[Settings] 检查更新失败: ' + e.code + ' ' + e.message)
      if (e.code === 1009400003) {
        this.toast($r('app.string.about_update_network_failed'))
      } else if (e.code === 1009400006) {
        this.toast($r('app.string.about_update_rate_limited'))
      } else {
        this.toast($r('app.string.about_update_failed'))
      }
    } finally {
      if (timeoutId !== -1) {
        clearTimeout(timeoutId)
      }
      this.updateChecking = false
    }
  }

  private toast(msg: ResourceStr): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Settings] toast 失败: ' + e.message)
    }
  }

  // ==== 二级页: 目录 + NavDestination ====
  private pathStack: NavPathStack = new NavPathStack()

  private langSummary(): ResourceStr {
    if (this.langPref === LANG_ZH) {
      return $r('app.string.language_zh')
    }
    if (this.langPref === LANG_EN) {
      return $r('app.string.language_en')
    }
    return $r('app.string.language_system')
  }

  private pageTitle(name: string): ResourceStr {
    if (name === 'connection') {
      return $r('app.string.set_group_connection')
    }
    if (name === 'diagnostics') {
      return $r('app.string.set_group_diagnostics')
    }
    if (name === 'advisor') {
      return $r('app.string.advisor_title')
    }
    if (name === 'language') {
      return $r('app.string.settings_language')
    }
    return $r('app.string.set_about')
  }

  build() {
    Navigation(this.pathStack) {
      Column() {
        // 标题固定在滚动区之外, 不随内容滚走。
        Text($r('app.string.tab_settings'))
          .fontSize(Type.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.textPrimary)
          .width('100%')
          .padding({ left: Space.page, right: Space.page, top: Space.md, bottom: Space.lg })

        Scroll() {
          Column({ space: Space.lg }) {
            Card() {
              KeyValueRow({
                label: $r('app.string.set_group_connection'),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'connection' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_group_diagnostics'),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'diagnostics' })
                }
              })
              KeyValueRow({
                label: $r('app.string.advisor_title'),
                value: $r('app.string.advisor_entry'),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'advisor' })
                }
              })
              KeyValueRow({
                label: $r('app.string.settings_language'),
                value: this.langSummary(),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'language' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_about'),
                value: this.versionName !== '' ? this.versionName : VERSION_FALLBACK,
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'about' })
                }
              })
            }

            Card() {
              Row({ space: Space.sm }) {
                SymbolGlyph(Icon.trash)
                  .fontSize(Size.iconInline)
                  .fontColor([Palette.danger])
                Text($r('app.string.about_clear_all'))
                  .fontSize(Type.body)
                  .fontColor(Palette.danger)
                  .layoutWeight(1)
              }
              .width('100%')
              .constraintSize({ minHeight: Size.touchTarget })
              .alignItems(VerticalAlign.Center)
              .onClick(() => {
                this.confirmClear()
              })
            }
          }
          .width('100%')
          .padding({ left: Space.page, right: Space.page, bottom: Space.xxl })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }
      .width('100%')
      .height('100%')
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .navDestination(this.pageResolver)
    .backgroundColor(Palette.page)
  }

  private tunnelUpForProbeHint(): boolean {
    const store = this.statusStore()
    if (store === null) {
      return false
    }
    const snap: TunnelSnapshot | null = store.read()
    return snap !== null && snap.core.state === 'up'
  }

  private handleSubpageBack(name: string): boolean {
    if (name === 'connection' && this.dirty()) {
      return this.confirmDiscardChanges()
    }
    if (this.homeReturn > 0 && (name === 'connection' || name === 'diagnostics' || name === 'advisor')) {
      this.pathStack.pop()
      requestHomeTab()
      return true
    }
    return false
  }

  @Builder
  pageResolver(name: string) {
    NavDestination() {
      Scroll() {
        Column({ space: Space.lg }) {
          if (name === 'connection') {
            this.connectionPage()
          } else if (name === 'diagnostics') {
            this.diagnosticsPage()
          } else if (name === 'advisor') {
            AdvisorView()
          } else if (name === 'language') {
            this.languagePage()
          } else {
            this.aboutPage()
          }
        }
        .width('100%')
        .padding({ left: Space.page, right: Space.page, bottom: Space.xxl })
      }
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }
    .title(this.pageTitle(name))
    .onBackPressed((): boolean => this.handleSubpageBack(name))
    .onShown(() => this.syncSubPageOpen())
    .onHidden(() => this.syncSubPageOpen())
  }

  @Builder
  saveButton() {
    ActionButton({
      label: this.dirty() ? $r('app.string.set_save') : $r('app.string.set_saved'),
      variant: ButtonVariant.Primary,
      disabled: !this.dirty() || this.urlError() !== '',
      action: (): void => this.saveSettings()
    })
  }

  @Builder
  connectionPage() {
    Column({ space: Space.lg }) {
      Card() {
        SectionHead({ title: $r('app.string.profile_title'), desc: $r('app.string.profile_desc') })
        ActionButton({
          label: this.profileMode === 'intranet'
            ? $r('app.string.profile_intranet_selected') : $r('app.string.profile_intranet'),
          variant: this.profileMode === 'intranet' ? ButtonVariant.Primary : ButtonVariant.Neutral,
          symbol: Icon.tabNodes,
          action: (): void => this.applyProfile('intranet')
        })
        ActionButton({
          label: this.profileMode === 'privacy'
            ? $r('app.string.profile_privacy_selected') : $r('app.string.profile_privacy'),
          variant: this.profileMode === 'privacy' ? ButtonVariant.Primary : ButtonVariant.Neutral,
          symbol: Icon.secure,
          disabled: TunnelControl.exitNodeIP() === '',
          action: (): void => this.applyProfile('privacy')
        })
        ActionButton({
          label: this.profileMode === 'low_data'
            ? $r('app.string.profile_low_data_selected') : $r('app.string.profile_low_data'),
          variant: this.profileMode === 'low_data' ? ButtonVariant.Primary : ButtonVariant.Neutral,
          symbol: Icon.statusInfo,
          action: (): void => this.applyProfile('low_data')
        })
      }
      Card() {
        SectionHead({
          title: $r('app.string.set_group_connection'),
          desc: $r('app.string.set_connection_desc')
        })
        FormField({
          label: $r('app.string.set_server'),
          placeholder: 'https://headscale.example.com',
          hint: $r('app.string.set_server_hint'),
          error: this.urlError(),
          value: $serverUrl
        })
        FormField({
          label: $r('app.string.set_authkey'),
          placeholder: $r('app.string.set_authkey_placeholder'),
          hint: $r('app.string.set_authkey_hint'),
          password: true,
          value: $authKey
        })
        FormField({
          label: $r('app.string.set_device_name'),
          placeholder: $r('app.string.set_device_name'),
          hint: $r('app.string.set_device_hint'),
          value: $machineName
        })
      }
      this.saveButton()

      Card() {
        SectionHead({
          title: $r('app.string.set_identity_forget'),
          desc: $r('app.string.set_identity_forget_desc')
        })
        ActionButton({
          label: $r('app.string.set_identity_forget_btn'),
          variant: ButtonVariant.Danger,
          symbol: Icon.trash,
          action: (): void => this.forgetIdentity()
        })
      }
    }
    .width('100%')
  }

  @Builder
  languagePage() {
    Column({ space: Space.lg }) {
      Card() {
        SectionHead({
          title: $r('app.string.settings_language'),
          desc: $r('app.string.settings_language_desc')
        })
        this.langRow($r('app.string.language_system'), LANG_SYSTEM)
        Divider().color(Palette.divider).strokeWidth(0.5)
        this.langRow($r('app.string.language_zh'), LANG_ZH)
        Divider().color(Palette.divider).strokeWidth(0.5)
        this.langRow($r('app.string.language_en'), LANG_EN)
      }
    }
    .width('100%')
  }

  @Builder
  langRow(label: ResourceStr, pref: string) {
    Row({ space: Space.sm }) {
      Text(label)
        .fontSize(Type.body)
        .fontColor(Palette.textPrimary)
        .layoutWeight(1)
      if (this.langPref === pref) {
        SymbolGlyph(Icon.pass)
          .fontSize(Size.iconInline)
          .fontColor([Palette.accentIcon])
      }
    }
    .width('100%')
    .constraintSize({ minHeight: Size.touchTarget })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.pickLanguage(pref)
    })
  }

  @Builder
  diagnosticsPage() {
    Column({ space: Space.lg }) {
      Text($r('app.string.set_group_diagnostics_desc'))
        .fontSize(Type.caption)
        .fontColor(Palette.textSecondary)
        .lineHeight(Type.captionLine)
        .width('100%')

      Card() {
        SectionHead({
          title: $r('app.string.set_self_test'),
          desc: $r('app.string.set_self_test_desc')
        })
        ActionButton({
          label: $r('app.string.set_run_self_test'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.diagnostics,
          loading: this.diagBusy,
          disabled: this.diagBusy,
          action: (): void => {
            this.runDiagnostics()
          }
        })
        this.diagProgressRow()
        if (hasDiag(this.coreResult)) {
          DiagSection({ title: $r('app.string.diag_core'), raw: this.coreResult })
        }
        if (hasDiag(this.ifResult)) {
          DiagSection({ title: $r('app.string.diag_ifprobe'), raw: this.ifResult })
        }
        if (hasDiag(this.netResult)) {
          DiagSection({ title: $r('app.string.diag_net'), raw: this.netResult })
        }
      }

      Card() {
        SectionHead({
          title: $r('app.string.set_control_test'),
          desc: $r('app.string.set_control_test_desc')
        })
        ActionButton({
          label: $r('app.string.set_run_control_test'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.server,
          disabled: this.diagBusy,
          action: (): void => this.startControlTest()
        })
        if (hasDiag(this.controlResult)) {
          DiagSection({ title: $r('app.string.diag_control'), raw: this.controlResult })
        }
      }

      Card() {
        SectionHead({
          title: $r('app.string.set_dns_test'),
          desc: $r('app.string.set_dns_test_desc')
        })
        if (!this.tunnelUpForProbeHint()) {
          Text($r('app.string.set_dns_needs_tunnel'))
            .fontSize(Type.micro)
            .fontColor(Palette.warn)
            .width('100%')
        }
        FormField({
          label: $r('app.string.set_dns_name'),
          placeholder: 'xxx.mesh.example.com',
          hint: $r('app.string.set_dns_name_hint'),
          value: $dnsProbeName
        })
        ActionButton({
          label: this.dnsProbePending ? $r('app.string.set_dns_running') : $r('app.string.set_dns_run'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.dns,
          loading: this.dnsProbePending,
          disabled: this.dnsProbePending || !this.tunnelUpForProbeHint(),
          action: (): void => this.runDnsProbe()
        })
        if (this.dnsProbeResult !== '') {
          Text(this.dnsProbeResult)
            .fontSize(Type.micro)
            .fontColor(Palette.textTertiary)
            .lineHeight(Type.microLine)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
        }
      }

      if (this.diagRunText !== '' || hasDiag(this.allDiagText())) {
        Card() {
          this.diagMetaRow()
          this.diagCopyRow()
        }
      }
    }
    .width('100%')
  }

  @Builder
  diagProgressRow() {
    if (this.diagBusy) {
      Row({ space: Space.sm }) {
        LoadingProgress()
          .width(Size.iconAction)
          .height(Size.iconAction)
          .color(Palette.accentIcon)
        Text(this.diagStage)
          .fontSize(Type.caption)
          .fontColor(Palette.textSecondary)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  diagMetaRow() {
    Column({ space: Space.xs }) {
      if (this.diagRunText !== '') {
        Row() {
          Text(this.diagRunText)
            .fontSize(Type.micro)
            .fontColor(this.diagIsStale ? Palette.warn : Palette.textTertiary)
            .layoutWeight(1)
          InlineAction({
            label: $r('app.string.diag_clear'),
            symbol: Icon.trash,
            action: (): void => this.clearDiag()
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      if (this.diagIsStale) {
        Text($r('app.string.diag_stale'))
          .fontSize(Type.micro)
          .fontColor(Palette.warn)
          .width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  diagCopyRow() {
    if (hasDiag(this.allDiagText())) {
      Row() {
        Blank()
        InlineAction({
          label: $r('app.string.diag_copy_all'),
          symbol: Icon.copy,
          action: (): void => this.copyAll()
        })
      }
      .width('100%')
    }
  }

  @Builder
  aboutPage() {
    Column({ space: Space.lg }) {
      Card() {
        SectionHead({ title: $r('app.string.set_about') })
        Text($r('app.string.about_intro'))
          .fontSize(Type.caption)
          .fontColor(Palette.textSecondary)
          .lineHeight(Type.captionLine)
          .width('100%')
        Divider().color(Palette.divider).strokeWidth(0.5)
        SectionHead({ title: $r('app.string.about_quickstart') })
        this.howTo(1, $r('app.string.about_step1'))
        this.howTo(2, $r('app.string.about_step2'))
        this.howTo(3, $r('app.string.about_step3'))
        Divider().color(Palette.divider).strokeWidth(0.5)
        KeyValueRow({
          label: $r('app.string.about_version'),
          value: this.versionName !== '' ? this.versionName : VERSION_FALLBACK,
          valueTone: Tone.Neutral
        })
        ActionButton({
          label: this.updateChecking ? $r('app.string.about_checking_update') : $r('app.string.about_check_update'),
          variant: ButtonVariant.Neutral,
          loading: this.updateChecking,
          symbol: Icon.refresh,
          action: (): void => {
            this.checkForUpdates()
          }
        })
        Text($r('app.string.about_update_hint'))
          .fontSize(Type.micro)
          .fontColor(Palette.textTertiary)
          .lineHeight(Type.microLine)
          .width('100%')
        KeyValueRow({
          label: $r('app.string.about_protocol'),
          value: 'WireGuard / Noise / MagicDNS',
          valueTone: Tone.Neutral
        })
        Row({ space: Space.sm }) {
          SymbolGlyph(Icon.secure)
            .fontSize(Size.iconInline)
            .fontColor([Palette.iconSecondary])
          Text($r('app.string.about_local_only'))
            .fontSize(Type.micro)
            .fontColor(Palette.textQuaternary)
            .lineHeight(Type.microLine)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }
    }
    .width('100%')
  }

  // "关于"里的一行使用说明
  @Builder
  howTo(index: number, text: ResourceStr) {
    Row({ space: Space.sm }) {
      Text(`${index}`)
        .fontSize(Type.micro)
        .fontColor(Palette.onAccent)
        .width(Size.iconAction)
        .height(Size.iconAction)
        .textAlign(TextAlign.Center)
        .borderRadius(Radius.pill)
        .backgroundColor(Palette.accent)
      Text(text)
        .fontSize(Type.caption)
        .fontColor(Palette.textSecondary)
        .lineHeight(Type.captionLine)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
