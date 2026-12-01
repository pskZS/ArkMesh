import { ArkMeshStatus } from '../core/ArkMeshStatus'
import { storageUtils } from '../core/StorageUtils'
import {
  TunnelStatusStore,
  TunnelSnapshot,
  TunnelHeart,
  GoCoreStatus,
  ExitNodeOption,
  SNAPSHOT_STALE_MS,
  HEART_STALE_MS
} from '../core/TunnelStatusStore'
import { TunnelControl } from '../core/TunnelControl'
import { textOf, tr } from '../common/Locale'
import { BusinessError } from '@kit.BasicServicesKit'
import { common } from '@kit.AbilityKit'
import { Card, SectionHead, ActionButton, KeyValueRow, StatusDot, ButtonVariant } from '../common/Components'
import { Palette, Type, Space, Radius, Size, Icon, Tone, toneIcon } from '../common/Theme'
import { copyText } from '../common/Clipboard'
import {
  requestDiagnostics, requestConnection, requestAdvisor, markHomeReturn, clearHomeReturn
} from '../common/UiBus'
import { networkMonitor } from '../core/NetworkMonitor'
import { ConnectionQuality, inspectQuality } from '../core/LocalAdvisor'
import { curves } from '@kit.ArkUI'
import { formatBytes, formatSpeed } from '../common/TrafficFormat'

// 启动状态快照的宽限窗口。
const START_GRACE_MS = 60000

// 判定快照过期前允许的连续过期次数。
const STALE_FLIP_HITS = 2

const MAX_AUTO_RECONNECT = 3

// 概览页；隧道状态以扩展进程快照为准。
@Component
export struct HomeView {
  @Link @Watch('onTabChange') activeTab: number
  @State status: ArkMeshStatus = ArkMeshStatus.DISCONNECTED
  @State statusMessage: ResourceStr = $r('app.string.home_not_connected')
  @State statusDetail: ResourceStr = ''
  // 失败详情与展开状态。
  @State failDetail: string = ''
  @State failExpanded: boolean = false
  @State loginUrl: string = ''
  @State meshIP: string = ''
  @State dnsName: string = ''
  @State onlineCount: number = 0
  @State peerTotal: number = 0
  @State exitNodeName: string = ''
  @State serverUrl: string = ''
  @State authKey: string = ''
  @State qualityPath: string = ''
  @State qualityLatency: string = ''
  @State qualityDns: string = ''
  @State qualityHandshake: string = ''
  @State qualityIssue: boolean = false
  @State routeCount: number = 0
  @State downloadSpeed: string = '0 B/s'
  @State uploadSpeed: string = '0 B/s'
  @State sessionTraffic: string = '0 B'
  @State lowDataMode: boolean = false
  @StorageProp('arkmeshReduceMotion') reduceMotion: boolean = false
  private statusTimerId: number = -1
  private reconnectTimerId: number = -1
  private networkWired: boolean = false
  private pendingStartAt: number = 0
  private staleHits: number = 0
  private reconnectTries: number = 0
  private lastStartError: string = ''
  private store: TunnelStatusStore | null = null

  aboutToAppear() {
    this.loadConfig()
    if (!this.networkWired) {
      this.networkWired = true
      networkMonitor.onReconnect(() => {
        if (this.wantsConnection()) {
          this.autoReconnect($r('app.string.home_reason_network_changed'), true)
        }
      })
      networkMonitor.onDisconnect(() => {
        if (this.status === ArkMeshStatus.CONNECTED) {
          this.statusDetail = $r('app.string.home_waiting_network')
        }
      })
    }
    networkMonitor.startMonitoring()
    this.startStatusPolling()
  }

  aboutToDisappear() {
    networkMonitor.stopMonitoring()
    this.cancelReconnectTimer()
    if (this.statusTimerId !== -1) {
      clearTimeout(this.statusTimerId)
      this.statusTimerId = -1
    }
  }

  private cancelReconnectTimer(): void {
    if (this.reconnectTimerId !== -1) {
      clearTimeout(this.reconnectTimerId)
      this.reconnectTimerId = -1
    }
  }

