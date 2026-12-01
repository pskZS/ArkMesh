// NAPI 原生模块封装。

import nativeModule from 'libArkMesh.so'
import { tr } from '../common/Locale'

// 探针调用的兜底超时。
const PROBE_TIMEOUT_MS = 90000

function withProbeTimeout(task: Promise<string>): Promise<string> {
  return new Promise<string>((resolve) => {
    let settled = false
    const timer: number = setTimeout(() => {
      if (!settled) {
        settled = true
        console.error('arkmeshNative 探针超时(' + PROBE_TIMEOUT_MS + 'ms)')
        resolve(tr($r('app.string.probe_timeout')))
      }
    }, PROBE_TIMEOUT_MS)
    task.then((v: string) => {
      if (!settled) {
        settled = true
        clearTimeout(timer)
        resolve(v)
      }
    }).catch((e: Error) => {
      if (!settled) {
        settled = true
        clearTimeout(timer)
        console.error('arkmeshNative 探针异常:', e)
        resolve(tr($r('app.string.probe_call_failed', e.message)))
      }
    })
  })
}

class ArkMeshNativeImpl {
  /** Go 核心自检，返回 Promise。 */
  coreSelfTest(): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreSelfTest())
    } catch (e) {
      console.error('arkmeshNative coreSelfTest error:', e)
      return Promise.resolve(tr($r('app.string.probe_call_failed', JSON.stringify(e))))
    }
  }

  /** 控制面网络检测(DNS/TCP/TLS/HTTPS)。异步 + 超时兜底, 语义同上。 */
  coreNetCheck(host: string): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreNetCheck(host))
    } catch (e) {
      console.error('arkmeshNative coreNetCheck error:', e)
      return Promise.resolve(tr($r('app.string.probe_call_failed', JSON.stringify(e))))
    }
  }

  /** 本机网卡枚举原语探测。异步 + 超时兜底, 语义同上。 */
  coreIfProbe(): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreIfProbe())
    } catch (e) {
      console.error('arkmeshNative coreIfProbe error:', e)
      return Promise.resolve(tr($r('app.string.probe_call_failed', JSON.stringify(e))))
    }
  }

  // exitNode 为空串表示不使用出口节点。
  coreControlUp(controlURL: string, authKey: string, hostname: string, stateDir: string,
    exitNode: string = ''): string {
    try {
      return nativeModule.coreControlUp(controlURL, authKey, hostname, stateDir, exitNode)
    } catch (e) {
      console.error('arkmeshNative coreControlUp error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  coreControlUpWithTun(controlURL: string, authKey: string, hostname: string, stateDir: string,
    exitNode: string, fd: number, mtu: number): string {
    try {
      return nativeModule.coreControlUpWithTun(controlURL, authKey, hostname, stateDir, exitNode, fd, mtu)
    } catch (e) {
      console.error('arkmeshNative coreControlUpWithTun error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  coreControlStatus(): string {
    try {
      return nativeModule.coreControlStatus()
    } catch (e) {
      console.error('arkmeshNative coreControlStatus error:', e)
      return '{"state":"error","error":' + JSON.stringify(String(e)) + '}'
    }
  }

  coreControlDown(): string {
    try {
      return nativeModule.coreControlDown()
    } catch (e) {
      console.error('arkmeshNative coreControlDown error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  /** 发起隧道内 ping；结果通过 coreControlStatus() 读取，type 为 TSMP、ICMP 或 disco。 */
  corePingPeers(type: string): string {
    try {
      return nativeModule.corePingPeers(type)
    } catch (e) {
      console.error('arkmeshNative corePingPeers error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  /** 在隧道内执行 MagicDNS 查询；name 为空时自动选择目标，需在 state=up 后调用。 */
  coreDnsProbe(name: string, timeoutMs: number): string {
    try {
      return nativeModule.coreDnsProbe(name, timeoutMs)
    } catch (e) {
      console.error('arkmeshNative coreDnsProbe error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  /** 挂载 VPN fd；返回空串表示已受理。 */
  coreAttachTun(fd: number, mtu: number): string {
    try {
      return nativeModule.coreAttachTun(fd, mtu)
    } catch (e) {
      console.error('arkmeshNative coreAttachTun error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }
}

export const arkmeshNative = new ArkMeshNativeImpl()
