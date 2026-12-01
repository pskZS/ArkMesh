import { GoCoreStatus, GoPing } from './TunnelStatusStore'

export enum AdvisorQuestion {
  Speed = 'speed',
  Failure = 'failure',
  Exit = 'exit'
}

export interface LocalAdvice {
  code: string
  detail: string
}

export interface ConnectionQuality {
  path: string
  latencyMs: number
  dnsOk: boolean
  handshakeAgeSec: number
  issueCode: string
}

function bestPath(core: GoCoreStatus): GoPing | null {
  const paths = core.pathPings !== undefined ? core.pathPings : []
  let best: GoPing | null = null
  for (const path of paths) {
    if (!path.ok) {
      continue
    }
    if (best === null || path.latencyMs < best.latencyMs) {
      best = path
    }
  }
  return best
}

export function inspectQuality(core: GoCoreStatus): ConnectionQuality {
  const path = bestPath(core)
  const dns = core.dnsProbe !== undefined ? core.dnsProbe : ''
  const handshake = core.lastHandshakeMs !== undefined ? core.lastHandshakeMs : 0
  const age = handshake > 0 ? Math.max(0, Math.round((Date.now() - handshake) / 1000)) : -1
  let issue = ''
  if (dns.startsWith('ERR') || dns.indexOf('NXDOMAIN') >= 0 || dns.indexOf('SERVFAIL') >= 0) {
    issue = 'dns'
  } else if (core.health !== undefined && core.health.length > 0) {
    issue = 'health'
  } else if (path !== null && path.latencyMs > 250) {
    issue = 'latency'
  }
  return {
    path: path === null ? 'unknown' : (path.via !== undefined && path.via.startsWith('direct') ? 'direct'
      : (path.via !== undefined && path.via.startsWith('derp') ? 'derp' : 'reachable')),
    latencyMs: path === null ? -1 : path.latencyMs,
    dnsOk: dns !== '' && !(dns.startsWith('ERR') || dns.indexOf('NXDOMAIN') >= 0 || dns.indexOf('SERVFAIL') >= 0),
    handshakeAgeSec: age,
    issueCode: issue
  }
}

export class LocalAdvisor {
  static advise(question: AdvisorQuestion, core: GoCoreStatus | null): LocalAdvice {
    if (core === null) {
      return { code: 'no_status', detail: '' }
    }
    if (question === AdvisorQuestion.Failure || core.state === 'failed') {
      return LocalAdvisor.failureAdvice(core)
    }
    if (core.state !== 'up') {
      return { code: 'not_connected', detail: core.state }
    }
    if (question === AdvisorQuestion.Exit) {
      const active = core.exitNode !== undefined ? core.exitNode : ''
      const routes = core.routes !== undefined ? core.routes.length : 0
      return {
        code: active === '' ? 'exit_off' : 'exit_on',
        detail: active === '' ? `${routes}` : `${active}|${routes}`
      }
    }
    return LocalAdvisor.speedAdvice(core)
  }

  private static failureAdvice(core: GoCoreStatus): LocalAdvice {
    if (core.state !== 'failed') {
      return { code: 'failure_none', detail: '' }
    }
    const kind = core.failKind !== undefined ? core.failKind : 'unknown'
    const known = ['needs_login', 'auth_rejected', 'dns', 'tls', 'unreachable', 'wrong_endpoint',
      'exit_node', 'tun', 'timeout']
    return {
      code: known.indexOf(kind) >= 0 ? `failure_${kind}` : 'failure_unknown',
      detail: core.error !== undefined ? core.error : ''
    }
  }

  private static speedAdvice(core: GoCoreStatus): LocalAdvice {
    const quality = inspectQuality(core)
    if (quality.issueCode === 'dns') {
      return { code: 'speed_dns', detail: core.dnsProbe !== undefined ? core.dnsProbe : '' }
    }
    if (quality.issueCode === 'health') {
      return { code: 'speed_health', detail: (core.health !== undefined ? core.health : []).join('\n') }
    }
    if (quality.path === 'derp') {
      return { code: 'speed_derp', detail: `${quality.latencyMs}` }
    }
    if (quality.path === 'direct' || quality.path === 'reachable') {
      return {
        code: quality.latencyMs > 250 ? 'speed_latency' : 'speed_direct',
        detail: `${quality.latencyMs}`
      }
    }
    const pings = core.pings !== undefined ? core.pings : []
    for (const ping of pings) {
      if (ping.ok) {
        return { code: 'speed_reachable', detail: `${ping.latencyMs}` }
      }
    }
    return { code: 'speed_unknown', detail: '' }
  }
}
