//
import { fileIo } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'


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
