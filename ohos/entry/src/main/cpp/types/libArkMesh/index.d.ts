// 生产路径使用的 Go 核心类型契约。
declare namespace ArkMeshNative {
  export function coreSelfTest(): Promise<string>

  export function coreNetCheck(host: string): Promise<string>

  export function coreIfProbe(): Promise<string>

  export function coreControlUp(controlURL: string, authKey: string, hostname: string,
    stateDir: string, exitNode: string): string

  export function coreControlUpWithTun(controlURL: string, authKey: string, hostname: string,
    stateDir: string, exitNode: string, fd: number, mtu: number): string

  export function coreControlStatus(): string

  export function corePingPeers(type: string): string

  export function coreDnsProbe(name: string, timeoutMs: number): string

  export function coreControlDown(): string

  export function coreAttachTun(fd: number, mtu: number): string
}

export default ArkMeshNative
