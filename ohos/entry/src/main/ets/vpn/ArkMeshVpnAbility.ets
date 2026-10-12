import { VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit'
import { Want } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { arkmeshNative } from '../core/ArkMeshNative'
import { TunnelStatusStore, GoCoreStatus, GoPeer, GoPing } from '../core/TunnelStatusStore'
import { powerManager } from '../core/PowerManager'
import { TunnelControl } from '../core/TunnelControl'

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

export default class ArkMeshVpnAbility extends VpnExtensionAbility {
  private isRunning: boolean = false
  private tunnelFd: number = -1
  private vpnConnection: vpnExtension.VpnConnection | null = null
  private goStatsTimer: number = -1
  private statusTimer: number = -1
  private statusStore: TunnelStatusStore | null = null
  // 独立于状态快照的心跳定时器, 以及最近一次已知的核心状态。
  // 心跳必须与快照分开: 见 TunnelStatusStore 里 TunnelHeart 的注释。
  private heartTimer: number = -1
  private lastCoreState: string = 'boot'
  private sawNeedsLogin: boolean = false

  private lastDnsProbe: string = ''
  private lastDnsProbeSeq: number = 0
  private handledProbeSeq: number = -1

  onCreate(want: Want) {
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

  private note(kind: string, detail: string): void {
    console.info(`[ArkMeshVpn] EVENT ${kind} ${detail}`)
    const store = this.statusStore
    if (store !== null) {
      store.logEvent(kind, detail)
    }
  }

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

  //
  //   a) VPN 接口地址必须等于 headscale 分配给我们的 Tailscale IP —— 否则隧道里
  private async runGoTunnel(want: Want): Promise<void> {
    try {
      this.initStatusStore()
      this.sawNeedsLogin = false

      const p = want.parameters
      const serverUrl: string = (p && typeof p['serverUrl'] === 'string') ? p['serverUrl'] as string : ''
      const authKey: string = (p && typeof p['authKey'] === 'string') ? p['authKey'] as string : ''
      const hostname: string = (p && typeof p['hostname'] === 'string') ? p['hostname'] as string : 'arkmesh-harmony'
      const exitNode: string = (p && typeof p['exitNode'] === 'string') ? p['exitNode'] as string : ''
      if (serverUrl === '') {
        console.error('[GoTunnel] FAIL 缺少 serverUrl')
        this.publishFailure('缺少控制面地址', 'no_server', null)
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

      const rc = arkmeshNative.coreControlUp(serverUrl, authKey, hostname, stateDir, exitNode)
      if (rc !== '') {
        console.error(`[GoTunnel] FAIL coreControlUp: ${rc}`)
        this.publishFailure(`控制面启动失败: ${rc}`)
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
        this.publishFailure(ArkMeshVpnAbility.hintForKind('no_ip', ''), 'no_ip', st1)
        return
      }
      const magicDns: string = st1.magicDNSSuffix !== undefined ? st1.magicDNSSuffix : ''
      console.info(`[GoTunnel] 第1步 PASS ips=${nodeIPs.join(',')} magicDNS=${magicDns}`)

      const ownBundle: string = (typeof want.bundleName === 'string' && want.bundleName !== '')
        ? want.bundleName : 'com.arkmesh.client'
      const cfg = ArkMeshVpnAbility.buildTunnelConfig(nodeIPs, magicDns, exitNode !== '', ownBundle)
      this.vpnConnection = vpnExtension.createVpnConnection(this.context)
      const fd: number = await this.vpnConnection.create(cfg)
      if (fd < 0) {
        console.error(`[GoTunnel] FAIL 创建 VPN 失败 fd=${fd}`)
        this.publishFailure(`${ArkMeshVpnAbility.hintForKind('vpn_create', '')} (fd=${fd})`, 'vpn_create', st1)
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
        this.publishFailure(`挂载 TUN 失败: ${rc2}`, 'tun', st1)
        return
      }
      console.info('[GoTunnel] 第3步 带 TUN 重建 tsnet 已受理')
      const st2 = await this.pollGoCore('重建', 105000, true)
      if (st2 === null) {
        return
      }
      this.isRunning = true
      this.startGoStatsTicker()
      powerManager.init(this.context)
      const keepaliveErr: string = await powerManager.startBackgroundTask()
      this.note('keepalive', keepaliveErr === '' ? 'DATA_TRANSFER 已申请' : `申请失败: ${keepaliveErr}`)
      const st3 = await this.awaitPeers(20000)
      const ips2: string[] = st3.nodeIPs !== undefined ? st3.nodeIPs : []
      const peerList: GoPeer[] = st3.peerList !== undefined ? st3.peerList : []
      const peerDesc: string = peerList.map((p: GoPeer): string =>
        `${p.ip}(${p.name !== undefined ? p.name : '?'},${p.online ? 'online' : 'offline'})`).join(' ')
      console.info(`[GoTunnel] PASS 隧道就绪 tunFd=${st3.tunFd} ips=${ips2.join(',')} ` +
        `dns=${st3.dnsName !== undefined ? st3.dnsName : ''} ` +
        `peers=${st3.peers !== undefined ? st3.peers : 0} online=${st3.peersOnline !== undefined ? st3.peersOnline : 0} ` +
        `exitNode=${st3.exitNode !== undefined && st3.exitNode !== '' ? st3.exitNode : '(无)'}`)
      console.info(`[GoTunnel] peer 列表: ${peerDesc !== '' ? peerDesc : '(空)'}`)

      const rc3 = arkmeshNative.corePingPeers('TSMP')
      if (rc3 !== '') {
        console.error(`[GoTunnel] WARN 隧道内 ping 未能启动: ${rc3}`)
      } else {
        await this.awaitPings(40000)
      }

      this.runAutoDnsProbe()
    } catch (err) {
      const e = err as BusinessError
      console.error(`[GoTunnel] FAIL 异常: ${e.message}`)
      this.publishFailure(`隧道异常: ${e.message}`)
    }
  }

  //
  private async pollGoCore(label: string, timeoutMs: number, requireTun: boolean): Promise<GoCoreStatus | null> {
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
        this.publishFailure(`${label}状态解析失败: ${e.message}`, 'unknown', null)
        return null
      }
      last = st
      if (st.state === 'up') {
        return st
      }
      // 第 1 步只要"注册完成"(控制面通了, 拿到了 IP, 但 TUN 还没挂) —— Go 这时报
      if (st.state === 'registered' && !requireTun) {
        return st
      }
      if (st.state === 'failed') {
        const rawErr: string = st.error !== undefined && st.error !== '' ? st.error : '(Go 未给出 error)'
        const kind: string = st.failKind !== undefined && st.failKind !== '' ? st.failKind : 'unknown'
        console.error(`[GoTunnel] FAIL ${label}失败 kind=${kind}: ${rawErr}`)
        this.publishFailure(ArkMeshVpnAbility.hintForKind(kind, rawErr), kind, st)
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
    this.publishFailure(`${label}在 ${secs}s 内没有完成: ${ArkMeshVpnAbility.hintForKind(kind, lastErr)}`,
      kind, last)
    return null
  }

  private static hintForKind(kind: string, raw: string): string {
    switch (kind) {
      case 'needs_login':
        return '这台服务器要求先在浏览器里完成登录, 登录没有在时限内完成; 也可以改用预授权密钥注册'
      case 'auth_rejected':
        return '预授权密钥被服务器拒绝(无效、已过期或已用尽), 请在服务端重新生成一把'
      case 'dns':
        return '控制面地址解析失败, 请检查域名是否写错, 以及这台设备当前网络能否访问它'
      case 'tls':
        return 'TLS 证书校验未通过, 请检查服务端证书配置(自签证书需要设备侧信任)'
      case 'unreachable':
        return '连不上这台服务器, 请确认地址、端口, 以及防火墙是否放行了 443'
      case 'wrong_endpoint':
        return '地址能通但返回"未找到", 请确认填的是 Headscale 的控制面地址而不是别的站点'
      case 'exit_node':
        return '隧道已连上, 但出口节点没有生效; 可先不选出口节点连一次, 再检查服务端对该节点的出口审批'
      case 'tun':
        return 'VPN 通道挂载失败, 请重新点一次连接; 反复如此请重启设备'
      case 'no_ip':
        return '服务器连上了但没有分配到 mesh 地址, 请检查服务端设备数量上限与 ACL'
      case 'vpn_create':
        return '系统没有批准建立 VPN 通道, 请在弹窗中选择允许'
      case 'timeout':
        return '注册没有在规定时间内完成, 多半是这台设备到服务器的链路太慢, 可先看诊断里的网络检测'
      default:
        return raw !== '' ? raw : '隧道未能建立'
    }
  }

  private async awaitPeers(timeoutMs: number): Promise<GoCoreStatus> {
    const deadline = Date.now() + timeoutMs
    let last: GoCoreStatus = { state: 'up' }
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
    let last: GoCoreStatus = { state: 'up' }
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

  //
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
    const boot: GoCoreStatus = { state: 'boot' }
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
      // 快照写不出来的两种原因之一(Go 返回了不可解析的内容)。只记一次, 否则每 2s
      if (this.lastCoreState !== 'unreadable') {
        const e = err as BusinessError
        this.note('unreadable', `coreControlStatus 返回不可解析内容: ${e.message}`)
        this.lastCoreState = 'unreadable'
      }
      return
    }
    if (st.state !== this.lastCoreState) {
      this.note('state', `${this.lastCoreState} -> ${st.state}`)
      this.lastCoreState = st.state
    }
    store.write(st)
    this.handleDnsProbeRequest(st)
    if (this.lastDnsProbe !== '') {
      st.dnsProbe = this.lastDnsProbe
      st.dnsProbeSeq = this.lastDnsProbeSeq
      store.write(st)
    }
  }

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

  //
  // from 是失败当时从 Go 拿到的最后一轮状态: 把它的 logs/health/耗时/后端状态原样带进
  private publishFailure(msg: string, kind: string = 'unknown', from: GoCoreStatus | null = null): void {
    this.stopStatusWriter()
    const store = this.statusStore
    if (store === null) {
      return
    }
    const failed: GoCoreStatus = { state: 'failed', error: msg, failKind: kind }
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
  }

  private writeStopped(): void {
    this.stopStatusWriter()
    const store = this.statusStore
    if (store === null) {
      return
    }
    store.writeStopped()
  }

  private stopStatusWriter(): void {
    if (this.statusTimer !== -1) {
      clearInterval(this.statusTimer)
      this.statusTimer = -1
    }
  }

  //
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

  //
  //
  private static buildTunnelConfig(nodeIPs: string[], magicSuffix: string, useExitNode: boolean,
    ownBundle: string): TunnelConfig {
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

    //
    // (ipnlocal 的 setDNSConfig), 我们的 headscale 没开 override_local_dns,
    const dns: string[] = magicDns ? ['100.100.100.100', '223.5.5.5'] : []

    if (magicDns) {
      routes.push(new Route('', new AddressWithPrefix(new Address('100.100.100.100', 1), 32),
        new Address('', 1), false, false))
    }

    const cfg = new TunnelConfig(addresses, routes, 1280, dns)

    //
    cfg.searchDomains = magicDns ? [magicSuffix] : []

    //
    //
    //
    cfg.blockedApplications = [ownBundle]
    return cfg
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

  private async cleanupVpn(): Promise<void> {
    try {
      console.info('[ArkMeshVpn] Cleaning up VPN...')

      if (this.vpnConnection) {
        await this.vpnConnection.destroy()
        console.info('[ArkMeshVpn] VPN connection destroyed')
      }
      
      this.tunnelFd = -1
      this.vpnConnection = null
      
      console.info('[ArkMeshVpn] VPN cleanup completed')
    } catch (err) {
      console.error('[ArkMeshVpn] VPN cleanup failed:', err)
    }
  }

  private getPrefixLength(cidr: string): number {
    const parts = cidr.split('/')
    if (parts.length > 1) {
      return parseInt(parts[1], 10)
    }
    return 32
  }
}
