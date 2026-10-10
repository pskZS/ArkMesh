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
import { BusinessError } from '@kit.BasicServicesKit'
import { Card, SectionHead, ActionButton, KeyValueRow, StatusDot, ButtonVariant } from '../common/Components'
import { Palette, Type, Space, Radius, Size, Icon, Tone, toneIcon } from '../common/Theme'
import { copyText } from '../common/Clipboard'
import { requestDiagnostics } from '../common/UiBus'

const START_GRACE_MS = 60000

const STALE_FLIP_HITS = 2

const MAX_AUTO_RECONNECT = 3

@Component
export struct HomeView {
  @Link @Watch('onTabChange') activeTab: number
  @State status: ArkMeshStatus = ArkMeshStatus.DISCONNECTED
  @State statusMessage: string = '未连接'
  @State statusDetail: string = ''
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
  private statusTimerId: number = -1
  private pendingStartAt: number = 0
  private staleHits: number = 0
  private reconnectTries: number = 0
  private store: TunnelStatusStore | null = null

  aboutToAppear() {
    this.loadConfig()
    this.startStatusPolling()
  }

  aboutToDisappear() {
    if (this.statusTimerId !== -1) {
      clearTimeout(this.statusTimerId)
      this.statusTimerId = -1
    }
  }

  loadConfig() {
    this.serverUrl = storageUtils.getString('serverUrl', '')
    this.authKey = storageUtils.getString('authKey', '')
    this.exitNodeName = TunnelControl.exitNodeName()
  }

  private configured(): boolean {
    return this.serverUrl !== '' && this.authKey !== ''
  }

  connect() {
    if (this.status === ArkMeshStatus.CONNECTED || this.status === ArkMeshStatus.CONNECTING) {
      this.stopTunnel()
      return
    }
    if (!this.configured()) {
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = '还没有配置'
      this.statusDetail = '请先在"设置"里填写控制面地址和预授权密钥'
      return
    }
    this.status = ArkMeshStatus.CONNECTING
    this.statusMessage = '正在连接'
    this.statusDetail = '正在与服务器握手, 通常需要十几秒'
    this.failDetail = ''
    this.failExpanded = false
    this.loginUrl = ''
    this.reconnectTries = 0
    this.pendingStartAt = Date.now()
    storageUtils.setString('wantConnected', '1')
    TunnelControl.start()
      .then(() => {
        console.info('[GoTunnel] VPN 扩展已启动(goTunnel 模式)')
      })
      .catch((e: Error) => {
        this.status = ArkMeshStatus.ERROR
        this.statusMessage = '连接失败'
        this.statusDetail = e.message
        this.pendingStartAt = 0
        console.error('[GoTunnel] VPN 扩展启动失败: ' + e.message)
      })
  }

