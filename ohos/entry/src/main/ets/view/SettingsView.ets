import { storageUtils } from '../core/StorageUtils'
import { arkmeshNative } from '../core/ArkMeshNative'
import { TunnelControl } from '../core/TunnelControl'
import { TunnelStatusStore, TunnelSnapshot } from '../core/TunnelStatusStore'
import { bundleManager, Want } from '@kit.AbilityKit'
import { LocaleManager, LANG_SYSTEM, LANG_ZH, LANG_EN } from '../common/Locale'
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

// 设置页: 配置 + 高级诊断 + 关于。
//
//
@Component
export struct SettingsView {
  @State serverUrl: string = ''
  @State authKey: string = ''
  @State machineName: string = ''
  @State versionName: string = ''
  @State langPref: string = LANG_SYSTEM

  @State coreResult: string = ''
  @State netResult: string = ''
  @State ifResult: string = ''
  @State controlResult: string = ''
  @State diagStage: string = ''
  @State diagBusy: boolean = false
  // 文案与过期标记都放 @State: build 里只读字段, 不调方法(ArkUI 对方法内部的
  // 状态读取不一定记依赖, 见 ArkUI 响应式陷阱)。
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

  @StorageProp('arkmeshDiagFocus') @Watch('onDiagFocus') diagFocus: number = 0

  private savedServerUrl: string = ''
  private savedAuthKey: string = ''
  private savedMachineName: string = ''
  private store: TunnelStatusStore | null = null
  private probeSeq: number = 0
  private probeTimerId: number = -1

