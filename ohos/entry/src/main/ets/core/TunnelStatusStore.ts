// VPN 扩展进程与 UI 进程之间的文件状态通道。
import { fileIo } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { process } from '@kit.ArkTS'
import { GoCoreStatus as GeneratedGoCoreStatus } from './GoStatusContract'

export { GoPeer, GoPing, ExitNodeOption } from './GoStatusContract'

export interface GoCoreStatus extends GeneratedGoCoreStatus {
  dnsProbe?: string
  dnsProbeSeq?: number
}

// UI -> 扩展进程的 MagicDNS 探针请求。name 为空表示让 Go 自动挑目标。
export interface DnsProbeRequest {
  name: string
  seq: number
}

// 扩展进程写、UI 进程读的一行快照。
export function emptyCoreStatus(state: string): GoCoreStatus {
  return {
    state: state, peers: 0, peersOnline: 0, tunFd: -1, pingBusy: false, elapsedMs: 0,
    uploadBytes: 0, downloadBytes: 0, uploadBps: 0, downloadBps: 0
  }
}

export interface TunnelSnapshot {
  updatedAt: number
  core: GoCoreStatus
}

export interface TunnelProfile {
  key: string
  nodeIPs: string[]
  magicDNSSuffix: string
  routes: string[]
  savedAt: number
}

const STATUS_FILE = 'arkmesh_status.json'
const PROFILE_FILE = 'arkmesh_profile.json'
const FORM_IDS_FILE = 'arkmesh_forms.json'

// MagicDNS 探针请求文件。
const DNS_PROBE_REQ_FILE = 'arkmesh_dnsprobe_req.json'

// 状态快照过期阈值。
export const SNAPSHOT_STALE_MS = 8000

// 与状态快照独立写入的进程心跳。
export interface TunnelHeart {
  at: number
  pid: number
  state: string
}

const HEART_FILE = 'arkmesh_heart.json'
const EVENTS_FILE = 'arkmesh_events.log'

export const HEART_STALE_MS = 8000

// 事件流水的行数上限: 只在状态跃迁、失败、保活结果、进程生死时写。
const EVENT_KEEP_LINES = 200

export class TunnelStatusStore {
  private readonly dir: string

  constructor(filesDir: string) {
    this.dir = filesDir
  }

  private pathOf(): string {
    return `${this.dir}/${STATUS_FILE}`
  }

  private reqPathOf(): string {
    return `${this.dir}/${DNS_PROBE_REQ_FILE}`
  }

  write(core: GoCoreStatus): void {
    const snap: TunnelSnapshot = { updatedAt: Date.now(), core: core }
    this.writeRaw(JSON.stringify(snap))
  }

  writeStopped(): void {
    const stopped: GoCoreStatus = emptyCoreStatus('stopped')
    const snap: TunnelSnapshot = { updatedAt: Date.now(), core: stopped }
    this.writeRaw(JSON.stringify(snap))
  }

