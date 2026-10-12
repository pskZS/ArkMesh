import {
  TunnelStatusStore,
  TunnelSnapshot,
  GoCoreStatus,
  GoPeer,
  GoPing,
  ExitNodeOption
} from '../core/TunnelStatusStore'
import { TunnelControl } from '../core/TunnelControl'
import { textOf, tr } from '../common/Locale'
import { BusinessError } from '@kit.BasicServicesKit'
import { Card, SectionHead, InlineAction, StatusDot, EmptyState } from '../common/Components'
import { Palette, Type, Space, Radius, Size, Icon, Tone, toneColor } from '../common/Theme'
import { copyText } from '../common/Clipboard'

const BUSY_TIMEOUT_MS = 120000

interface MergedPeer {
  name: string
  online: boolean
  ips: string[]
}

@Component
struct ExitRow {
  @Prop title: ResourceStr = ''
  @Prop subtitle: ResourceStr = ''
  @Prop selected: boolean = false
  onSelect: () => void = () => {
  }

  build() {
    Row({ space: Space.md }) {
      Column({ space: Space.xxs }) {
        Text(this.title)
          .fontSize(Type.body)
          .fontColor(Palette.textPrimary)
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontSize(Type.micro)
            .fontColor(Palette.textQuaternary)
            .lineHeight(Type.microLine)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.selected) {
        SymbolGlyph(Icon.pass)
          .fontSize(Size.iconAction)
          .fontColor([Palette.accentIcon])
      }
    }
    .width('100%')
    .padding(Space.md)
    .backgroundColor(Palette.card)
    .borderRadius(Radius.md)
    .border({ width: 1, color: this.selected ? Palette.accent : Palette.divider })
    .constraintSize({ minHeight: Size.touchTarget })
    .alignItems(VerticalAlign.Center)
    .accessibilityText(`${this.title} ${tr(this.selected ? $r('app.string.node_selected') : $r('app.string.node_unselected'))}`)
    .onClick(() => this.onSelect())
  }
}

@Component
struct PeerRow {
  @Prop name: string = ''
  @Prop online: boolean = false
  @Prop address: string = ''
  @Prop path: ResourceStr = ''
  onCopy: () => void = () => {
  }