  loadConfig() {
    this.serverUrl = storageUtils.getString('serverUrl', '')
    this.authKey = storageUtils.getString('authKey', '')
    this.exitNodeName = TunnelControl.exitNodeName()
    this.lowDataMode = storageUtils.getBoolean('lowDataMode', false)
  }

  // 只有控制面地址是必需的; 预授权密钥留空时走浏览器交互式登录。
  private configured(): boolean {
    return this.serverUrl !== ''
  }

  connect() {
    if (this.status === ArkMeshStatus.CONNECTED || this.status === ArkMeshStatus.CONNECTING) {
      this.stopTunnel()
      return
    }
    if (!this.configured()) {
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = $r('app.string.home_not_configured')
      this.statusDetail = $r('app.string.home_configure_hint')
      return
    }
    this.status = ArkMeshStatus.CONNECTING
    this.statusMessage = $r('app.string.home_connecting')
    this.statusDetail = $r('app.string.home_handshaking')
    this.failDetail = ''
    this.failExpanded = false
    this.loginUrl = ''
    this.reconnectTries = 0
    this.lastStartError = ''
    this.cancelReconnectTimer()
    this.pendingStartAt = Date.now()
    // 保存连接意图，供自动重连判断。
    storageUtils.setString('wantConnected', '1')
    TunnelControl.start()
      .then(() => {
        console.info('[GoTunnel] VPN 扩展已启动(goTunnel 模式)')
      })
      .catch((e: Error) => {
        this.statusMessage = $r('app.string.home_starting_tunnel')
        this.statusDetail = $r('app.string.home_awaiting_consent')
        this.lastStartError = e.message
        console.error('[GoTunnel] VPN 扩展启动失败: ' + e.message)
      })
  }