  aboutToAppear() {
    this.loadSettings()
    this.langPref = LocaleManager.saved()
    if (this.diagFocus > 0) {
      this.pathStack.pushPath({ name: 'selftest' })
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

  onTabVisible() {
    if (this.tabVisible && !this.dnsProbePending) {
      this.loadLatestProbe()
    }
  }

  onDiagFocus() {
    this.pathStack.pushPath({ name: 'selftest' })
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
    // 用户刚清除过结果, 就不要把上次自动探针的结果再捞回来。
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
      this.dnsProbeResult = (seq === 0 ? '[连接时自动] ' : '') + probe
    }
  }

  // 发起一次针对指定名字的隧道内解析测试。留空则让 Go 自动挑目标。
  runDnsProbe(): void {
    this.probeSuppressed = false
    const store = this.statusStore()
    if (store === null) {
      this.dnsProbeResult = '无法访问状态文件'
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null || snap.core.state !== 'up') {
      this.dnsProbeResult = '请先在"概览"页连接后再测试'
      return
    }
    this.probeSeq = Date.now()
    store.writeDnsProbeRequest(this.dnsProbeName.trim(), this.probeSeq)
    this.dnsProbePending = true
    this.dnsProbeResult = '测试中...(隧道内注入查询, 最多几秒)'
    this.markDiagRun()
    this.pollProbeResult(0)
  }

  private pollProbeResult(elapsed: number): void {
    this.stopProbePoll()
    if (elapsed > 12000) {
      this.dnsProbePending = false
      this.dnsProbeResult = '等待超时: 扩展进程未回传结果(可能已断开)'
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
    if (!this.dirty()) {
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
    this.toast('设置已保存, 下次连接生效')
  }

  private urlError(): string {
    const url = this.serverUrl.trim()
    if (url === '') {
      return ''
    }
    const schemeAt = url.indexOf('://')
    if (schemeAt > 0) {
      const scheme = url.substring(0, schemeAt).toLowerCase()
      if (scheme !== 'https' && scheme !== 'http') {
        return '协议要写 https:// 或 http://'
      }
    }
    const host = TunnelControl.extractHost(url)
    if (host === '') {
      return '缺少主机名, 例如 https://headscale.example.com'
    }
    if (!TunnelControl.isPlausibleHost(host)) {
      return '只接受 ASCII 域名或 IP, 不能包含空格或中文'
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
    const ago: string = this.diagAgeSec < 60 ? '刚刚' : `${Math.round(this.diagAgeSec / 60)} 分钟前`
    this.diagRunText = `最近运行 ${hh}:${mm}:${ss} · ${ago}`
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
    // 连接时自动跑的那次探针结果存在扩展进程的快照里, 切回这一页会被重新捞出来。
    this.probeSuppressed = true
    this.diagAtMs = 0
    this.diagAgeSec = 0
    this.refreshDiagAgeText()
    this.stopDiagClock()
    this.toast('诊断结果已清除')
  }

  async runDiagnostics() {
    if (this.diagBusy) {
      return
    }
    this.diagBusy = true
    try {
      this.coreResult = ''
      this.netResult = ''
      this.ifResult = ''

      this.diagStage = '正在自检 Go 核心'
      this.coreResult = await arkmeshNative.coreSelfTest()
      console.info('[TsCore] ' + this.coreResult)

      this.diagStage = '正在探测网络接口'
      this.ifResult = await arkmeshNative.coreIfProbe()
      console.info('[TsCore] ifprobe: ' + this.ifResult)

      const host = TunnelControl.extractHost(this.serverUrl)
      if (host === '') {
        this.netResult = '未配置控制面地址: 已跳过网络检测'
        console.warn('[TsCore] ' + this.netResult)
        return
      }
      if (!TunnelControl.isPlausibleHost(host)) {
        this.netResult = '地址格式不对 FAIL: 只接受 ASCII 域名或 IP(如 headscale.example.com)'
        console.warn('[TsCore] 非法 host, 跳过 netcheck')
        return
      }
      this.diagStage = '正在检测到服务器的网络(DNS/TCP/TLS/HTTPS, 最坏约 1 分钟)'
      this.netResult = await arkmeshNative.coreNetCheck(host)
      console.info('[TsCore] netcheck ' + host + ': ' + this.netResult)
    } catch (err) {
      const e = err as BusinessError
      console.error('[TsCore] 自检异常: ' + e.message)
      if (this.coreResult === '') {
        this.coreResult = 'ERR 自检异常: ' + e.message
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
      this.controlResult = '控制面 FAIL: 请先填写服务器地址和预授权密钥'
      return
    }
    const host = TunnelControl.extractHost(this.serverUrl)
    if (host === '' || !TunnelControl.isPlausibleHost(host)) {
      this.controlResult = '控制面 FAIL: 服务器地址格式不对, 只接受 ASCII 域名或 IP'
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
          this.controlResult = '控制面 ok: 已请求启动扩展进程, 详细结果见 hilog 的 [GoCoreSpike]'
          console.info('[GoCore] VPN 扩展已启动(goCore 模式)')
        })
        .catch((e: Error) => {
          this.controlResult = '控制面 FAIL: 启动扩展失败 ' + e.message
          console.error('[GoCore] VPN 扩展启动失败: ' + e.message)
        })
    } catch (err) {
      const e = err as BusinessError
      this.controlResult = '控制面 FAIL: 启动扩展异常 ' + e.message
      console.error('[GoCore] startVpnExtensionAbility 异常: ' + e.message)
    }
  }

  private allDiagText(): string {
    const blocks: string[] = []
    if (this.coreResult !== '') {
      blocks.push('[核心自检] ' + this.coreResult)
    }
    if (this.ifResult !== '') {
      blocks.push('[接口探测] ' + this.ifResult)
    }
    if (this.netResult !== '') {
      blocks.push('[网络检测] ' + this.netResult)
    }
    if (this.controlResult !== '') {
      blocks.push('[控制面] ' + this.controlResult)
    }
    if (this.dnsProbeResult !== '') {
      blocks.push('[MagicDNS] ' + this.dnsProbeResult)
    }
    return blocks.join('\n\n')
  }

  private copyAll(): void {
    const text = this.allDiagText()
    if (text === '') {
      this.toast('还没有诊断结果')
      return
    }
    copyText(text)
      .then(() => this.toast('诊断结果已复制'))
      .catch((e: Error) => this.toast('复制失败: ' + e.message))
  }

  private clearSizeText(): string {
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
      return '当前没有已保存的配置'
    }
    return bytes < 1024 ? `约 ${bytes} B` : `约 ${(bytes / 1024).toFixed(1)} KB`
  }

  confirmClear() {
    try {
      this.getUIContext().getPromptAction().showDialog({
        title: '清除所有数据',
        message: `服务器地址、预授权密钥和出口节点选择都会被清空, 且无法恢复。` +
          `当前配置数据${this.clearSizeText()}。确定继续?`,
        buttons: [
          { text: '取消', color: Palette.textSecondary },
          { text: '清除', color: Palette.danger }
        ]
      }).then((resp: promptAction.ShowDialogSuccessResponse) => {
        if (resp.index !== 1) {
          return
        }
        storageUtils.clear()
        storageUtils.flush()
        this.loadSettings()
        this.toast('数据已清除')
      })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Settings] 弹窗失败: ' + e.message)
    }
  }

  private langBg(pref: string): ResourceColor {
    return this.langPref === pref ? Palette.accent : Palette.field
  }

  private langFg(pref: string): ResourceColor {
    return this.langPref === pref ? Palette.onAccent : Palette.textPrimary
  }

  pickLanguage(pref: string): void {
    if (pref === this.langPref) {
      return
    }
    this.langPref = pref
    LocaleManager.setPreference(pref)
    this.toast($r('app.string.language_saved_toast'))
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

  private authKeySummary(): ResourceStr {
    if (this.authKey === '') {
      return ''
    }
    if (this.authKey.length <= 8) {
      return $r('app.string.set_value_set')
    }
    return `${this.authKey.substring(0, 4)}…${this.authKey.substring(this.authKey.length - 4)}`
  }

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
    if (name === 'server') {
      return $r('app.string.set_server')
    }
    if (name === 'key') {
      return $r('app.string.set_authkey')
    }
    if (name === 'device') {
      return $r('app.string.set_device_name')
    }
    if (name === 'language') {
      return $r('app.string.settings_language')
    }
    if (name === 'selftest') {
      return $r('app.string.set_self_test')
    }
    if (name === 'controltest') {
      return $r('app.string.set_control_test')
    }
    if (name === 'dnsprobe') {
      return $r('app.string.set_dns_test')
    }
    return $r('app.string.set_about')
  }

  build() {
    Navigation(this.pathStack) {
      Column() {
        Text($r('app.string.tab_settings'))
          .fontSize(Type.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.textPrimary)
          .width('100%')
          .padding({ left: Space.page, right: Space.page, top: Space.md, bottom: Space.xs })

        Scroll() {
          Column({ space: Space.lg }) {
            Card() {
              SectionHead({ title: $r('app.string.set_group_connection') })
              KeyValueRow({
                label: $r('app.string.set_server'),
                value: this.serverUrl,
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'server' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_authkey'),
                value: this.authKeySummary(),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'key' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_device_name'),
                value: this.machineName,
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'device' })
                }
              })
            }

            Card() {
              KeyValueRow({
                label: $r('app.string.settings_language'),
                value: this.langSummary(),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'language' })
                }
              })
            }

