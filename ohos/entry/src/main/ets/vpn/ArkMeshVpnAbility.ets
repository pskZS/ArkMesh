import { VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit'
import { Want } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { arkmeshNative } from '../core/ArkMeshNative'
import {
  TunnelStatusStore, TunnelProfile, GoCoreStatus, GoPeer, GoPing, emptyCoreStatus
} from '../core/TunnelStatusStore'
import { powerManager } from '../core/PowerManager'
import { TunnelControl } from '../core/TunnelControl'
import { formProvider } from '@kit.FormKit'
import { statusCardBinding } from '../form/StatusCardData'
import { bindLocaleContext, textOf } from '../common/Locale'

// Address class for VPN configuration (matches NetAddress shape)
class Address {
  address: string
  family: number
  port: number

  constructor(address: string, family: number) {
    this.address = address
    this.family = family
    this.port = 0
  }
}

// AddressWithPrefix class for VPN configuration (matches LinkAddress shape)
class AddressWithPrefix {
  address: Address
  prefixLength: number

  constructor(address: Address, prefixLength: number) {
    this.address = address
    this.prefixLength = prefixLength
  }
}

// Route class for VPN routing configuration (matches RouteInfo shape)
class Route {
  interface: string
  destination: AddressWithPrefix
  gateway: Address
  hasGateway: boolean
  isDefaultRoute: boolean

  constructor(iface: string, destination: AddressWithPrefix, gateway: Address, hasGateway: boolean, isDefaultRoute: boolean) {
    this.interface = iface
    this.destination = destination
    this.gateway = gateway
    this.hasGateway = hasGateway
    this.isDefaultRoute = isDefaultRoute
  }
}

class TunnelConfig {
  addresses: AddressWithPrefix[]
  routes: Route[]
  mtu: number
  dnsAddresses: string[]
  searchDomains: string[]
  trustedApplications: string[]
  blockedApplications: string[]

  constructor(addresses: AddressWithPrefix[], routes: Route[], mtu: number, dnsAddresses: string[]) {
    this.addresses = addresses
    this.routes = routes
    this.mtu = mtu
    this.dnsAddresses = dnsAddresses
    this.searchDomains = []
    this.trustedApplications = []
    this.blockedApplications = []
  }
}

const CONSENT_WAIT_MS = 60000
const CONSENT_POLL_MS = 1000

export default class ArkMeshVpnAbility extends VpnExtensionAbility {
  private isRunning: boolean = false
  private tunnelFd: number = -1
  private vpnConnection: vpnExtension.VpnConnection | null = null
  private goStatsTimer: number = -1
  private statusTimer: number = -1
  private statusStore: TunnelStatusStore | null = null
  // 心跳定时器与最近一次已知状态。
  private heartTimer: number = -1
  private lastCoreState: string = 'boot'
  private sawNeedsLogin: boolean = false
  private lowDataMode: boolean = false
  private lastCardUpdateAt: number = 0
  private lastCardState: string = ''

  // 最近一次 MagicDNS 探针结果及其请求序号。
  private lastDnsProbe: string = ''
  private lastDnsProbeSeq: number = 0
  private handledProbeSeq: number = -1

  onCreate(want: Want) {
    bindLocaleContext(this.context)
    console.info('[ArkMeshVpn] onCreate')

    if (want.parameters && want.parameters['goCore'] === 1) {
      console.info('[GoCoreSpike] 进入 Go 核心控制面测试模式')
      this.runGoCoreSpike(want)
      return
    }

    if (want.parameters && want.parameters['goTunnel'] === 1) {
      console.info('[GoTunnel] 进入 Stage 3 隧道模式')
      this.runGoTunnel(want)
      return
    }

    console.warn('[ArkMeshVpn] want 未指定 goCore/goTunnel 模式, 不启动')
  }

  onDestroy() {
    console.info('[ArkMeshVpn] onDestroy')
    this.isRunning = false
    this.note('destroy', `最后可见状态=${this.lastCoreState}`)
    this.stopGoStatsTicker()
    this.stopStatusWriter()
    this.stopHeartbeat()
    powerManager.stopBackgroundTask()
      .catch((e: Error): void => console.warn(`[ArkMeshVpn] 停止后台保活失败: ${e.message}`))
    const rc: string = arkmeshNative.coreControlDown()
    console.info(`[ArkMeshVpn] coreControlDown: ${rc}`)
    this.writeStopped()
    this.cleanupVpn()
  }

  // 记录事件；状态通道不可用时仅写日志。
  private note(kind: string, detail: string): void {
    console.info(`[ArkMeshVpn] EVENT ${kind} ${detail}`)
    const store = this.statusStore
    if (store !== null) {
      store.logEvent(kind, detail)
    }
  }

  // 每 2 秒写入心跳，不调用 Go 核心。
  private startHeartbeat(): void {
    if (this.heartTimer !== -1) {
      return
    }
    const store = this.statusStore
    if (store === null) {
      return
    }
    store.writeHeart(this.lastCoreState)
    this.heartTimer = setInterval(() => {
      const s = this.statusStore
      if (s !== null) {
        s.writeHeart(this.lastCoreState)
      }
    }, 2000)
  }

  private stopHeartbeat(): void {
    if (this.heartTimer !== -1) {
      clearInterval(this.heartTimer)
      this.heartTimer = -1
    }
  }

  private async runGoCoreSpike(want: Want): Promise<void> {
    try {
      const p = want.parameters
      const serverUrl: string = (p && typeof p['serverUrl'] === 'string') ? p['serverUrl'] as string : ''
      const authKey: string = (p && typeof p['authKey'] === 'string') ? p['authKey'] as string : ''
      const hostname: string = (p && typeof p['hostname'] === 'string') ? p['hostname'] as string : 'arkmesh-go'
      if (serverUrl === '' || authKey === '') {
        console.error('[GoCoreSpike] FAIL 缺少 serverUrl/authKey')
        return
      }

      let stateDir = ''
      try {
        stateDir = TunnelControl.migrateLegacyIdentity(this.context.filesDir, serverUrl)
      } catch (err) {
        const e = err as BusinessError
        stateDir = '/data/storage/el2/base/files/tsnet'
        console.warn(`[GoCoreSpike] filesDir 不可用(${e.message}), 回退 ${stateDir}`)
      }

      const self = await arkmeshNative.coreSelfTest()
      console.info(`[GoCoreSpike] selfTest: ${self}`)
      const host = ArkMeshVpnAbility.extractHost(serverUrl)
      const net = await arkmeshNative.coreNetCheck(host)
      console.info(`[GoCoreSpike] netCheck ${host}: ${net}`)

      const rc = arkmeshNative.coreControlUp(serverUrl, authKey, hostname, stateDir)
      if (rc !== '') {
        console.error(`[GoCoreSpike] FAIL coreControlUp: ${rc}`)
        return
      }
      console.info(`[GoCoreSpike] coreControlUp 已启动, stateDir=${stateDir}`)

      const deadline = Date.now() + 90000
      while (Date.now() < deadline) {
        await new Promise<void>((resolve) => setTimeout(resolve, 3000))
        const raw = arkmeshNative.coreControlStatus()
        console.info(`[GoCoreSpike] status: ${raw}`)
        if (raw.indexOf('"state":"up"') >= 0 || raw.indexOf('"state":"registered"') >= 0) {
          console.info('[GoCoreSpike] PASS 控制面已连接 (见上方 nodeIPs/dnsName)')
          return
        }
        if (raw.indexOf('"state":"failed"') >= 0) {
          console.error('[GoCoreSpike] FAIL 控制面连接失败 (见上方 error/logs)')
          return
        }
      }
      console.error('[GoCoreSpike] FAIL 90s 超时仍未连上')
    } catch (err) {
      const e = err as BusinessError
      console.error(`[GoCoreSpike] FAIL 异常: ${e.message}`)
    }
  }

  private async runGoTunnel(want: Want): Promise<void> {
    try {
      this.initStatusStore()
      this.sawNeedsLogin = false

      const p = want.parameters
      const serverUrl: string = (p && typeof p['serverUrl'] === 'string') ? p['serverUrl'] as string : ''
      const authKey: string = (p && typeof p['authKey'] === 'string') ? p['authKey'] as string : ''
      const hostname: string = (p && typeof p['hostname'] === 'string') ? p['hostname'] as string : 'arkmesh-harmony'
      const exitNode: string = (p && typeof p['exitNode'] === 'string') ? p['exitNode'] as string : ''
      this.lowDataMode = p !== undefined && p['lowData'] === 1
      // 预授权密钥可为空，此时使用浏览器登录。
      if (serverUrl === '') {
        console.error('[GoTunnel] FAIL 缺少 serverUrl')
        this.publishFailure(textOf(this.context, $r('app.string.vpn_error_no_server')), 'no_server', null)
        return
      }

      let stateDir = ''
      try {
        stateDir = TunnelControl.migrateLegacyIdentity(this.context.filesDir, serverUrl)
      } catch (err) {
        const e = err as BusinessError
        stateDir = '/data/storage/el2/base/files/tsnet'
        console.warn(`[GoTunnel] filesDir 不可用(${e.message}), 回退 ${stateDir}`)
      }
      this.note('identity', `stateDir=${stateDir}`)
      const ownBundle: string = (typeof want.bundleName === 'string' && want.bundleName !== '')
        ? want.bundleName : 'com.arkmesh.client'
      const profile: TunnelProfile | null = this.statusStore !== null
        ? this.statusStore.readProfile(stateDir) : null
      if (profile !== null) {
        const fast: boolean = await this.tryFastTunnel(serverUrl, authKey, hostname, stateDir,
          exitNode, ownBundle, profile)
        if (fast) {
          return
        }
        this.note('fast_path', '缓存配置未通过验证, 回退完整注册')
        arkmeshNative.coreControlDown()
        const released = await this.cleanupVpn()
        if (!released) {
          this.publishFailure(textOf(this.context, $r('app.string.vpn_error_release_failed')), 'vpn_create', null)
          return
        }
      }

      const rc = arkmeshNative.coreControlUp(serverUrl, authKey, hostname, stateDir, exitNode)
      if (rc !== '') {
        console.error(`[GoTunnel] FAIL coreControlUp: ${rc}`)
        this.publishFailure(textOf(this.context, $r('app.string.vpn_error_server_start', rc)))
        return
      }
      console.info(`[GoTunnel] 第1步 无 TUN 注册已启动 exitNode=${exitNode !== '' ? exitNode : '(无)'}`)
      const firstWait: number = authKey === '' ? 360000 : 105000
      const st1 = await this.pollGoCore('注册', firstWait, false)
      if (st1 === null) {
        return
      }
      const nodeIPs: string[] = st1.nodeIPs !== undefined ? st1.nodeIPs : []
      if (nodeIPs.length === 0) {
        console.error('[GoTunnel] FAIL 控制面已连上但没拿到 nodeIPs')
        this.publishFailure(this.hintForKind('no_ip', ''), 'no_ip', st1)
        return
      }
      const magicDns: string = st1.magicDNSSuffix !== undefined ? st1.magicDNSSuffix : ''
      console.info(`[GoTunnel] 第1步 PASS ips=${nodeIPs.join(',')} magicDNS=${magicDns}`)

      const advertisedRoutes: string[] = st1.routes !== undefined ? st1.routes : []
      const cfg = ArkMeshVpnAbility.buildTunnelConfig(nodeIPs, magicDns, exitNode !== '', ownBundle,
        advertisedRoutes)
      this.vpnConnection = vpnExtension.createVpnConnection(this.context)
      const fd: number = await this.createVpnWithConsent(this.vpnConnection, cfg)
      if (fd < 0) {
        console.error(`[GoTunnel] FAIL 创建 VPN 失败 fd=${fd}`)
        this.publishFailure(this.hintForKind('vpn_create', ''), 'vpn_create', st1)
        return
      }
      this.tunnelFd = fd
      console.info(`[GoTunnel] 第2步 PASS VPN fd=${fd} mtu=${cfg.mtu} dns=${cfg.dnsAddresses.join(',')} ` +
        `search=${cfg.searchDomains.join(',')} ` +
        `routes=${cfg.routes.length}(含全流量路由=${exitNode !== ''}) ` +
        `blocked=${cfg.blockedApplications.join(',')}`)

      const rc2 = arkmeshNative.coreAttachTun(fd, cfg.mtu)
      if (rc2 !== '') {
        console.error(`[GoTunnel] FAIL coreAttachTun: ${rc2}`)
        await this.releaseTunnel()
        this.publishFailure(textOf(this.context, $r('app.string.vpn_error_tun_mount', rc2)), 'tun', st1)
        return
      }
      console.info('[GoTunnel] 第3步 带 TUN 重建 tsnet 已受理')
      const st2 = await this.pollGoCore('重建', 105000, true)
      if (st2 === null) {
        await this.releaseTunnel()
        return
      }
      await this.finishTunnel(stateDir)
    } catch (err) {
      const e = err as BusinessError
      console.error(`[GoTunnel] FAIL 异常: ${e.message}`)
      const released = await this.releaseTunnel()
      const message: string = released
        ? textOf(this.context, $r('app.string.vpn_error_tunnel', e.message))
        : textOf(this.context, $r('app.string.vpn_error_tunnel_unreleased', e.message))
      this.publishFailure(message)
    }
  }

  private async tryFastTunnel(serverUrl: string, authKey: string, hostname: string, stateDir: string,
    exitNode: string, ownBundle: string, profile: TunnelProfile): Promise<boolean> {
    try {
      this.note('fast_path', `使用 ${profile.savedAt} 保存的节点地址预建 TUN`)
      const cfg = ArkMeshVpnAbility.buildTunnelConfig(profile.nodeIPs, profile.magicDNSSuffix,
        exitNode !== '', ownBundle, profile.routes)
      this.vpnConnection = vpnExtension.createVpnConnection(this.context)
      const fd = await this.createVpnWithConsent(this.vpnConnection, cfg)
      if (fd < 0) {
        this.publishFailure(this.hintForKind('vpn_create', ''), 'vpn_create', null)
        return true
      }
      this.tunnelFd = fd
      const rc = arkmeshNative.coreControlUpWithTun(serverUrl, authKey, hostname, stateDir,
        exitNode, fd, cfg.mtu)
      if (rc !== '') {
        this.note('fast_path', `单次启动未受理: ${rc}`)
        return false
      }
      const wait = authKey === '' ? 360000 : 105000
      const st = await this.pollGoCore('快速连接', wait, true, true)
      if (st === null) {
        await this.releaseTunnel()
        return true
      }
      if (!this.sameConfiguration(profile, st)) {
        this.note('fast_path', '服务端返回的地址、MagicDNS 或子网路由与缓存不一致')
        return false
      }
      await this.finishTunnel(stateDir)
      return true
    } catch (err) {
      const e = err as Error
      this.note('fast_path', `快速连接异常: ${e.message}`)
      await this.releaseTunnel()
      this.publishFailure(textOf(this.context, $r('app.string.vpn_error_fast', e.message)))
      return true
    }
  }

  private sameConfiguration(profile: TunnelProfile, st: GoCoreStatus): boolean {
    const actualIPs = st.nodeIPs !== undefined ? st.nodeIPs : []
    if (profile.nodeIPs.length === 0 || profile.nodeIPs.length !== actualIPs.length
      || profile.magicDNSSuffix !== (st.magicDNSSuffix !== undefined ? st.magicDNSSuffix : '')) {
      return false
    }
    for (const ip of profile.nodeIPs) {
      if (actualIPs.indexOf(ip) < 0) {
        return false
      }
    }
    const expectedRoutes = profile.routes.slice().sort()
    const actualRoutes = (st.routes !== undefined ? st.routes : []).slice().sort()
    if (expectedRoutes.length !== actualRoutes.length) {
      return false
    }
    for (let i = 0; i < expectedRoutes.length; i++) {
      if (expectedRoutes[i] !== actualRoutes[i]) {
        return false
      }
    }
    return true
  }

  private async finishTunnel(stateDir: string): Promise<void> {
    this.isRunning = true
    this.startGoStatsTicker()
    powerManager.init(this.context)
    const keepaliveErr = await powerManager.startBackgroundTask()
    this.note('keepalive', keepaliveErr === '' ? 'DATA_TRANSFER 已申请' : `申请失败: ${keepaliveErr}`)
    const st3 = await this.awaitPeers(20000)
    if (this.statusStore !== null) {
      this.statusStore.writeProfile(stateDir, st3)
    }
    const ips2: string[] = st3.nodeIPs !== undefined ? st3.nodeIPs : []
    const peerList: GoPeer[] = st3.peerList !== undefined ? st3.peerList : []
    const peerDesc: string = peerList.map((p: GoPeer): string =>
      `${p.ip}(${p.name !== undefined ? p.name : '?'},${p.online ? 'online' : 'offline'})`).join(' ')
    console.info(`[GoTunnel] PASS 隧道就绪 tunFd=${st3.tunFd} ips=${ips2.join(',')} ` +
      `dns=${st3.dnsName !== undefined ? st3.dnsName : ''} ` +
      `peers=${st3.peers !== undefined ? st3.peers : 0} online=${st3.peersOnline !== undefined ? st3.peersOnline : 0} ` +
      `exitNode=${st3.exitNode !== undefined && st3.exitNode !== '' ? st3.exitNode : '(无)'}`)
    console.info(`[GoTunnel] peer 列表: ${peerDesc !== '' ? peerDesc : '(空)'}`)

    if (!this.lowDataMode) {
      const rc3 = arkmeshNative.corePingPeers('TSMP')
      if (rc3 !== '') {
        console.error(`[GoTunnel] WARN 隧道内 ping 未能启动: ${rc3}`)
      } else {
        await this.awaitPings(40000)
      }
      this.runAutoDnsProbe()
    } else {
      this.note('low_data', '跳过连接后的自动 ping 与 MagicDNS 探针')
    }
  }

  private async createVpnWithConsent(conn: vpnExtension.VpnConnection,
    cfg: TunnelConfig): Promise<number> {
    const deadline: number = Date.now() + CONSENT_WAIT_MS
    let attempt: number = 0
    let lastErr: string = ''
    while (Date.now() < deadline) {
      attempt++
      try {
        const fd: number = await conn.create(cfg)
        if (fd >= 0) {
          if (attempt > 1) {
            this.note('consent', `授权后第 ${attempt} 次创建成功 fd=${fd}`)
          }
          return fd
        }
        lastErr = `fd=${fd}`
      } catch (err) {
        const e = err as BusinessError
        lastErr = `${e.code} ${e.message}`
        if (e.code === 401) {
          this.note('consent', `VpnConfig 参数不对, 不重试: ${lastErr}`)
          return -1
        }
      }
      if (attempt === 1) {
        this.note('consent', `创建 VPN 被拒(${lastErr}), 等用户在弹窗里授权`)
      }
      try {
        await conn.destroy()
      } catch (err) {
      }
      await new Promise<void>((resolve) => setTimeout(resolve, CONSENT_POLL_MS))
    }
    console.error(`[GoTunnel] FAIL ${CONSENT_WAIT_MS / 1000}s 内没有等到授权, 最后一次: ${lastErr}`)
    return -1
  }

  // 轮询 Go 核心状态，成功返回状态，失败或超时返回 null。
  private async pollGoCore(label: string, timeoutMs: number, requireTun: boolean,
    reportFailure: boolean = true): Promise<GoCoreStatus | null> {
    const deadline = Date.now() + timeoutMs
    let last: GoCoreStatus | null = null
    while (Date.now() < deadline) {
      await new Promise<void>((resolve) => setTimeout(resolve, 2000))
      const raw = arkmeshNative.coreControlStatus()
      let st: GoCoreStatus
      try {
        st = JSON.parse(raw) as GoCoreStatus
      } catch (err) {
        const e = err as BusinessError
        console.error(`[GoTunnel] ${label} status 解析失败(${e.message}): ${raw}`)
        if (reportFailure) {
          this.publishFailure(textOf(this.context, $r('app.string.vpn_error_status', e.message)), 'unknown', null)
        }
        return null
      }
      last = st
      if (st.state === 'up') {
        return st
      }
      if (st.state === 'registered' && !requireTun) {
        return st
      }
      if (st.state === 'failed') {
        const rawErr: string = st.error !== undefined && st.error !== '' ? st.error : '(Go 未给出 error)'
        const kind: string = st.failKind !== undefined && st.failKind !== '' ? st.failKind : 'unknown'
        console.error(`[GoTunnel] FAIL ${label}失败 kind=${kind}: ${rawErr}`)
        if (reportFailure) {
          this.publishFailure(this.hintForKind(kind, rawErr), kind, st)
        }
        return null
      }
      if (st.backendState === 'NeedsLogin' && !this.sawNeedsLogin) {
        this.sawNeedsLogin = true
        const url: string = st.authUrl !== undefined ? st.authUrl : '(未拿到 authUrl)'
        this.note('login', `等待浏览器登录 ${url}`)
      }
      const went: number = st.elapsedMs !== undefined ? Math.round(st.elapsedMs / 1000) : 0
      const backend: string = st.backendState !== undefined ? st.backendState : '?'
      console.info(`[GoTunnel] ${label}中... state=${st.state} backend=${backend} ${went}s`)
    }
    const secs: number = Math.round(timeoutMs / 1000)
    let lastErr: string = '(Go 未给出 error)'
    let kind: string = 'timeout'
    if (last !== null) {
      if (last.error !== undefined && last.error !== '') {
        lastErr = last.error
      }
      if (last.failKind !== undefined && last.failKind !== '') {
        kind = last.failKind
      }
    }
    console.error(`[GoTunnel] FAIL ${label} ${timeoutMs}ms 超时仍未就绪 kind=${kind} last=${lastErr}`)
    if (reportFailure) {
      this.publishFailure(textOf(this.context, $r('app.string.vpn_timeout', this.stageName(label), secs,
        this.hintForKind(kind, lastErr))), kind, last)
    }
    return null
  }

  private stageName(label: string): string {
    switch (label) {
      case '注册':
        return textOf(this.context, $r('app.string.vpn_stage_register'))
      case '重建':
        return textOf(this.context, $r('app.string.vpn_stage_rebuild'))
      case '快速连接':
        return textOf(this.context, $r('app.string.vpn_stage_fast'))
      default:
        return label
    }
  }

  private hintForKind(kind: string, raw: string): string {
    switch (kind) {
      case 'needs_login':
        return textOf(this.context, $r('app.string.vpn_hint_needs_login'))
      case 'auth_rejected':
        return textOf(this.context, $r('app.string.vpn_hint_auth_rejected'))
      case 'dns':
        return textOf(this.context, $r('app.string.vpn_hint_dns'))
      case 'tls':
        return textOf(this.context, $r('app.string.vpn_hint_tls'))
      case 'unreachable':
        return textOf(this.context, $r('app.string.vpn_hint_unreachable'))
      case 'wrong_endpoint':
        return textOf(this.context, $r('app.string.vpn_hint_wrong_endpoint'))
      case 'exit_node':
        return textOf(this.context, $r('app.string.vpn_hint_exit_node'))
      case 'tun':
        return textOf(this.context, $r('app.string.vpn_hint_tun'))
      case 'no_ip':
        return textOf(this.context, $r('app.string.vpn_hint_no_ip'))
      case 'vpn_create':
        return textOf(this.context, $r('app.string.vpn_hint_vpn_create'))
      case 'timeout':
        return textOf(this.context, $r('app.string.vpn_hint_timeout'))
      default:
        return raw !== ''
          ? textOf(this.context, $r('app.string.vpn_error_unknown', raw))
          : textOf(this.context, $r('app.string.vpn_error_unknown_empty'))
    }
  }

  private async awaitPeers(timeoutMs: number): Promise<GoCoreStatus> {
    const deadline = Date.now() + timeoutMs
    let last: GoCoreStatus = emptyCoreStatus('up')
    while (Date.now() < deadline) {
      const raw = arkmeshNative.coreControlStatus()
      try {
        last = JSON.parse(raw) as GoCoreStatus
      } catch (err) {
        const e = err as BusinessError
        console.warn(`[GoTunnel] awaitPeers status 解析失败: ${e.message}`)
        return last
      }
      if ((last.peers !== undefined ? last.peers : 0) > 0) {
        return last
      }
      await new Promise<void>((resolve) => setTimeout(resolve, 2000))
    }
    console.warn(`[GoTunnel] WARN ${timeoutMs}ms 内 peers 仍为 0`)
    return last
  }

  private async awaitPings(timeoutMs: number): Promise<void> {
    const deadline = Date.now() + timeoutMs
    let last: GoCoreStatus = emptyCoreStatus('up')
    while (Date.now() < deadline) {
      await new Promise<void>((resolve) => setTimeout(resolve, 2000))
      try {
        last = JSON.parse(arkmeshNative.coreControlStatus()) as GoCoreStatus
      } catch (err) {
        const e = err as BusinessError
        console.warn(`[GoTunnel] awaitPings status 解析失败: ${e.message}`)
        return
      }
      const done: number = last.pings !== undefined ? last.pings.length : 0
      if (done > 0 && last.pingBusy !== true) {
        break
      }
    }

    const pings: GoPing[] = last.pings !== undefined ? last.pings : []
    if (pings.length === 0) {
      console.warn(`[GoTunnel] WARN ${timeoutMs}ms 内没有拿到 ping 结果`)
      return
    }
    let ok = 0
    for (const p of pings) {
      if (p.ok) {
        ok++
      }
      const detail: string = p.ok
        ? `PASS ${p.latencyMs}ms${p.via !== undefined ? ' via=' + p.via : ''}`
        : `FAIL ${p.error !== undefined ? p.error : '(无 error)'}`
      console.info(`[GoTunnel] 隧道内 ping ${p.target}(${p.nodeName !== undefined ? p.nodeName : '?'}) ` +
        `${p.type} => ${detail}`)
    }
    if (ok > 0) {
      console.info(`[GoTunnel] PASS 数据面打通: ${ok}/${pings.length} 个在线 peer 在隧道内可达`)
    } else {
      console.error(`[GoTunnel] FAIL 数据面不通: ${pings.length} 个在线 peer 全部 ping 失败`)
    }
  }

  private initStatusStore(): void {
    let dir = ''
    try {
      dir = this.context.filesDir
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[GoTunnel] filesDir 不可用(${e.message}), 状态通道不启用`)
      return
    }
    this.statusStore = new TunnelStatusStore(dir)
    const boot: GoCoreStatus = emptyCoreStatus('boot')
    this.statusStore.write(boot)
    this.lastCoreState = 'boot'
    this.startHeartbeat()
    this.note('boot', '扩展进程起来, 状态通道已建立')
    console.info('[GoTunnel] boot 快照已落盘, 状态定时器启动')
    if (this.statusTimer === -1) {
      this.statusTimer = setInterval(() => this.publishStatus(), 2000)
    }
  }

  private publishStatus(): void {
    const store = this.statusStore
    if (store === null) {
      return
    }
    let st: GoCoreStatus
    try {
      st = JSON.parse(arkmeshNative.coreControlStatus()) as GoCoreStatus
    } catch (err) {
      // 状态不可解析时不更新快照，并仅记录一次。
      if (this.lastCoreState !== 'unreadable') {
        const e = err as BusinessError
        this.note('unreadable', `coreControlStatus 返回不可解析内容: ${e.message}`)
        this.lastCoreState = 'unreadable'
      }
      return
    }
    const stateChanged = st.state !== this.lastCoreState
    if (stateChanged) {
      this.note('state', `${this.lastCoreState} -> ${st.state}`)
      this.lastCoreState = st.state
    }
    store.write(st)
    this.updateStatusCards(stateChanged)
    this.handleDnsProbeRequest(st)
    if (this.lastDnsProbe !== '') {
      st.dnsProbe = this.lastDnsProbe
      st.dnsProbeSeq = this.lastDnsProbeSeq
      store.write(st)
    }
  }

  private updateStatusCards(force: boolean): void {
    const store = this.statusStore
    if (store === null) {
      return
    }
    const now = Date.now()
    const interval = this.lowDataMode ? 15000 : 2000
    if (!force && now - this.lastCardUpdateAt < interval) {
      return
    }
    const ids = store.readFormIds()
    if (ids.length === 0) {
      return
    }
    this.lastCardUpdateAt = now
    this.lastCardState = this.lastCoreState
    for (const formId of ids) {
      formProvider.updateForm(formId, statusCardBinding(this.context.filesDir))
        .catch((err: Error) => {
          console.warn(`[ArkMeshVpn] 更新卡片 ${formId} 失败: ${err.message}`)
        })
    }
  }

  // 仅在隧道已连接时执行探针请求。
  private handleDnsProbeRequest(st: GoCoreStatus): void {
    const store = this.statusStore
    if (store === null) {
      return
    }
    const req = store.readDnsProbeRequest()
    if (req === null || req.seq <= this.handledProbeSeq) {
      return
    }
    this.handledProbeSeq = req.seq
    if (st.state !== 'up') {
      this.lastDnsProbe = 'ERR 隧道未连接, 无法探针'
      this.lastDnsProbeSeq = req.seq
      return
    }
    const name: string = req.name !== undefined ? req.name : ''
    const result: string = arkmeshNative.coreDnsProbe(name, 3000)
    this.lastDnsProbe = result
    this.lastDnsProbeSeq = req.seq
    console.info(`[GoTunnel] MagicDNS 探针(手动 name=${name !== '' ? name : '(auto)'}): ${result}`)
  }

  private runAutoDnsProbe(): void {
    this.publishStatus()
    const result: string = arkmeshNative.coreDnsProbe('', 3000)
    this.lastDnsProbe = result
    this.lastDnsProbeSeq = 0
    console.info(`[GoTunnel] MagicDNS 探针(自动): ${result}`)
  }

  // 发布失败状态，并保留来源状态的诊断信息。
  private publishFailure(msg: string, kind: string = 'unknown', from: GoCoreStatus | null = null): void {
    this.stopStatusWriter()
    const store = this.statusStore
    if (store === null) {
      return
    }
    const failed: GoCoreStatus = emptyCoreStatus('failed')
    failed.error = msg
    failed.failKind = kind
    this.note('fail', `${kind} ${msg}`)
    if (from !== null) {
      failed.backendState = from.backendState
      failed.health = from.health
      failed.elapsedMs = from.elapsedMs
      failed.authUrl = from.authUrl
      const logs: string[] = from.logs !== undefined ? from.logs.slice(0) : []
      const rawErr: string = from.error !== undefined ? from.error : ''
      if (rawErr !== '' && rawErr !== msg) {
        logs.unshift(`Go 原始报错: ${rawErr}`)
      }
      failed.logs = logs
    }
    store.write(failed)
    this.lastCoreState = 'failed'
    this.updateStatusCards(true)
  }

  private writeStopped(): void {
    this.stopStatusWriter()
    const store = this.statusStore
    if (store === null) {
      return
    }
    store.writeStopped()
    this.lastCoreState = 'stopped'
    this.updateStatusCards(true)
  }

  private stopStatusWriter(): void {
    if (this.statusTimer !== -1) {
      clearInterval(this.statusTimer)
      this.statusTimer = -1
    }
  }

  private startGoStatsTicker(): void {
    if (this.goStatsTimer !== -1) {
      return
    }
    this.goStatsTimer = setInterval(() => {
      const raw = arkmeshNative.coreControlStatus()
      let st: GoCoreStatus
      try {
        st = JSON.parse(raw) as GoCoreStatus
      } catch (err) {
        return
      }
      console.info(`[GoTunnel] tick state=${st.state} peers=${st.peers !== undefined ? st.peers : 0} ` +
        `online=${st.peersOnline !== undefined ? st.peersOnline : 0} ` +
        `tun=${st.tunStats !== undefined ? st.tunStats : '(无)'}`)
    }, 10000)
  }

  private stopGoStatsTicker(): void {
    if (this.goStatsTimer !== -1) {
      clearInterval(this.goStatsTimer)
      this.goStatsTimer = -1
    }
  }

  // 使用节点地址、路由与 DNS 配置构造隧道。
  private static buildTunnelConfig(nodeIPs: string[], magicSuffix: string, useExitNode: boolean,
    ownBundle: string, advertisedRoutes: string[]): TunnelConfig {
    const magicDns: boolean = magicSuffix !== ''
    const addresses: AddressWithPrefix[] = []
    let hasV6 = false
    for (const ip of nodeIPs) {
      if (ip.indexOf(':') >= 0) {
        hasV6 = true
        addresses.push(new AddressWithPrefix(new Address(ip, 2), 128))
      } else {
        addresses.push(new AddressWithPrefix(new Address(ip, 1), 32))
      }
    }

    const routes: Route[] = [
      new Route('', new AddressWithPrefix(new Address('100.64.0.0', 1), 10),
        new Address('', 1), false, false)
    ]
    if (hasV6) {
      routes.push(new Route('', new AddressWithPrefix(new Address('fd7a:115c:a1e0::', 2), 104),
        new Address('', 2), false, false))
    }
    const seenRoutes: string[] = ['100.64.0.0/10', 'fd7a:115c:a1e0::/104']
    for (const cidr of advertisedRoutes) {
      const slash = cidr.lastIndexOf('/')
      if (slash <= 0 || seenRoutes.indexOf(cidr) >= 0) {
        continue
      }
      const ip = cidr.substring(0, slash)
      const prefix = Number.parseInt(cidr.substring(slash + 1), 10)
      const family = ip.indexOf(':') >= 0 ? 2 : 1
      const maxPrefix = family === 2 ? 128 : 32
      if (!Number.isInteger(prefix) || prefix <= 0 || prefix > maxPrefix
        || !ArkMeshVpnAbility.isIpLiteral(ip, family)) {
        continue
      }
      routes.push(new Route('', new AddressWithPrefix(new Address(ip, family), prefix),
        new Address('', family), false, false))
      seenRoutes.push(cidr)
    }
    if (useExitNode) {
      routes.push(new Route('', new AddressWithPrefix(new Address('0.0.0.0', 1), 1),
        new Address('', 1), false, false))
      routes.push(new Route('', new AddressWithPrefix(new Address('128.0.0.0', 1), 1),
        new Address('', 1), false, false))
      if (hasV6) {
        routes.push(new Route('', new AddressWithPrefix(new Address('::', 2), 1),
          new Address('', 2), false, false))
        routes.push(new Route('', new AddressWithPrefix(new Address('8000::', 2), 1),
          new Address('', 2), false, false))
      }
    }

    // MagicDNS 启用时下发 DNS 服务器。
    const dns: string[] = magicDns ? ['100.100.100.100', '223.5.5.5'] : []

    // 为 MagicDNS 服务器添加主机路由。
    if (magicDns) {
      routes.push(new Route('', new AddressWithPrefix(new Address('100.100.100.100', 1), 32),
        new Address('', 1), false, false))
    }

    // 使用 1280 字节 MTU。
    const cfg = new TunnelConfig(addresses, routes, 1280, dns)

    // 将 MagicDNS 后缀配置为 DNS 搜索域。
    cfg.searchDomains = magicDns ? [magicSuffix] : []

    // 将本应用排除在 VPN 之外。
    cfg.blockedApplications = [ownBundle]
    return cfg
  }

  private static isIpLiteral(ip: string, family: number): boolean {
    if (family === 2) {
      return ip.length > 1 && ip.length <= 45 && /^[0-9a-fA-F:]+$/.test(ip) && ip.indexOf(':') >= 0
    }
    const parts = ip.split('.')
    if (parts.length !== 4) {
      return false
    }
    for (const part of parts) {
      if (part === '' || part.length > 3 || !/^\d+$/.test(part)) {
        return false
      }
      const value = Number.parseInt(part, 10)
      if (value < 0 || value > 255) {
        return false
      }
    }
    return true
  }

  private static extractHost(url: string): string {
    let s = url.trim()
    const scheme = s.indexOf('://')
    if (scheme >= 0) {
      s = s.substring(scheme + 3)
    }
    const slash = s.indexOf('/')
    if (slash >= 0) {
      s = s.substring(0, slash)
    }
    const colon = s.lastIndexOf(':')
    if (colon > 0) {
      s = s.substring(0, colon)
    }
    return s
  }

  private async releaseTunnel(): Promise<boolean> {
    arkmeshNative.coreControlDown()
    return await this.cleanupVpn()
  }

  private async cleanupVpn(): Promise<boolean> {
    const conn = this.vpnConnection
    if (conn === null) {
      this.tunnelFd = -1
      return true
    }
    try {
      await conn.destroy()
      this.tunnelFd = -1
      this.vpnConnection = null
      console.info('[ArkMeshVpn] VPN connection destroyed')
      return true
    } catch (err) {
      const e = err as Error
      console.error(`[ArkMeshVpn] VPN cleanup failed: ${e.message}`)
      return false
    }
  }
}