  stopTunnel() {
    this.cancelReconnectTimer()
    this.pendingStartAt = 0
    this.reconnectTries = 0
    storageUtils.setString('wantConnected', '0')
    this.statusMessage = $r('app.string.home_disconnecting')
    this.statusDetail = $r('app.string.home_releasing')
    TunnelControl.stop()
      .then(() => {
        console.info('[GoTunnel] 已请求停止 VPN 扩展')
      })
      .catch((e: Error) => {
        this.status = ArkMeshStatus.ERROR
        this.statusMessage = $r('app.string.home_disconnect_failed')
        this.statusDetail = e.message
        console.error('[GoTunnel] 停止 VPN 扩展失败: ' + e.message)
      })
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
      console.warn('[TunnelStatus] 拿不到 filesDir: ' + e.message)
      return null
    }
    return this.store
  }

  private startStatusPolling(): void {
    this.refreshTunnelStatus()
    this.scheduleNext()
  }

  // 按页面可见性与连接状态调整轮询间隔。
  private scheduleNext(): void {
    if (this.statusTimerId !== -1) {
      return
    }
    const delay: number = this.status === ArkMeshStatus.CONNECTING ? 2000 : (this.lowDataMode ? 8000 : 4000)
    this.statusTimerId = setTimeout(() => {
      this.statusTimerId = -1
      if (this.activeTab === 0) {
        this.refreshTunnelStatus()
      }
      this.scheduleNext()
    }, delay)
  }

  onTabChange() {
    if (this.activeTab === 0) {
      clearHomeReturn()
      this.loadConfig()
      this.refreshTunnelStatus()
    }
  }

  private showFailure(core: GoCoreStatus): void {
    this.cancelReconnectTimer()
    this.pendingStartAt = 0
    this.staleHits = 0
    const kind: string = core.failKind !== undefined ? core.failKind : 'unknown'
    this.status = ArkMeshStatus.ERROR
    this.statusMessage = kind === 'needs_login'
      ? $r('app.string.home_needs_login') : $r('app.string.home_connect_failed')
    this.statusDetail = core.error !== undefined && core.error !== ''
      ? core.error : $r('app.string.home_tunnel_failed')
    this.loginUrl = kind === 'needs_login' && core.authUrl !== undefined ? core.authUrl : ''
    const attempt: string = this.describeAttempt(core)
    const trail: string = this.describeEventTrail()
    this.failDetail = trail === '' ? attempt : `${attempt}\n${trail}`
  }

  private updateQuality(core: GoCoreStatus): void {
    const quality: ConnectionQuality = inspectQuality(core)
    this.qualityPath = tr(quality.path === 'direct' ? $r('app.string.quality_path_direct')
      : (quality.path === 'derp' ? $r('app.string.quality_path_derp')
        : (quality.path === 'reachable' ? $r('app.string.quality_path_reachable') : $r('app.string.quality_pending'))))
    this.qualityLatency = quality.latencyMs < 0 ? tr($r('app.string.quality_pending'))
      : tr($r('app.string.quality_latency', quality.latencyMs))
    const dns = core.dnsProbe !== undefined ? core.dnsProbe : ''
    this.qualityDns = dns === '' ? tr($r('app.string.quality_not_tested'))
      : (quality.dnsOk ? tr($r('app.string.quality_dns_ok')) : tr($r('app.string.quality_dns_issue')))
    this.qualityHandshake = quality.handshakeAgeSec < 0 ? tr($r('app.string.quality_not_tested'))
      : tr($r('app.string.quality_handshake_age', quality.handshakeAgeSec))
    this.qualityIssue = quality.issueCode !== ''
    this.routeCount = core.routes !== undefined ? core.routes.length : 0
    this.downloadSpeed = formatSpeed(core.downloadBps)
    this.uploadSpeed = formatSpeed(core.uploadBps)
    this.sessionTraffic = formatBytes(core.downloadBytes + core.uploadBytes)
  }

  refreshTunnelStatus(): void {
    const store = this.statusStore()
    if (store === null) {
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null) {
      this.staleHits = 0
      this.showNoTunnel($r('app.string.home_not_connected'))
      return
    }
    if (this.pendingStartAt !== 0 && snap.updatedAt < this.pendingStartAt) {
      const waited = Date.now() - this.pendingStartAt
      if (waited < START_GRACE_MS) {
        this.status = ArkMeshStatus.CONNECTING
        this.statusMessage = $r('app.string.home_starting_tunnel')
        this.statusDetail = $r('app.string.home_starting_tunnel_desc')
        return
      }
      this.pendingStartAt = 0
      if (this.wantsConnection()) {
        this.autoReconnect($r('app.string.home_reason_no_response', Math.round(waited / 1000)))
        return
      }
    }
    // stopped 状态不参与快照过期判定，并按连接意图处理。
    if (snap.core.state === 'stopped') {
      this.staleHits = 0
      if (this.wantsConnection()) {
        this.reconnectWhenIdle($r('app.string.home_reason_ext_killed'))
      } else {
        this.showNoTunnel($r('app.string.home_disconnected'))
      }
      return
    }
    if (snap.core.state === 'failed') {
      this.showFailure(snap.core)
      return
    }
    // 快照连续过期达到阈值后判定为不可用。
    if (Date.now() - snap.updatedAt > SNAPSHOT_STALE_MS) {
      this.staleHits++
      if (this.staleHits < STALE_FLIP_HITS) {
        return
      }
      const goneSecs: number = Math.round((Date.now() - snap.updatedAt) / 1000)
      const heart: TunnelHeart | null = store.readHeart()
      if (heart !== null && Date.now() - heart.at < HEART_STALE_MS) {
        // 心跳仍有效时保持原状态并显示延迟。
        if (this.status === ArkMeshStatus.CONNECTED || this.status === ArkMeshStatus.CONNECTING) {
          this.statusDetail = $r('app.string.home_status_lagging', goneSecs, heart.pid)
          return
        }
      }
      if (this.wantsConnection()) {
        this.reconnectWhenIdle($r('app.string.home_reason_no_heartbeat', goneSecs))
        return
      }
      this.showNoTunnel($r('app.string.home_tunnel_stopped'),
        $r('app.string.home_tunnel_stopped_desc', goneSecs))
      return
    }

    this.staleHits = 0
    this.pendingStartAt = 0
    const core: GoCoreStatus = snap.core
    if (core.state === 'up') {
      this.cancelReconnectTimer()
      this.status = ArkMeshStatus.CONNECTED
      this.statusMessage = $r('app.string.home_connected')
      this.statusDetail = $r('app.string.home_traffic_in')
      this.failDetail = ''
      this.failExpanded = false
      this.loginUrl = ''
      this.reconnectTries = 0
      this.updateQuality(core)
      const ips: string[] = core.nodeIPs !== undefined ? core.nodeIPs : []
      this.meshIP = ips.length > 0 ? ips[0] : ''
      const rawName: string = core.dnsName !== undefined ? core.dnsName : ''
      // tailscale 给的 DNSName 带结尾点(绝对域名), 展示时去掉
      this.dnsName = rawName.endsWith('.') ? rawName.substring(0, rawName.length - 1) : rawName
      this.onlineCount = core.peersOnline !== undefined ? core.peersOnline : 0
      this.peerTotal = core.peers !== undefined ? core.peers : 0
      // 显示隧道实际使用的出口节点。
      const activeIP: string = core.exitNode !== undefined ? core.exitNode : ''
      if (activeIP === '') {
        this.exitNodeName = ''
      } else {
        const opts: ExitNodeOption[] = core.exitNodes !== undefined ? core.exitNodes : []
        let nm: string = ''
        for (const o of opts) {
          if (o.ip === activeIP) {
            nm = o.name !== undefined ? o.name : ''
            break
          }
        }
        this.exitNodeName = nm !== '' ? nm : activeIP
      }
      return
    }
    // 控制面已注册但 TUN 尚未就绪。
    if (core.state === 'registered') {
      this.status = ArkMeshStatus.CONNECTING
      this.statusMessage = $r('app.string.home_attaching')
      this.statusDetail = $r('app.string.home_attaching_desc')
      this.failDetail = ''
      this.loginUrl = ''
      return
    }

    if (core.state === 'failed') {
      this.showFailure(core)
      return
    }

    this.status = ArkMeshStatus.CONNECTING
    const ms: number = core.elapsedMs !== undefined ? core.elapsedMs : 0
    const elapsedSec: number = Math.round(ms / 1000)
    const hasElapsed: boolean = ms > 1500
    if (core.state === 'boot') {
      // 扩展进程活着, Go 核心还在 dlopen + 运行时初始化
      this.statusMessage = $r('app.string.home_loading_core')
      this.statusDetail = $r('app.string.home_loading_core_desc')
      return
    }
    if (core.state === 'starting') {
      const backend: string = core.backendState !== undefined ? core.backendState : ''
      if (backend === 'NeedsLogin') {
        this.loginUrl = core.authUrl !== undefined ? core.authUrl : ''
        this.statusMessage = $r('app.string.home_login_waiting')
        this.statusDetail = $r('app.string.home_login_waiting_desc')
        return
      }
      this.loginUrl = ''
      this.statusMessage = $r('app.string.home_registering')
      if (hasElapsed && backend !== '') {
        this.statusDetail = $r('app.string.home_registering_backend', backend, elapsedSec)
      } else if (hasElapsed) {
        this.statusDetail = $r('app.string.home_registering_elapsed', elapsedSec)
      } else {
        this.statusDetail = $r('app.string.home_handshaking')
      }
      return
    }
    if (core.state === 'reattaching') {
      this.statusMessage = $r('app.string.home_rebuilding')
      this.statusDetail = hasElapsed
        ? $r('app.string.home_rebuilding_elapsed', elapsedSec) : $r('app.string.home_rebuilding_desc')
      return
    }
    this.statusMessage = $r('app.string.home_starting')
    this.statusDetail = $r('app.string.home_starting_desc')
  }

  private describeAttempt(core: GoCoreStatus): string {
    const lines: string[] = []
    const ms: number = core.elapsedMs !== undefined ? core.elapsedMs : 0
    const backend: string = core.backendState !== undefined && core.backendState !== ''
      ? core.backendState : tr($r('app.string.home_unknown'))
    const kind: string = core.failKind !== undefined ? core.failKind : 'unknown'
    lines.push(tr($r('app.string.home_attempt_summary', backend, Math.round(ms / 1000), kind)))
    const health: string[] = core.health !== undefined ? core.health : []
    for (const h of health) {
      lines.push(tr($r('app.string.home_health_line', h)))
    }
    const logs: string[] = core.logs !== undefined ? core.logs : []
    if (logs.length > 0) {
      const from: number = logs.length > 12 ? logs.length - 12 : 0
      lines.push(tr($r('app.string.home_logs_head', logs.length, logs.length - from)))
      for (let i = from; i < logs.length; i++) {
        lines.push(logs[i])
      }
    }
    return lines.join('\n')
  }

  private describeEventTrail(): string {
    const store = this.statusStore()
    if (store === null) {
      return ''
    }
    const events: string[] = store.readEvents()
    if (events.length === 0) {
      return ''
    }
    const from: number = events.length > 8 ? events.length - 8 : 0
    const tail: string[] = events.slice(from)
    return `${tr($r('app.string.home_trail_head', tail.length))}\n${tail.join('\n')}`
  }

  private wantsConnection(): boolean {
    return storageUtils.getString('wantConnected', '0') === '1'
  }

  private reconnectWhenIdle(reason: ResourceStr): void {
    if (this.pendingStartAt !== 0) {
      const waited = Date.now() - this.pendingStartAt
      if (waited < START_GRACE_MS) {
        this.status = ArkMeshStatus.CONNECTING
        this.statusMessage = $r('app.string.home_starting_tunnel')
        this.statusDetail = $r('app.string.home_starting_tunnel_desc')
        return
      }
      this.pendingStartAt = 0
    }
    this.autoReconnect(reason)
  }

  private autoReconnect(reason: ResourceStr, immediate: boolean = false): void {
    if (this.reconnectTimerId !== -1 || this.pendingStartAt !== 0) {
      return
    }
    const reasonText: string = tr(reason)
    if (this.reconnectTries >= MAX_AUTO_RECONNECT) {
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = $r('app.string.home_reconnect_exhausted')
      this.statusDetail = $r('app.string.home_reconnect_exhausted_desc', this.reconnectTries, reasonText)
      const trail: string = this.describeEventTrail()
      this.failDetail = this.lastStartError === '' ? trail
        : (trail === '' ? this.lastStartError : `${trail}\n${this.lastStartError}`)
      return
    }
    this.reconnectTries++
    this.staleHits = 0
    this.pendingStartAt = 0
    this.failDetail = ''
    this.loginUrl = ''
    this.status = ArkMeshStatus.CONNECTING
    this.statusMessage = $r('app.string.home_auto_reconnecting')
    const baseDelay = immediate ? 0 : Math.min(10000, 1000 * Math.pow(2, this.reconnectTries - 1))
    const delay = baseDelay + (immediate ? 0 : Math.floor(Math.random() * 500))
    this.statusDetail = delay === 0
      ? $r('app.string.home_reconnect_now', reasonText)
      : $r('app.string.home_reconnect_backoff', reasonText, Math.ceil(delay / 1000))
    console.warn(`[HomeView] 自动重连 ${this.reconnectTries}/${MAX_AUTO_RECONNECT}: ${reasonText}, ${delay}ms`)
    this.reconnectTimerId = setTimeout(() => {
      this.reconnectTimerId = -1
      if (!this.wantsConnection()) {
        return
      }
      this.pendingStartAt = Date.now()
      TunnelControl.start()
        .then(() => {
          console.info('[HomeView] 自动重连已拉起扩展进程')
        })
        .catch((e: Error) => {
          this.lastStartError = e.message
          console.warn('[HomeView] 自动重连的启动请求被拒: ' + e.message)
        })
    }, delay)
  }

  private showNoTunnel(msg: ResourceStr, reason: ResourceStr = ''): void {
    if (this.reconnectTimerId !== -1) {
      return
    }
    if (this.pendingStartAt !== 0) {
      const waited: number = Date.now() - this.pendingStartAt
      if (waited < START_GRACE_MS) {
        this.status = ArkMeshStatus.CONNECTING
        this.statusMessage = $r('app.string.home_starting_tunnel')
        this.statusDetail = $r('app.string.home_starting_tunnel_desc')
        return
      }
      const secs: number = Math.round(waited / 1000)
      this.pendingStartAt = 0
      if (this.wantsConnection()) {
        this.autoReconnect($r('app.string.home_reason_no_response', secs))
        return
      }
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = $r('app.string.home_connect_failed')
      this.statusDetail = $r('app.string.home_no_response', secs)
      this.failDetail = this.lastStartError
      this.loginUrl = ''
      return
    }
    this.status = ArkMeshStatus.DISCONNECTED
    this.statusMessage = msg
    this.statusDetail = reason !== '' ? reason : $r('app.string.home_idle_hint')
    this.failDetail = ''
    this.failExpanded = false
    this.loginUrl = ''
    this.meshIP = ''
    this.dnsName = ''
    this.onlineCount = 0
    this.peerTotal = 0
  }

  private statusTone(): Tone {
    switch (this.status) {
      case ArkMeshStatus.CONNECTED:
        return Tone.Ok
      case ArkMeshStatus.CONNECTING:
        return Tone.Accent
      case ArkMeshStatus.ERROR:
        return Tone.Danger
      default:
        return Tone.Neutral
    }
  }

  private statusGlyph(): Resource {
    switch (this.status) {
      case ArkMeshStatus.CONNECTED:
        return Icon.statusOn
      case ArkMeshStatus.ERROR:
        return Icon.statusError
      default:
        return Icon.statusOff
    }
  }

  private errorCardTitle(): ResourceStr {
    if (this.loginUrl !== '') {
      return $r('app.string.home_login_title')
    }
    const message: string = tr(this.statusMessage)
    if (message === tr($r('app.string.home_reconnect_exhausted'))) {
      return $r('app.string.home_reconnect_failed_title')
    }
    return $r('app.string.home_failed_title')
  }

  private connectLabel(): ResourceStr {
    if (this.status === ArkMeshStatus.CONNECTED) {
      return $r('app.string.home_btn_disconnect')
    }
    if (this.status === ArkMeshStatus.CONNECTING) {
      return $r('app.string.home_btn_cancel')
    }
    return $r('app.string.home_btn_connect')
  }

  private connectVariant(): ButtonVariant {
    return this.status === ArkMeshStatus.DISCONNECTED || this.status === ArkMeshStatus.ERROR
      ? ButtonVariant.Primary
      : ButtonVariant.Neutral
  }

  private openLoginUrl(): void {
    if (this.loginUrl === '') {
      return
    }
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
      ctx.openLink(this.loginUrl)
        .catch((err: Error) => {
          console.warn('[HomeView] openLink 未成功, 退回复制: ' + err.message)
          this.copyLoginUrl(true)
        })
    } catch (err) {
      const e = err as BusinessError
      console.warn('[HomeView] openLink 抛异常, 退回复制: ' + e.message)
      this.copyLoginUrl(true)
    }
  }

  private copyLoginUrl(fallback: boolean): void {
    copyText(this.loginUrl)
      .then(() => {
        if (fallback) {
          this.toast($r('app.string.home_login_copy_fallback'))
        } else {
          this.toast($r('app.string.home_copied', tr($r('app.string.home_login_link_label'))))
        }
      })
      .catch((e: Error) => this.toast($r('app.string.home_copy_failed', e.message)))
  }

  private copy(value: string, what: ResourceStr): void {
    if (value === '') {
      return
    }
    copyText(value)
      .then(() => this.toast($r('app.string.home_copied', tr(what))))
      .catch((e: Error) => this.toast($r('app.string.home_copy_failed', e.message)))
  }

  private toast(msg: ResourceStr): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Home] toast 失败: ' + e.message)
    }
  }

  build() {
    Column() {
      // 顶栏固定在滚动区之外, 不随内容滚走。
      Row({ space: Space.sm }) {
        Image($r('app.media.startIcon'))
          .width(Size.logoHero)
          .height(Size.logoHero)
          .borderRadius(Radius.sm)
        Text('ArkMesh')
          .fontSize(Type.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.textPrimary)
      }
      .width('100%')
      .padding({ left: Space.page, right: Space.page, top: Space.md, bottom: Space.lg })

      Scroll() {
      Column({ space: Space.lg }) {

        // ==== 状态主卡片 ====
        Card({ immersive: true }) {
          Column({ space: Space.lg }) {
            Column({ space: Space.md }) {
              if (this.status === ArkMeshStatus.CONNECTING) {
                LoadingProgress()
                  .width(Size.iconStatus)
                  .height(Size.iconStatus)
                  .color(Palette.accentIcon)
              } else {
                SymbolGlyph(this.statusGlyph())
                  .fontSize(Size.iconStatus)
                  .fontColor([toneIcon(this.statusTone())])
                  .scale({
                    x: this.status === ArkMeshStatus.CONNECTED ? 1.06 : 1,
                    y: this.status === ArkMeshStatus.CONNECTED ? 1.06 : 1
                  })
                  .animation({
                    duration: this.reduceMotion ? 0 : 260,
                    curve: curves.responsiveSpringMotion()
                  })
              }
              Column({ space: Space.xs }) {
                Text(this.statusMessage)
                  .fontSize(Type.title)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Palette.textPrimary)
                  .textAlign(TextAlign.Center)
                if (this.statusDetail !== '') {
                  Text(this.statusDetail)
                    .fontSize(Type.caption)
                    .fontColor(Palette.textSecondary)
                    .textAlign(TextAlign.Center)
                    .lineHeight(Type.captionLine)
                    .copyOption(this.status === ArkMeshStatus.ERROR ? CopyOptions.LocalDevice : CopyOptions.None)
                }
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)

            ActionButton({
              label: this.connectLabel(),
              variant: this.connectVariant(),
              symbol: this.status === ArkMeshStatus.DISCONNECTED || this.status === ArkMeshStatus.ERROR
                ? Icon.statusOn : Icon.statusOff,
              action: (): void => this.connect()
            })
          }
          .width('100%')
        }

        // ==== 等待浏览器登录 ====
        if (this.loginUrl !== '') {
          Card() {
            Column({ space: Space.md }) {
              SectionHead({
                title: $r('app.string.home_login_title'),
                desc: $r('app.string.home_login_card_desc')
              })
              ActionButton({
                label: $r('app.string.home_open_in_browser'),
                variant: ButtonVariant.Primary,
                symbol: Icon.server,
                action: (): void => this.openLoginUrl()
              })
              ActionButton({
                label: $r('app.string.home_copy_login_link'),
                variant: ButtonVariant.Neutral,
                symbol: Icon.copy,
                action: (): void => this.copyLoginUrl(false)
              })
              Text(this.loginUrl)
                .fontSize(Type.micro)
                .fontColor(Palette.textTertiary)
                .lineHeight(Type.microLine)
                .width('100%')
                .copyOption(CopyOptions.LocalDevice)
            }
            .width('100%')
          }
        }

        if (this.status === ArkMeshStatus.ERROR) {
          Card() {
            Row({ space: Space.sm }) {
              SymbolGlyph(Icon.statusError)
                .fontSize(Size.iconAction)
                .fontColor([Palette.danger])
              Column({ space: Space.xxs }) {
                Text(this.errorCardTitle())
                  .fontSize(Type.body)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Palette.textPrimary)
                Text(this.loginUrl !== ''
                  ? $r('app.string.home_login_hint')
                  : $r('app.string.home_failed_hint'))
                  .fontSize(Type.caption)
                  .fontColor(Palette.textSecondary)
                  .lineHeight(Type.captionLine)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)

            ActionButton({
              label: $r('app.string.home_view_diag'),
              variant: ButtonVariant.Neutral,
              symbol: Icon.diagnostics,
              action: (): void => {
                markHomeReturn()
                requestDiagnostics()
                this.activeTab = 2
              }
            })

            if (this.failDetail !== '') {
              Row({ space: Space.xs }) {
                Text(this.failExpanded ? $r('app.string.home_detail_hide') : $r('app.string.home_detail_show'))
                  .fontSize(Type.caption)
                  .fontColor(Palette.accentText)
                  .onClick(() => {
                    this.failExpanded = !this.failExpanded
                  })
                SymbolGlyph(this.failExpanded ? Icon.eyeSlash : Icon.eye)
                  .fontSize(Size.iconInline)
                  .fontColor([toneIcon(Tone.Accent)])
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)

              if (this.failExpanded) {
                Column({ space: Space.xs }) {
                  Text(this.failDetail)
                    .fontSize(Type.micro)
                    .fontColor(Palette.textSecondary)
                    .fontFamily('monospace')
                    .width('100%')
                    .copyOption(CopyOptions.LocalDevice)
                  ActionButton({
                    label: $r('app.string.home_detail_copy'),
                    variant: ButtonVariant.Neutral,
                    symbol: Icon.copy,
                    action: (): void => this.copy(this.failDetail, $r('app.string.home_detail_label'))
                  })
                }
                .width('100%')
              }
            }
          }
        }

        // ==== 连接信息 ====
        if (this.status === ArkMeshStatus.CONNECTED) {
          Card() {
            SectionHead({ title: $r('app.string.home_conn_info'), desc: $r('app.string.home_conn_info_desc') })
            KeyValueRow({
              label: $r('app.string.home_local_ip'),
              value: this.meshIP !== '' ? this.meshIP : $r('app.string.home_unassigned'),
              copyable: this.meshIP !== '',
              onCopy: (): void => this.copy(this.meshIP, $r('app.string.home_local_ip'))
            })
            if (this.dnsName !== '') {
              KeyValueRow({
                label: $r('app.string.home_device_domain'),
                value: this.dnsName,
                copyable: true,
                onCopy: (): void => this.copy(this.dnsName, $r('app.string.home_device_domain'))
              })
            }
            Divider().color(Palette.divider).strokeWidth(0.5)
            KeyValueRow({
              label: $r('app.string.home_online_nodes'),
              value: `${this.onlineCount} / ${this.peerTotal}`,
              arrow: true,
              onTap: (): void => {
                markHomeReturn()
                this.activeTab = 1
              }
            })
            KeyValueRow({
              label: $r('app.string.home_exit_node'),
              value: this.exitNodeName !== '' ? this.exitNodeName : $r('app.string.home_exit_off'),
              valueTone: this.exitNodeName !== '' ? Tone.Accent : Tone.Neutral,
              arrow: true,
              onTap: (): void => {
                markHomeReturn()
                this.activeTab = 1
              }
            })
          }
        }

        if (this.status === ArkMeshStatus.CONNECTED) {
          Card() {
            SectionHead({
              title: $r('app.string.quality_title'),
              desc: this.qualityIssue ? $r('app.string.quality_issue_hint') : $r('app.string.quality_desc')
            })
            KeyValueRow({ label: $r('app.string.quality_path'), value: this.qualityPath })
            KeyValueRow({ label: $r('app.string.quality_latency_label'), value: this.qualityLatency })
            KeyValueRow({ label: $r('app.string.card_download'), value: this.downloadSpeed })
            KeyValueRow({ label: $r('app.string.card_upload'), value: this.uploadSpeed })
            KeyValueRow({ label: $r('app.string.quality_session'), value: this.sessionTraffic })
            KeyValueRow({
              label: $r('app.string.quality_dns_label'),
              value: this.qualityDns,
              valueTone: this.qualityIssue ? Tone.Warn : Tone.Neutral
            })
            KeyValueRow({ label: $r('app.string.quality_handshake'), value: this.qualityHandshake })
            KeyValueRow({ label: $r('app.string.quality_routes'), value: `${this.routeCount}` })
            ActionButton({
              label: $r('app.string.quality_ask_advisor'),
              variant: ButtonVariant.Neutral,
              symbol: Icon.diagnostics,
              action: (): void => {
                markHomeReturn()
                requestAdvisor()
                this.activeTab = 2
              }
            })
          }
        }

        if (!this.configured()) {
          Card() {
            SectionHead({
              title: $r('app.string.home_no_server_title'),
              desc: $r('app.string.home_no_server_desc'),
            })
            ActionButton({
              label: $r('app.string.home_go_settings'),
              variant: ButtonVariant.Primary,
              symbol: Icon.tabSettings,
              action: (): void => {
                markHomeReturn()
                requestConnection()
                this.activeTab = 2
              }
            })
          }
        }

        // ==== 已连接时的一行安全提示 ====
        if (this.status === ArkMeshStatus.CONNECTED) {
          Row({ space: Space.sm }) {
            SymbolGlyph(Icon.secure)
              .fontSize(Size.iconInline)
              .fontColor([toneIcon(Tone.Ok)])
            Text($r('app.string.home_e2e_on'))
              .fontSize(Type.micro)
              .fontColor(Palette.textTertiary)
              .layoutWeight(1)
            StatusDot({ tone: Tone.Ok })
          }
          .width('100%')
          .padding({ left: Space.xs, right: Space.xs })
          .alignItems(VerticalAlign.Center)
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
    .backgroundColor(Palette.page)
  }
}