            Card() {
              SectionHead({
                title: $r('app.string.set_group_diagnostics'),
                desc: $r('app.string.set_group_diagnostics_desc')
              })
              KeyValueRow({
                label: $r('app.string.set_self_test'),
                value: this.diagRunText,
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'selftest' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_control_test'),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'controltest' })
                }
              })
              KeyValueRow({
                label: $r('app.string.set_dns_test'),
                value: this.tunnelUpForProbeHint() ? '' : $r('app.string.set_dns_test_off'),
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'dnsprobe' })
                }
              })
            }

            Card() {
              KeyValueRow({
                label: $r('app.string.set_about'),
                value: this.versionName !== '' ? this.versionName : '0.9.0',
                arrow: true,
                onTap: (): void => {
                  this.pathStack.pushPath({ name: 'about' })
                }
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
        .edgeEffect(EdgeEffect.Spring)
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

  @Builder
  pageResolver(name: string) {
    NavDestination() {
      Scroll() {
        Column({ space: Space.lg }) {
          if (name === 'server') {
            this.serverPage()
          } else if (name === 'key') {
            this.keyPage()
          } else if (name === 'device') {
            this.devicePage()
          } else if (name === 'language') {
            this.languagePage()
          } else if (name === 'selftest') {
            this.selfTestPage()
          } else if (name === 'controltest') {
            this.controlTestPage()
          } else if (name === 'dnsprobe') {
            this.dnsProbePage()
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
    }
    .title(this.pageTitle(name))
  }

  @Builder
  saveButton() {
    ActionButton({
      label: this.dirty() ? $r('app.string.set_save') : $r('app.string.set_saved'),
      variant: ButtonVariant.Primary,
      disabled: !this.dirty(),
      action: (): void => this.saveSettings()
    })
  }

  @Builder
  serverPage() {
    Column({ space: Space.lg }) {
      Card() {
        FormField({
          label: $r('app.string.set_server'),
          placeholder: 'https://headscale.example.com',
          hint: $r('app.string.set_server_hint'),
          error: this.urlError(),
          value: $serverUrl
        })
      }
      this.saveButton()
    }
    .width('100%')
  }

  @Builder
  keyPage() {
    Column({ space: Space.lg }) {
      Card() {
        FormField({
          label: $r('app.string.set_authkey'),
          placeholder: $r('app.string.set_authkey_placeholder'),
          hint: $r('app.string.set_authkey_hint'),
          password: true,
          value: $authKey
        })
      }
      this.saveButton()
    }
    .width('100%')
  }

  @Builder
  devicePage() {
    Column({ space: Space.lg }) {
      Card() {
        FormField({
          label: $r('app.string.set_device_name'),
          placeholder: $r('app.string.set_device_name'),
          hint: $r('app.string.set_device_hint'),
          value: $machineName
        })
      }
      this.saveButton()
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
        // 三档做成可点的胶囊, 规格与 Chip 一致(micro 字号 + pill 圆角 + token 配色)。
        Row({ space: Space.sm }) {
          this.langChip($r('app.string.language_system'), LANG_SYSTEM)
          this.langChip($r('app.string.language_zh'), LANG_ZH)
          this.langChip($r('app.string.language_en'), LANG_EN)
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  langChip(label: ResourceStr, pref: string) {
    Text(label)
      .fontSize(Type.micro)
      .lineHeight(Type.microLine)
      .padding({ left: Space.md, right: Space.md, top: Space.xs, bottom: Space.xs })
      .borderRadius(Radius.pill)
      .backgroundColor(this.langBg(pref))
      .fontColor(this.langFg(pref))
      .onClick(() => {
        this.pickLanguage(pref)
      })
  }

  @Builder
  selfTestPage() {
    Column({ space: Space.lg }) {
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
        this.diagMetaRow()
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
        if (hasDiag(this.coreResult)) {
          DiagSection({ title: $r('app.string.diag_core'), raw: this.coreResult })
        }
        if (hasDiag(this.ifResult)) {
          DiagSection({ title: $r('app.string.diag_ifprobe'), raw: this.ifResult })
        }
        if (hasDiag(this.netResult)) {
          DiagSection({ title: $r('app.string.diag_net'), raw: this.netResult })
        }
        this.diagCopyRow()
      }
    }
    .width('100%')
  }

  @Builder
  controlTestPage() {
    Column({ space: Space.lg }) {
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
        this.diagMetaRow()
        if (hasDiag(this.controlResult)) {
          DiagSection({ title: $r('app.string.diag_control'), raw: this.controlResult })
        }
        this.diagCopyRow()
      }
    }
    .width('100%')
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
  dnsProbePage() {
    Column({ space: Space.lg }) {
      Card() {
        SectionHead({
          title: $r('app.string.set_dns_test'),
          desc: $r('app.string.set_dns_test_desc')
        })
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
          disabled: this.dnsProbePending,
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
    }
    .width('100%')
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
          value: this.versionName !== '' ? this.versionName : '0.9.0',
          valueTone: Tone.Neutral
        })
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

      ActionButton({
        label: $r('app.string.about_clear_all'),
        variant: ButtonVariant.Danger,
        symbol: Icon.trash,
        action: (): void => this.confirmClear()
      })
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
