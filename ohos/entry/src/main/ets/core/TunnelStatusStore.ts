//
import { fileIo } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { process } from '@kit.ArkTS'


export interface GoPeer {
  ip: string
  name?: string
  online: boolean
}

export interface GoPing {
  target: string
  type: string
  ok: boolean
  latencyMs: number
  nodeName?: string
  via?: string
  error?: string
}

export interface ExitNodeOption {
  ip: string
  name?: string
  online: boolean
  active: boolean
}

export interface GoCoreStatus {
  state: string
  backendState?: string
  nodeIPs?: string[]
  hostName?: string
  dnsName?: string
  magicDNSSuffix?: string
  peers?: number
  peersOnline?: number
  peerList?: GoPeer[]
  exitNodeWant?: string
  exitNode?: string
  exitNodes?: ExitNodeOption[]
  tunFd?: number
  tunStats?: string
  pingBusy?: boolean
  pings?: GoPing[]
  pathPings?: GoPing[]
  dnsProbe?: string
  dnsProbeSeq?: number
  error?: string
  failKind?: string
  authUrl?: string
  health?: string[]
  logs?: string[]
  elapsedMs?: number
}

// UI -> 扩展进程的 MagicDNS 探针请求。name 为空表示让 Go 自动挑目标。
export interface DnsProbeRequest {
  name: string
  seq: number
}

// 扩展进程写、UI 进程读的一行快照。
export interface TunnelSnapshot {
  updatedAt: number
  core: GoCoreStatus
}

const STATUS_FILE = 'arkmesh_status.json'

const DNS_PROBE_REQ_FILE = 'arkmesh_dnsprobe_req.json'

export const SNAPSHOT_STALE_MS = 8000

//
//
export interface TunnelHeart {
  at: number
  pid: number
  state: string
}

const HEART_FILE = 'arkmesh_heart.json'
const EVENTS_FILE = 'arkmesh_events.log'

export const HEART_STALE_MS = 8000

// 事件流水的行数上限。只在状态跃迁、保活结果、进程生死时写, 一次连接几十行。
const EVENT_KEEP_LINES = 200

export class TunnelStatusStore {
  private readonly dir: string

  constructor(filesDir: string) {
    this.dir = filesDir
  }

  private pathOf(): string {
    return `${this.dir}/${STATUS_FILE}`
  }

  private tmpPathOf(): string {
    return `${this.dir}/${STATUS_FILE}.tmp`
  }

  private reqPathOf(): string {
    return `${this.dir}/${DNS_PROBE_REQ_FILE}`
  }

  write(core: GoCoreStatus): void {
    const snap: TunnelSnapshot = { updatedAt: Date.now(), core: core }
    this.writeRaw(JSON.stringify(snap))
  }

  writeStopped(): void {
    const stopped: GoCoreStatus = { state: 'stopped' }
    const snap: TunnelSnapshot = { updatedAt: Date.now(), core: stopped }
    this.writeRaw(JSON.stringify(snap))
  }

  private writeRaw(text: string): void {
    let fd = -1
    try {
      const f = fileIo.openSync(this.tmpPathOf(),
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      fd = f.fd
      fileIo.writeSync(fd, text)
      fileIo.closeSync(fd)
      fd = -1
      fileIo.renameSync(this.tmpPathOf(), this.pathOf())
    } catch (err) {
      const e = err as BusinessError
      console.error(`[TunnelStatus] 写状态文件失败: ${e.message}`)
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

  read(): TunnelSnapshot | null {
    try {
      if (!fileIo.accessSync(this.pathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.pathOf())
      if (text === '') {
        return null
      }
      return JSON.parse(text) as TunnelSnapshot
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[TunnelStatus] 读状态文件失败: ${e.message}`)
      return null
    }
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
    try {
      const f = fileIo.openSync(this.heartPathOf(),
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      fileIo.writeSync(f.fd, JSON.stringify(heart))
      fileIo.closeSync(f.fd)
    } catch (err) {
      const e = err as BusinessError
      console.warn(`[TunnelStatus] 写心跳失败: ${e.message}`)
    }
  }

  readHeart(): TunnelHeart | null {
    try {
      if (!fileIo.accessSync(this.heartPathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.heartPathOf())
      if (text === '') {
        return null
      }
      return JSON.parse(text) as TunnelHeart
    } catch (err) {
      return null
    }
  }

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

  writeDnsProbeRequest(name: string, seq: number): void {
    const req: DnsProbeRequest = { name: name, seq: seq }
    let fd = -1
    try {
      const f = fileIo.openSync(this.reqPathOf(),
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      fd = f.fd
      fileIo.writeSync(fd, JSON.stringify(req))
      fileIo.closeSync(fd)
      fd = -1
    } catch (err) {
      const e = err as BusinessError
      console.error(`[TunnelStatus] 写探针请求失败: ${e.message}`)
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd)
        } catch (closeErr) {
          const ce = closeErr as BusinessError
          console.warn(`[TunnelStatus] 关闭探针请求文件失败: ${ce.message}`)
        }
      }
    }
  }

  readDnsProbeRequest(): DnsProbeRequest | null {
    try {
      if (!fileIo.accessSync(this.reqPathOf())) {
        return null
      }
      const text = fileIo.readTextSync(this.reqPathOf())
      if (text === '') {
        return null
      }
      return JSON.parse(text) as DnsProbeRequest
    } catch (err) {
      return null
    }
  }
}