  stopTunnel() {
    this.pendingStartAt = 0
    this.reconnectTries = 0
    storageUtils.setString('wantConnected', '0')
    this.statusMessage = '正在断开'
    this.statusDetail = '正在通知扩展进程释放隧道'
    TunnelControl.stop()
      .then(() => {
        console.info('[GoTunnel] 已请求停止 VPN 扩展')
      })
      .catch((e: Error) => {
        this.status = ArkMeshStatus.ERROR
        this.statusMessage = '断开失败'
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

  private scheduleNext(): void {
    if (this.statusTimerId !== -1) {
      return
    }
    const delay: number = this.status === ArkMeshStatus.CONNECTING ? 2000 : 4000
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
      this.loadConfig()
      this.refreshTunnelStatus()
    }
  }

  refreshTunnelStatus(): void {
    const store = this.statusStore()
    if (store === null) {
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null) {
      this.staleHits = 0
      this.showNoTunnel('未连接')
      return
    }
    if (snap.core.state === 'stopped') {
      this.staleHits = 0
      if (this.wantsConnection()) {
        this.autoReconnect('隧道进程被系统结束')
      } else {
        this.showNoTunnel('已断开')
      }
      return
    }
    if (Date.now() - snap.updatedAt > SNAPSHOT_STALE_MS) {
      this.staleHits++
      if (this.staleHits < STALE_FLIP_HITS) {
        return
      }
      const goneSecs: number = Math.round((Date.now() - snap.updatedAt) / 1000)
      const heart: TunnelHeart | null = store.readHeart()
      if (heart !== null && Date.now() - heart.at < HEART_STALE_MS) {
        if (this.status === ArkMeshStatus.CONNECTED || this.status === ArkMeshStatus.CONNECTING) {
          this.statusDetail = `状态刷新已延迟 ${goneSecs}s(后台进程仍在, pid=${heart.pid})`
          return
        }
      }
      if (this.wantsConnection()) {
        this.autoReconnect(`隧道进程 ${goneSecs}s 无心跳`)
        return
      }
      this.showNoTunnel('隧道已停止',
        `后台隧道进程 ${goneSecs}s 没有更新状态也没有心跳, 进程已经不在了; 重新点连接即可恢复`)
      return
    }

    this.staleHits = 0
    this.pendingStartAt = 0
    const core: GoCoreStatus = snap.core
    if (core.state === 'up') {
      this.status = ArkMeshStatus.CONNECTED
      this.statusMessage = '已连接'
      this.statusDetail = '流量已进入你的私有网络'
      this.failDetail = ''
      this.failExpanded = false
      this.loginUrl = ''
      this.reconnectTries = 0
      const ips: string[] = core.nodeIPs !== undefined ? core.nodeIPs : []
      this.meshIP = ips.length > 0 ? ips[0] : ''
      const rawName: string = core.dnsName !== undefined ? core.dnsName : ''
      // tailscale 给的 DNSName 带结尾点(绝对域名), 展示时去掉
      this.dnsName = rawName.endsWith('.') ? rawName.substring(0, rawName.length - 1) : rawName
      this.onlineCount = core.peersOnline !== undefined ? core.peersOnline : 0
      this.peerTotal = core.peers !== undefined ? core.peers : 0
      // 首页显示"隧道真正在用的出口", 不是设置里选的那个: 选完要重连才生效,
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
    // 控制面注册完了、IP 拿到了, 但设备流量还没接进隧道(建隧第 1 步与第 3 步之间)。
    if (core.state === 'registered') {
      this.status = ArkMeshStatus.CONNECTING
      this.statusMessage = '正在接入设备流量'
      this.statusDetail = '设备已在网络上注册完成, 正在把本机流量接进隧道'
      this.failDetail = ''
      this.loginUrl = ''
      return
    }

    if (core.state === 'failed') {
      const kind: string = core.failKind !== undefined ? core.failKind : 'unknown'
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = kind === 'needs_login' ? '需要完成登录' : '连接失败'
      this.statusDetail = core.error !== undefined && core.error !== '' ? core.error : '隧道未能建立'
      this.loginUrl = kind === 'needs_login' && core.authUrl !== undefined ? core.authUrl : ''
      const attempt: string = this.describeAttempt(core)
      const trail: string = this.describeEventTrail()
      this.failDetail = trail === '' ? attempt : `${attempt}\n${trail}`
      return
    }

    this.status = ArkMeshStatus.CONNECTING
    const ms: number = core.elapsedMs !== undefined ? core.elapsedMs : 0
    const waited: string = ms > 1500 ? `已用 ${Math.round(ms / 1000)}s` : ''
    if (core.state === 'boot') {
      // 扩展进程活着, Go 核心还在 dlopen + 运行时初始化
      this.statusMessage = '正在加载核心'
      this.statusDetail = '首次安装后这一趟最慢, 请稍候'
      return
    }
    if (core.state === 'starting') {
      const backend: string = core.backendState !== undefined ? core.backendState : ''
      this.statusMessage = '正在注册设备'
      if (waited !== '' && backend !== '') {
        this.statusDetail = `与服务器握手中, 服务端状态 ${backend}, ${waited}`
      } else if (waited !== '') {
        this.statusDetail = `正在与服务器握手, ${waited}`
      } else {
        this.statusDetail = '正在与服务器握手, 通常需要十几秒'
      }
      return
    }
    if (core.state === 'reattaching') {
      this.statusMessage = '正在重建隧道'
      this.statusDetail = waited !== '' ? `把设备流量接进隧道, ${waited}` : '把设备流量接进隧道'
      return
    }
    this.statusMessage = '正在启动'
    this.statusDetail = '扩展进程已就绪, 等待隧道建立'
  }

  // 一键复制交回来的东西。
  private describeAttempt(core: GoCoreStatus): string {
    const lines: string[] = []
    const ms: number = core.elapsedMs !== undefined ? core.elapsedMs : 0
    const backend: string = core.backendState !== undefined ? core.backendState : '(未知)'
    const kind: string = core.failKind !== undefined ? core.failKind : 'unknown'
    lines.push(`后端状态=${backend} 用时=${Math.round(ms / 1000)}s 失败种类=${kind}`)
    const health: string[] = core.health !== undefined ? core.health : []
    for (const h of health) {
      lines.push(`健康告警: ${h}`)
    }
    const logs: string[] = core.logs !== undefined ? core.logs : []
    if (logs.length > 0) {
      const from: number = logs.length > 12 ? logs.length - 12 : 0
      lines.push(`--- 核心日志(共 ${logs.length} 行, 显示最后 ${logs.length - from} 行) ---`)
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
    return `--- 事件流水(最后 ${tail.length} 条) ---\n${tail.join('\n')}`
  }

  private wantsConnection(): boolean {
    return storageUtils.getString('wantConnected', '0') === '1'
  }

  private autoReconnect(reason: string): void {
    if (this.reconnectTries >= MAX_AUTO_RECONNECT) {
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = '隧道反复中断'
      this.statusDetail = `已自动重连 ${this.reconnectTries} 次仍未挂上(${reason}), ` +
        '先跑诊断, 或到设置里确认服务器地址与密钥'
      const trail: string = this.describeEventTrail()
      this.failDetail = trail
      return
    }
    this.reconnectTries++
    this.staleHits = 0
    this.pendingStartAt = Date.now()
    this.failDetail = ''
    this.loginUrl = ''
    this.status = ArkMeshStatus.CONNECTING
    this.statusMessage = '正在自动重连'
    this.statusDetail = `隧道中断了(${reason}), 正在自动重连 第 ${this.reconnectTries}/${MAX_AUTO_RECONNECT} 次`
    console.warn(`[HomeView] 自动重连 ${this.reconnectTries}/${MAX_AUTO_RECONNECT}: ${reason}`)
    TunnelControl.start()
      .then(() => {
        console.info('[HomeView] 自动重连已拉起扩展进程')
      })
      .catch((e: Error) => {
        this.status = ArkMeshStatus.ERROR
        this.statusMessage = '自动重连失败'
        this.statusDetail = e.message
        this.pendingStartAt = 0
      })
  }

  private showNoTunnel(msg: string, reason: string = ''): void {
    if (this.pendingStartAt !== 0) {
      const waited: number = Date.now() - this.pendingStartAt
      if (waited < START_GRACE_MS) {
        this.status = ArkMeshStatus.CONNECTING
        this.statusMessage = '正在启动隧道'
        this.statusDetail = '正在拉起后台扩展进程'
        return
      }
      const secs: number = Math.round(waited / 1000)
      this.pendingStartAt = 0
      this.status = ArkMeshStatus.ERROR
      this.statusMessage = '连接失败'
      this.statusDetail = `后台隧道进程 ${secs}s 内没有响应, 这次没能拉起。请再点一次连接; ` +
        '若反复如此, 先看诊断里"核心/网络检测"两项'
      this.failDetail = ''
      this.loginUrl = ''
      return
    }
    this.status = ArkMeshStatus.DISCONNECTED
    this.statusMessage = msg
    this.statusDetail = reason !== '' ? reason : '连接后可以访问私有网络里的其他设备'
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

  private errorCardTitle(): string {
    if (this.loginUrl !== '') {
      return '这台服务器要求浏览器登录'
    }
    if (this.statusMessage === '隧道反复中断' || this.statusMessage === '自动重连失败') {
      return '隧道断了, 自动重连也没接上'
    }
    return '连接没有成功'
  }

  private connectLabel(): string {
    if (this.status === ArkMeshStatus.CONNECTED) {
      return '断开连接'
    }
    if (this.status === ArkMeshStatus.CONNECTING) {
      return '取消连接'
    }
    return '连接'
  }

  private connectVariant(): ButtonVariant {
    return this.status === ArkMeshStatus.DISCONNECTED || this.status === ArkMeshStatus.ERROR
      ? ButtonVariant.Primary
      : ButtonVariant.Neutral
  }

  private copy(value: string, what: string): void {
    if (value === '') {
      return
    }
    copyText(value)
      .then(() => this.toast(`${what}已复制`))
      .catch((e: Error) => this.toast('复制失败: ' + e.message))
  }

  private toast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Home] toast 失败: ' + e.message)
    }
  }

  build() {
    Column() {
      Row({ space: Space.sm }) {
        Image($r('app.media.startIcon'))
          .width(Size.iconHero)
          .height(Size.iconHero)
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
        Card() {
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
                  ? '把登录链接复制到任意浏览器里完成登录, 再回到本页看状态。'
                  : '先跑一遍诊断, 能分清是地址填错了、网络不通, 还是核心没跑起来。')
                  .fontSize(Type.caption)
                  .fontColor(Palette.textSecondary)
                  .lineHeight(Type.captionLine)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)

            if (this.loginUrl !== '') {
              ActionButton({
                label: '复制登录链接',
                variant: ButtonVariant.Primary,
                symbol: Icon.copy,
                action: (): void => this.copy(this.loginUrl, '登录链接')
              })
            }

            ActionButton({
              label: '查看诊断',
              variant: ButtonVariant.Neutral,
              symbol: Icon.diagnostics,
              action: (): void => {
                requestDiagnostics()
                this.activeTab = 2
              }
            })

            if (this.failDetail !== '') {
              Row({ space: Space.xs }) {
                Text(this.failExpanded ? '收起失败细节' : '查看失败细节')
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
                    label: '复制细节',
                    variant: ButtonVariant.Neutral,
                    symbol: Icon.copy,
                    action: (): void => this.copy(this.failDetail, '失败细节')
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
            SectionHead({ title: '连接信息', desc: '点一下带复制图标的行可以直接复制。' })
            KeyValueRow({
              label: '本机 IP',
              value: this.meshIP !== '' ? this.meshIP : '未分配',
              copyable: this.meshIP !== '',
              onCopy: (): void => this.copy(this.meshIP, '本机 IP ')
            })
            if (this.dnsName !== '') {
              KeyValueRow({
                label: '设备域名',
                value: this.dnsName,
                copyable: true,
                onCopy: (): void => this.copy(this.dnsName, '设备域名')
              })
            }
            Divider().color(Palette.divider).strokeWidth(0.5)
            KeyValueRow({
              label: '在线节点',
              value: `${this.onlineCount} / ${this.peerTotal}`,
              arrow: true,
              onTap: (): void => {
                this.activeTab = 1
              }
            })
            KeyValueRow({
              label: '出口节点',
              value: this.exitNodeName !== '' ? this.exitNodeName : '未启用',
              valueTone: this.exitNodeName !== '' ? Tone.Accent : Tone.Neutral,
              arrow: true,
              onTap: (): void => {
                this.activeTab = 1
              }
            })
          }
        }

        if (!this.configured()) {
          Card() {
            SectionHead({
              title: '还没有配置服务器',
              desc: '填写自建控制面的地址和预授权密钥之后才能连接。'
            })
            ActionButton({
              label: '去设置',
              variant: ButtonVariant.Primary,
              symbol: Icon.tabSettings,
              action: (): void => {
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
            Text('端到端加密已启用, 流量只在你的设备之间直连')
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