  build() {
    Row({ space: Space.md }) {
      StatusDot({ tone: this.online ? Tone.Ok : Tone.Neutral })
      Column({ space: Space.xxs }) {
        Text(this.name)
          .fontSize(Type.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(Palette.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.address !== '') {
          Text(this.address)
            .fontSize(Type.micro)
            .fontColor(Palette.textTertiary)
            .lineHeight(Type.microLine)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Column({ space: Space.xxs }) {
        Text(this.online ? $r('app.string.node_online') : $r('app.string.node_offline'))
          .fontSize(Type.caption)
          .fontColor(toneColor(this.online ? Tone.Ok : Tone.Neutral))
        if (this.path !== '') {
          Text(this.path)
            .fontSize(Type.micro)
            .fontColor(Palette.textTertiary)
            .lineHeight(Type.microLine)
        }
      }
      .alignItems(HorizontalAlign.End)
      SymbolGlyph(Icon.copy)
        .fontSize(Size.iconInline)
        .fontColor([Palette.iconTertiary])
    }
    .width('100%')
    .padding(Space.md)
    .backgroundColor(Palette.field)
    .borderRadius(Radius.md)
    .constraintSize({ minHeight: Size.touchTarget })
    .alignItems(VerticalAlign.Center)
    .accessibilityText(`${this.name} ${tr(this.online ? $r('app.string.node_online') : $r('app.string.node_offline'))} ${this.address} ${this.path}`)
    .onClick(() => this.onCopy())
  }
}

@Component
export struct NodesView {
  @Prop @Watch('onTabVisible') tabVisible: boolean = false
  @State peers: GoPeer[] = []
  @State pathPings: GoPing[] = []
  @State exitOptions: ExitNodeOption[] = []
  @State activeExit: string = ''
  @State tunnelUp: boolean = false
  @State chosenIP: string = ''
  @State chosenName: string = ''
  @State busy: boolean = false
  @State searchQuery: string = ''
  @State dataAgeSec: number = 0
  private pollTimerId: number = -1
  private busyTimerId: number = -1
  private busyDeadline: number = 0
  private busySawRestart: boolean = false
  private lastCoreState: string = ''
  private lastCoreError: string = ''
  private store: TunnelStatusStore | null = null

  aboutToAppear() {
    this.chosenIP = TunnelControl.exitNodeIP()
    this.chosenName = TunnelControl.exitNodeName()
    this.refresh()
    this.startPoll()
  }

  aboutToDisappear() {
    this.stopBusyPoll()
    this.stopPoll()
    this.busy = false
    this.busySawRestart = false
  }

  onTabVisible() {
    if (this.tabVisible) {
      this.refresh()
      this.chosenIP = TunnelControl.exitNodeIP()
      this.chosenName = TunnelControl.exitNodeName()
      this.startPoll()
    } else {
      // 离开这一页就停定时器: 概览页自己管自己的状态轮询, 两边不必同时读文件。
      this.stopPoll()
    }
  }

  // 与扩展写快照同频(2s)读一次本地小文件; 页面不可见时由 stopPoll 停掉。
  private startPoll(): void {
    if (this.pollTimerId !== -1) {
      return
    }
    this.pollTimerId = setInterval(() => {
      this.refresh()
    }, 2000)
  }

  private stopPoll(): void {
    if (this.pollTimerId !== -1) {
      clearInterval(this.pollTimerId)
      this.pollTimerId = -1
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
      console.warn('[Nodes] 拿不到 filesDir: ' + e.message)
      return null
    }
    return this.store
  }

  refresh(fromUser: boolean = false) {
    const store = this.statusStore()
    if (store === null) {
      return
    }
    const snap: TunnelSnapshot | null = store.read()
    if (snap === null) {
      this.lastCoreState = ''
      this.lastCoreError = ''
      this.tunnelUp = false
      this.dataAgeSec = 0
      this.peers = []
      this.pathPings = []
      this.exitOptions = []
      this.activeExit = ''
      return
    }
    this.lastCoreState = snap.core.state
    this.lastCoreError = snap.core.error !== undefined ? snap.core.error : ''
    this.dataAgeSec = Math.round((Date.now() - snap.updatedAt) / 1000)
    if (snap.core.state !== 'up') {
      this.tunnelUp = false
      this.peers = []
      this.pathPings = []
      this.exitOptions = []
      this.activeExit = ''
      return
    }
    const core: GoCoreStatus = snap.core
    this.tunnelUp = true
    this.peers = core.peerList !== undefined ? core.peerList : []
    this.pathPings = core.pathPings !== undefined ? core.pathPings : []
    this.exitOptions = core.exitNodes !== undefined ? core.exitNodes : []
    this.activeExit = core.exitNode !== undefined ? core.exitNode : ''
    if (fromUser) {
      this.toast(this.peers.length > 0
        ? $r('app.string.node_updated_count', this.peers.length)
        : $r('app.string.node_updated_none'))
    }
  }

  private pathText(m: MergedPeer): ResourceStr {
    for (const g of this.pathPings) {
      if (m.ips.indexOf(g.target) < 0) {
        continue
      }
      if (!g.ok) {
        return $r('app.string.node_path_unknown')
      }
      const via: string = g.via !== undefined ? g.via : ''
      if (via.indexOf('direct') === 0) {
        return $r('app.string.node_path_direct', g.latencyMs)
      }
      if (via.indexOf('derp') === 0) {
        return $r('app.string.node_path_derp', g.latencyMs)
      }
      return $r('app.string.node_path_reachable', g.latencyMs)
    }
    return ''
  }

  private mergedPeers(): MergedPeer[] {
    const out: MergedPeer[] = []
    for (const p of this.peers) {
      const key: string = (p.name !== undefined && p.name !== '') ? p.name : p.ip
      let hit: MergedPeer | null = null
      for (const m of out) {
        if (m.name === key) {
          hit = m
          break
        }
      }
      if (hit === null) {
        const m: MergedPeer = { name: key, online: p.online, ips: [p.ip] }
        out.push(m)
      } else {
        if (hit.ips.indexOf(p.ip) < 0) {
          hit.ips.push(p.ip)
        }
        hit.online = hit.online || p.online
      }
    }
    for (const m of out) {
      m.ips.sort((a: string, b: string): number =>
        (a.indexOf(':') >= 0 ? 1 : 0) - (b.indexOf(':') >= 0 ? 1 : 0))
    }
    return out
  }

  private filteredPeers(): MergedPeer[] {
    const all: MergedPeer[] = this.mergedPeers()
    const q = this.searchQuery.trim().toLowerCase()
    if (q === '') {
      return all
    }
    return all.filter((m: MergedPeer): boolean =>
      m.name.toLowerCase().indexOf(q) >= 0 || m.ips.join(' ').toLowerCase().indexOf(q) >= 0)
  }

  private onlineCount(): number {
    let n = 0
    for (const m of this.mergedPeers()) {
      if (m.online) {
        n++
      }
    }
    return n
  }

  private startBusyPoll() {
    this.stopBusyPoll()
    this.busyTimerId = setInterval(() => {
      this.busyTick()
    }, 3000)
  }

  private busyTick() {
    this.refresh()
    const st = this.lastCoreState
    if (st !== 'up') {
      this.busySawRestart = true
    }
    if (st === 'failed') {
      this.finishBusy(this.lastCoreError !== '' ? this.lastCoreError : $r('app.string.node_reconnect_failed'))
    } else if (st === 'up' && this.busySawRestart) {
      this.finishBusy('')
    } else if (Date.now() > this.busyDeadline) {
      this.finishBusy($r('app.string.node_reconnect_timeout'))
    }
  }

  private finishBusy(errMsg: ResourceStr) {
    this.stopBusyPoll()
    this.busy = false
    this.busySawRestart = false
    this.refresh()
    if (errMsg === '') {
      this.toast(this.chosenIP === ''
        ? $r('app.string.node_exit_cleared_reconnected')
        : $r('app.string.node_switched_to', this.chosenName !== '' ? this.chosenName : this.chosenIP))
    } else {
      this.toast(errMsg)
    }
  }

  private stopBusyPoll() {
    if (this.busyTimerId !== -1) {
      clearInterval(this.busyTimerId)
      this.busyTimerId = -1
    }
  }

  private chooseExit(ip: string, name: string) {
    if (this.busy || ip === this.chosenIP) {
      return
    }
    TunnelControl.setExitNode(ip, name)
    this.chosenIP = ip
    this.chosenName = name

    if (!this.tunnelUp) {
      this.toast(ip === '' ? $r('app.string.node_exit_cleared_next')
        : $r('app.string.node_exit_chosen_next', name !== '' ? name : ip))
      return
    }

    this.busy = true
    this.busySawRestart = false
    this.busyDeadline = Date.now() + BUSY_TIMEOUT_MS
    this.startBusyPoll()
    this.toast(ip === '' ? $r('app.string.node_exit_closing')
        : $r('app.string.node_exit_switching', name !== '' ? name : ip))
    TunnelControl.start()
      .then(() => {
        // 扩展已拉起, 但注册还没完; 何时收尾交给 busyTick 看快照状态决定。
        console.info(`[Nodes] 扩展已按出口节点 ${ip !== '' ? ip : '(无)'} 重新拉起, 等待注册完成`)
      })
      .catch((e: Error) => {
        // 扩展进程都没拉起来, 不必再等轮询。
        this.finishBusy($r('app.string.node_restart_failed', e.message))
        console.error('[Nodes] 重启隧道失败: ' + e.message)
      })
  }

  private copyPeer(m: MergedPeer): void {
    if (m.ips.length === 0) {
      return
    }
    copyText(m.ips[0])
      .then(() => this.toast($r('app.string.node_addr_copied', m.name)))
      .catch((e: Error) => this.toast($r('app.string.home_copy_failed', e.message)))
  }


  private toast(msg: ResourceStr): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2500 })
    } catch (err) {
      const e = err as BusinessError
      console.error('[Nodes] toast 失败: ' + e.message)
    }
  }

  build() {
    Column() {
        // 顶栏(吸顶)
        Row() {
          Column({ space: Space.xxs }) {
            Text($r('app.string.tab_nodes'))
              .fontSize(Type.title)
              .fontWeight(FontWeight.Bold)
              .fontColor(Palette.textPrimary)
            if (this.tunnelUp) {
              Text($r('app.string.node_auto_refresh', this.dataAgeSec))
                .fontSize(Type.micro)
                .fontColor(this.dataAgeSec > 8 ? Palette.warn : Palette.textTertiary)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          InlineAction({
            label: $r('app.string.node_refresh'),
            symbol: Icon.refresh,
            busy: this.busy,
            action: (): void => this.refresh(true)
          })
        }
        .width('100%')
        .padding({ left: Space.page, right: Space.page, top: Space.md, bottom: Space.lg })
        .alignItems(VerticalAlign.Center)

      Scroll() {
      Column({ space: Space.lg }) {

        // ==== 出口节点 ====
        Card() {
          SectionHead({
            title: $r('app.string.home_exit_node'),
            desc: $r('app.string.node_exit_desc')
          })

          Row({ space: Space.sm }) {
            Text($r('app.string.node_exit_active'))
              .fontSize(Type.caption)
              .fontColor(Palette.textSecondary)
            Blank()
            StatusDot({ tone: this.activeExit !== '' ? Tone.Ok : Tone.Neutral })
            Text(this.activeExit !== '' ? this.activeExit : $r('app.string.home_exit_off'))
              .fontSize(Type.caption)
              .fontColor(this.activeExit !== '' ? Palette.textPrimary : Palette.textTertiary)
          }
          .width('100%')
          .padding(Space.md)
          .backgroundColor(Palette.field)
          .borderRadius(Radius.md)
          .alignItems(VerticalAlign.Center)

          ExitRow({
            title: $r('app.string.node_exit_none'),
            subtitle: $r('app.string.node_exit_none_sub'),
            selected: this.chosenIP === '',
            onSelect: (): void => this.chooseExit('', '')
          })

          if (!this.tunnelUp && this.exitOptions.length === 0) {
            Text($r('app.string.node_exit_needs_tunnel'))
              .fontSize(Type.micro)
              .fontColor(Palette.textQuaternary)
              .lineHeight(Type.microLine)
          }

          ForEach(this.exitOptions, (o: ExitNodeOption) => {
            ExitRow({
              title: o.name !== undefined && o.name !== '' ? o.name : o.ip,
              subtitle: o.ip,
              selected: this.chosenIP === o.ip,
              onSelect: (): void => this.chooseExit(o.ip, o.name !== undefined ? o.name : '')
            })
          }, (o: ExitNodeOption) => o.ip)

          if (this.busy) {
            Row({ space: Space.sm }) {
              LoadingProgress()
                .width(Size.iconAction)
                .height(Size.iconAction)
                .color(Palette.accentIcon)
              Text($r('app.string.node_reconnecting'))
                .fontSize(Type.caption)
                .fontColor(Palette.textSecondary)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
        }

        // ==== 节点列表 ====
        Card() {
          SectionHead({
            title: $r('app.string.node_peers_title'),
            desc: this.tunnelUp ? $r('app.string.node_peers_count', this.onlineCount(), this.mergedPeers().length)
              : $r('app.string.home_not_connected')
          })

          if (!this.tunnelUp) {
            EmptyState({
              title: $r('app.string.node_empty_title'),
              desc: $r('app.string.node_empty_desc'),
              symbol: Icon.tabNodes
            })
          } else {
            Search({ value: this.searchQuery, placeholder: $r('app.string.node_search_placeholder') })
              .width('100%')
              .height(Size.controlHeight)
              .textFont({ size: Type.body })
              .fontColor(Palette.textPrimary)
              .backgroundColor(Palette.field)
              .placeholderColor(Palette.textQuaternary)
              .onChange((value: string) => {
                this.searchQuery = value
              })

            if (this.filteredPeers().length === 0) {
              EmptyState({
                title: this.searchQuery.trim() === '' ? $r('app.string.node_none') : $r('app.string.node_no_match'),
                desc: this.searchQuery.trim() === ''
                  ? $r('app.string.node_only_self')
                  : $r('app.string.node_try_keyword'),
                symbol: Icon.search
              })
            } else {
              ForEach(this.filteredPeers(), (m: MergedPeer) => {
                PeerRow({
                  name: m.name,
                  online: m.online,
                  address: m.ips.join('  ·  '),
                  path: this.pathText(m),
                  onCopy: (): void => this.copyPeer(m)
                })
              }, (m: MergedPeer) => m.name)
            }
          }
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