  private writeAtomic(path: string, text: string, label: string): void {
    let fd = -1
    const tmp = `${path}.tmp`
    try {
      const f = fileIo.openSync(tmp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      fd = f.fd
      fileIo.writeSync(fd, text)
      fileIo.closeSync(fd)
      fd = -1
      fileIo.renameSync(tmp, path)
    } catch (err) {
      const e = err as BusinessError
      console.error(`[TunnelStatus] 写${label}失败: ${e.message}`)
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd)
        } catch (closeErr) {
          const ce = closeErr as BusinessError
          console.warn(`[TunnelStatus] 关闭临时文件失败: ${ce.message}`)
        }
      }
    }
  }

  private writeRaw(text: string): void {
    this.writeAtomic(this.pathOf(), text, '状态文件')
  }

  read(): TunnelSnapshot | null {
    try {
      if (!fileIo.accessSync(this.pathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.pathOf())
      if (text === '') {
        return null
      }
      const snap = JSON.parse(text) as TunnelSnapshot
      if (!Number.isFinite(snap.updatedAt) || snap.core === null || typeof snap.core.state !== 'string') {
        return null
      }
      return snap
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[TunnelStatus] 读状态文件失败: ${e.message}`)
      return null
    }
  }

  private profilePathOf(): string {
    return `${this.dir}/${PROFILE_FILE}`
  }

  readProfile(key: string): TunnelProfile | null {
    try {
      if (!fileIo.accessSync(this.profilePathOf())) {
        return null
      }
      const profile = JSON.parse(fileIo.readTextSync(this.profilePathOf())) as TunnelProfile
      if (profile.key !== key || !Array.isArray(profile.nodeIPs) || profile.nodeIPs.length === 0
        || !Number.isFinite(profile.savedAt)) {
        return null
      }
      for (const ip of profile.nodeIPs) {
        if (typeof ip !== 'string' || ip === '') {
          return null
        }
      }
      if (!Array.isArray(profile.routes)) {
        profile.routes = []
      }
      return profile
    } catch (err) {
      return null
    }
  }

  writeProfile(key: string, core: GoCoreStatus): void {
    const ips = core.nodeIPs !== undefined ? core.nodeIPs : []
    if (ips.length === 0) {
      return
    }
    const profile: TunnelProfile = {
      key: key,
      nodeIPs: ips,
      magicDNSSuffix: core.magicDNSSuffix !== undefined ? core.magicDNSSuffix : '',
      routes: core.routes !== undefined ? core.routes : [],
      savedAt: Date.now()
    }
    this.writeAtomic(this.profilePathOf(), JSON.stringify(profile), '快速连接配置')
  }

  clearProfile(): void {
    try {
      if (fileIo.accessSync(this.profilePathOf())) {
        fileIo.unlinkSync(this.profilePathOf())
      }
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[TunnelStatus] 清除快速连接配置失败: ${e.message}`)
    }
  }

  private formIdsPathOf(): string {
    return `${this.dir}/${FORM_IDS_FILE}`
  }

  readFormIds(): string[] {
    try {
      if (!fileIo.accessSync(this.formIdsPathOf())) {
        return []
      }
      const ids = JSON.parse(fileIo.readTextSync(this.formIdsPathOf())) as string[]
      return Array.isArray(ids) ? ids : []
    } catch (err) {
      return []
    }
  }

  addFormId(formId: string): void {
    const ids = this.readFormIds()
    if (formId !== '' && ids.indexOf(formId) < 0) {
      ids.push(formId)
      this.writeAtomic(this.formIdsPathOf(), JSON.stringify(ids), '卡片列表')
    }
  }

  removeFormId(formId: string): void {
    const ids = this.readFormIds().filter((id: string): boolean => id !== formId)
    this.writeAtomic(this.formIdsPathOf(), JSON.stringify(ids), '卡片列表')
  }

  private heartPathOf(): string {
    return `${this.dir}/${HEART_FILE}`
  }

  private eventsPathOf(): string {
    return `${this.dir}/${EVENTS_FILE}`
  }

  // 扩展侧心跳: 不查 Go、不碰状态, 只证明进程还活着。
  writeHeart(state: string): void {
    const heart: TunnelHeart = { at: Date.now(), pid: process.pid, state: state }
    this.writeAtomic(this.heartPathOf(), JSON.stringify(heart), '心跳')
  }

  // 读取心跳，失败时返回 null。
  readHeart(): TunnelHeart | null {
    try {
      if (!fileIo.accessSync(this.heartPathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.heartPathOf())
      if (text === '') {
        return null
      }
      const heart = JSON.parse(text) as TunnelHeart
      if (!Number.isFinite(heart.at) || !Number.isFinite(heart.pid) || typeof heart.state !== 'string') {
        return null
      }
      return heart
    } catch (err) {
      return null
    }
  }

  // 追加事件，超过上限时保留最新记录。
  logEvent(kind: string, detail: string): void {
    const line = `${new Date().toISOString()} pid=${process.pid} ${kind} ${detail}`
    try {
      let text: string = ''
      if (fileIo.accessSync(this.eventsPathOf())) {
        text = fileIo.readTextSync(this.eventsPathOf())
      }
      const lines: string[] = text.split('\n').filter((s: string): boolean => s !== '')
      lines.push(line)
      const keep: string[] = lines.length > EVENT_KEEP_LINES
        ? lines.slice(lines.length - EVENT_KEEP_LINES) : lines
      const out: string = keep.join('\n') + '\n'
      const tmp: string = `${this.eventsPathOf()}.tmp`
      const f = fileIo.openSync(tmp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      fileIo.writeSync(f.fd, out)
      fileIo.closeSync(f.fd)
      fileIo.renameSync(tmp, this.eventsPathOf())
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[TunnelStatus] 写事件流水失败: ${e.message}`)
    }
  }

  readEvents(): string[] {
    try {
      if (!fileIo.accessSync(this.eventsPathOf())) {
        return []
      }
      const text = fileIo.readTextSync(this.eventsPathOf())
      return text.split('\n').filter((s: string): boolean => s !== '')
    } catch (err) {
      return []
    }
  }

  // 写入 MagicDNS 探针请求。
  writeDnsProbeRequest(name: string, seq: number): void {
    const req: DnsProbeRequest = { name: name, seq: seq }
    this.writeAtomic(this.reqPathOf(), JSON.stringify(req), '探针请求')
  }

  // 读取待处理的探针请求，失败时返回 null。
  readDnsProbeRequest(): DnsProbeRequest | null {
    try {
      if (!fileIo.accessSync(this.reqPathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.reqPathOf())
      if (text === '') {
        return null
      }
      const req = JSON.parse(text) as DnsProbeRequest
      if (typeof req.name !== 'string' || !Number.isFinite(req.seq)) {
        return null
      }
      return req
    } catch (err) {
      return null
    }
  }
}
