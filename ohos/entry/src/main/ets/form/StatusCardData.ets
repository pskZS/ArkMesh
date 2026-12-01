import { formBindingData } from '@kit.FormKit'
import { formatBytes, formatSpeed } from '../common/TrafficFormat'
import {
  ExitNodeOption, GoCoreStatus, TunnelSnapshot, TunnelStatusStore, SNAPSHOT_STALE_MS
} from '../core/TunnelStatusStore'

interface StatusCardData {
  revision: number
  status: string
  meshIP: string
  exitNode: string
  downloadSpeed: string
  uploadSpeed: string
  sessionTraffic: string
  hasExitOptions: boolean
  exitNames: string[]
  exitIPs: string[]
}

function disconnectedData(): StatusCardData {
  return {
    revision: Date.now(),
    status: 'disconnected', meshIP: '', exitNode: '', downloadSpeed: formatSpeed(0),
    uploadSpeed: formatSpeed(0), sessionTraffic: formatBytes(0), hasExitOptions: false,
    exitNames: [], exitIPs: []
  }
}

function activeExitNode(core: GoCoreStatus): string {
  const activeIP = core.exitNode !== undefined ? core.exitNode : ''
  if (activeIP === '') {
    return ''
  }
  const options: ExitNodeOption[] = core.exitNodes !== undefined ? core.exitNodes : []
  for (const option of options) {
    if (option.ip === activeIP && option.name !== undefined && option.name !== '') {
      return option.name
    }
  }
  return activeIP
}

function readStatusCardData(filesDir: string): StatusCardData {
  const snapshot: TunnelSnapshot | null = new TunnelStatusStore(filesDir).read()
  if (snapshot === null || snapshot.core.state === 'stopped'
    || Date.now() - snapshot.updatedAt > SNAPSHOT_STALE_MS) {
    return disconnectedData()
  }
  const core = snapshot.core
  let status = 'connecting'
  if (core.state === 'up') {
    status = 'connected'
  } else if (core.state === 'failed') {
    status = 'error'
  }
  const nodeIPs = core.nodeIPs !== undefined ? core.nodeIPs : []
  const exitOptions = core.exitNodes !== undefined ? core.exitNodes : []
  const exitNames: string[] = []
  const exitIPs: string[] = []
  for (const option of exitOptions) {
    if (option.online) {
      exitNames.push(option.name !== undefined && option.name !== '' ? option.name : option.ip)
      exitIPs.push(option.ip)
    }
  }
  return {
    revision: Date.now(),
    status: status,
    meshIP: nodeIPs.length > 0 ? nodeIPs[0] : '',
    exitNode: activeExitNode(core),
    downloadSpeed: formatSpeed(core.downloadBps),
    uploadSpeed: formatSpeed(core.uploadBps),
    sessionTraffic: formatBytes(core.downloadBytes + core.uploadBytes),
    hasExitOptions: exitIPs.length > 0,
    exitNames: exitNames,
    exitIPs: exitIPs
  }
}

export function statusCardBinding(filesDir: string): formBindingData.FormBindingData {
  return formBindingData.createFormBindingData(readStatusCardData(filesDir))
}
