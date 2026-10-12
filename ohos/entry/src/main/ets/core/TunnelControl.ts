// UI 侧对 VPN 扩展的启停封装。
//
import { vpnExtension } from '@kit.NetworkKit'
import { Want } from '@kit.AbilityKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import { fileIo } from '@kit.CoreFileKit'
import { storageUtils } from './StorageUtils'

const BUNDLE_NAME = 'com.arkmesh.client'
const ABILITY_NAME = 'ArkMeshVpnAbility'

const RESTART_DELAY_MS = 2000

export class TunnelStartError extends Error {
}

export class TunnelControl {
  static defaultMachineName(): string {
    const raw: string = deviceInfo.marketName !== '' ? deviceInfo.marketName : deviceInfo.productModel
    let out: string = ''
    for (let i = 0; i < raw.length; i++) {
      const c: string = raw.charAt(i).toLowerCase()
      if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
        out += c
      } else if (c === ' ' || c === '-' || c === '_') {
        out += '-'
      }
    }
    while (out.startsWith('-')) {
      out = out.substring(1)
    }
    while (out.endsWith('-')) {
      out = out.substring(0, out.length - 1)
    }
    return out !== '' ? out : 'arkmesh-device'
  }

  static machineName(): string {
    let stored: string = storageUtils.getString('machineName', '')
    if (stored === '' || stored === 'harmony-device' || stored === 'arkmesh-harmony') {
      stored = TunnelControl.defaultMachineName()
      storageUtils.setString('machineName', stored)
      storageUtils.flush()
    }
    return stored
  }

  // 出口节点 IP, 空串表示不经过出口节点。
  static exitNodeIP(): string {
    const ip = storageUtils.getString('exitNodeIP', '')
    if (ip !== '') {
      return ip
    }
    const legacy = storageUtils.getString('exitNode', '')
    if (legacy !== '') {
      storageUtils.setString('exitNodeIP', legacy)
      storageUtils.delete('exitNode')
      storageUtils.flush()
      return legacy
    }
    return ''
  }

  static exitNodeName(): string {
    return storageUtils.getString('exitNodeName', '')
  }

  static setExitNode(ip: string, name: string): void {
    storageUtils.setString('exitNodeIP', ip)
    storageUtils.setString('exitNodeName', name)
    storageUtils.flush()
  }

  // 从 https://host[:port]/path 里取出 host。
  static extractHost(url: string): string {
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

  static isPlausibleHost(host: string): boolean {
    if (host === '' || host.length > 253) {
      return false
    }
    for (let i = 0; i < host.length; i++) {
      const c = host.charCodeAt(i)
      const isAlnum = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
      const isPunct = c === 0x2D || c === 0x2E || c === 0x5F || c === 0x3A || c === 0x5B || c === 0x5D
      if (!isAlnum && !isPunct) {
        return false
      }
    }
    return true
  }

  //
  static identityDir(filesDir: string, serverUrl: string): string {
    const root = filesDir + '/nodes'
    const host = TunnelControl.extractHost(serverUrl)
    if (host === '') {
      return root
    }
    return `${root}/${host.replace(/[^a-zA-Z0-9.]/g, '_')}-${TunnelControl.urlTag(serverUrl)}`
  }

  static migrateLegacyIdentity(filesDir: string, serverUrl: string): string {
    const target = TunnelControl.identityDir(filesDir, serverUrl)
    try {
      const legacy = filesDir + '/tsnet'
      if (fileIo.accessSync(legacy) && !fileIo.accessSync(target)) {
        fileIo.mkdirSync(filesDir + '/nodes', true)
        fileIo.renameSync(legacy, target)
        console.info(`[TunnelControl] 已迁移旧身份目录 -> ${target}`)
      }
    } catch (err) {
      console.warn('[TunnelControl] 迁移旧身份目录失败(继续用新目录): ' + JSON.stringify(err))
    }
    return target
  }

  static eraseIdentity(filesDir: string, serverUrl: string): boolean {
    return TunnelControl.removeTree(TunnelControl.identityDir(filesDir, serverUrl))
  }

  private static removeTree(path: string): boolean {
    try {
      if (!fileIo.accessSync(path)) {
        return true
      }
      for (const name of fileIo.listFileSync(path)) {
        const child = `${path}/${name}`
        if (fileIo.lstatSync(child).isDirectory()) {
          if (!TunnelControl.removeTree(child)) {
            return false
          }
        } else {
          fileIo.unlinkSync(child)
        }
      }
      fileIo.rmdirSync(path)
      return true
    } catch (err) {
      console.warn(`[TunnelControl] 删除身份目录失败: ${path} ` + JSON.stringify(err))
      return false
    }
  }

  private static urlTag(url: string): string {
    let h = 5381
    for (let i = 0; i < url.length; i++) {
      h = ((h << 5) + h + url.charCodeAt(i)) | 0
    }
    return Math.abs(h).toString(36)
  }

  //
  //
  static async start(): Promise<void> {
    const serverUrl = storageUtils.getString('serverUrl', '')
    const authKey = storageUtils.getString('authKey', '')
    // 只有控制面地址是必需的: 预授权密钥留空时走浏览器交互式登录(服务端需开启该能力)。
    if (serverUrl === '') {
      throw new TunnelStartError('请先在设置里填写控制面地址')
    }
    const host = TunnelControl.extractHost(serverUrl)
    if (!TunnelControl.isPlausibleHost(host)) {
      throw new TunnelStartError('控制面地址格式不对: 只接受 ASCII 域名或 IP(如 headscale.example.com)')
    }
    try {
      await TunnelControl.stop()
    } catch (err) {
      console.warn('[TunnelControl] stop 失败(继续启动): ' + JSON.stringify(err))
    }
    await new Promise<void>((resolve) => setTimeout(resolve, RESTART_DELAY_MS))

    const want: Want = {
      bundleName: BUNDLE_NAME,
      abilityName: ABILITY_NAME,
      parameters: {
        serverUrl: serverUrl,
        authKey: authKey,
        // 设备名称在设置页可改, 改完下次连接生效(headscale 里会跟着改名)
        hostname: TunnelControl.machineName(),
        exitNode: TunnelControl.exitNodeIP(),
        goTunnel: 1
      }
    }
    try {
      return await vpnExtension.startVpnExtensionAbility(want)
    } catch (err) {
      throw new Error('启动扩展异常: ' + JSON.stringify(err))
    }
  }

  static stop(): Promise<void> {
    const want: Want = {
      bundleName: BUNDLE_NAME,
      abilityName: ABILITY_NAME
    }
    try {
      return vpnExtension.stopVpnExtensionAbility(want)
    } catch (err) {
      return Promise.reject(new Error('停止扩展异常: ' + JSON.stringify(err)))
    }
  }
}
