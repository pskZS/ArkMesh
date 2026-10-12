//

import nativeModule from 'libArkMesh.so'

const PROBE_TIMEOUT_MS = 90000
const PROBE_TIMEOUT_MSG = '超时: 探针 90 秒未返回, 系统调用可能被挂起, 详见 hilog'

function withProbeTimeout(task: Promise<string>): Promise<string> {
  return new Promise<string>((resolve) => {
    let settled = false
    const timer: number = setTimeout(() => {
      if (!settled) {
        settled = true
        console.error('arkmeshNative 探针超时(' + PROBE_TIMEOUT_MS + 'ms)')
        resolve(PROBE_TIMEOUT_MSG)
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
        resolve('调用异常: ' + e.message)
      }
    })
  })
}

class ArkMeshNativeImpl {
  coreSelfTest(): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreSelfTest())
    } catch (e) {
      console.error('arkmeshNative coreSelfTest error:', e)
      return Promise.resolve('调用异常: ' + JSON.stringify(e))
    }
  }

  /** 控制面网络检测(DNS/TCP/TLS/HTTPS)。异步 + 超时兜底, 语义同上。 */
  coreNetCheck(host: string): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreNetCheck(host))
    } catch (e) {
      console.error('arkmeshNative coreNetCheck error:', e)
      return Promise.resolve('调用异常: ' + JSON.stringify(e))
    }
  }

  /** 本机网卡枚举原语探测。异步 + 超时兜底, 语义同上。 */
  coreIfProbe(): Promise<string> {
    try {
      return withProbeTimeout(nativeModule.coreIfProbe())
    } catch (e) {
      console.error('arkmeshNative coreIfProbe error:', e)
      return Promise.resolve('调用异常: ' + JSON.stringify(e))
    }
  }

  coreControlUp(controlURL: string, authKey: string, hostname: string, stateDir: string,
    exitNode: string = ''): string {
    try {
      return nativeModule.coreControlUp(controlURL, authKey, hostname, stateDir, exitNode)
    } catch (e) {
      console.error('arkmeshNative coreControlUp error:', e)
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

  corePingPeers(type: string): string {
    try {
      return nativeModule.corePingPeers(type)
    } catch (e) {
      console.error('arkmeshNative corePingPeers error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

  coreDnsProbe(name: string, timeoutMs: number): string {
    try {
      return nativeModule.coreDnsProbe(name, timeoutMs)
    } catch (e) {
      console.error('arkmeshNative coreDnsProbe error:', e)
      return 'ERR ' + JSON.stringify(e)
    }
  }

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
