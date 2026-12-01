import { connection } from '@kit.NetworkKit'
import { BusinessError } from '@kit.BasicServicesKit'

export interface NetworkStatus {
  isConnected: boolean
  netType: string
  isWifi: boolean
  isCellular: boolean
}

class NetworkMonitorImpl {
  private netConnection: connection.NetConnection | null = null
  private currentStatus: NetworkStatus = {
    isConnected: false,
    netType: 'none',
    isWifi: false,
    isCellular: false
  }
  private currentNetId = 0
  private initialized = false
  private statusChangeListeners: Array<(status: NetworkStatus) => void> = []
  private disconnectListeners: Array<() => void> = []
  private reconnectListeners: Array<() => void> = []

  startMonitoring(): void {
    if (this.netConnection !== null) {
      return
    }
    try {
      const net = connection.getDefaultNetSync()
      this.currentNetId = net.netId
      this.currentStatus.isConnected = net.netId !== 0
    } catch (err) {
      this.currentStatus.isConnected = false
    }

    try {
      const monitor = connection.createNetConnection()
      this.netConnection = monitor
      monitor.on('netAvailable', (net: connection.NetHandle) => {
        if (this.isVpnNetwork(net)) {
          return
        }
        const changed = this.initialized && net.netId !== this.currentNetId
        const recovered = this.initialized && !this.currentStatus.isConnected
        this.initialized = true
        this.currentNetId = net.netId
        this.currentStatus.isConnected = true
        this.notifyStatusChange()
        if (changed || recovered) {
          this.notifyReconnect()
        }
      })
      monitor.on('netUnavailable', () => {
        let defaultNetId = 0
        try {
          defaultNetId = connection.getDefaultNetSync().netId
        } catch (err) {
          defaultNetId = 0
        }
        if (defaultNetId !== 0) {
          this.currentNetId = defaultNetId
          this.currentStatus.isConnected = true
          this.notifyStatusChange()
          return
        }
        this.initialized = true
        this.currentNetId = 0
        this.currentStatus.isConnected = false
        this.currentStatus.netType = 'none'
        this.currentStatus.isWifi = false
        this.currentStatus.isCellular = false
        this.notifyStatusChange()
        this.notifyDisconnect()
      })
      monitor.on('netCapabilitiesChange', (data: connection.NetCapabilityInfo) => {
        if (data.netCap.bearerTypes.indexOf(connection.NetBearType.BEARER_VPN) >= 0) {
          return
        }
        const changed = this.initialized && data.netHandle.netId !== this.currentNetId
        this.initialized = true
        this.currentNetId = data.netHandle.netId
        this.currentStatus.isConnected = true
        const bearers = data.netCap.bearerTypes
        this.currentStatus.isWifi = bearers.indexOf(connection.NetBearType.BEARER_WIFI) >= 0
        this.currentStatus.isCellular = bearers.indexOf(connection.NetBearType.BEARER_CELLULAR) >= 0
        this.currentStatus.netType = this.currentStatus.isWifi ? 'wifi'
          : (this.currentStatus.isCellular ? 'cellular' : 'other')
        this.notifyStatusChange()
        if (changed) {
          this.notifyReconnect()
        }
      })
      monitor.register((err: BusinessError) => {
        if (err) {
          console.error('[NetworkMonitor] 注册失败: ' + err.message)
          this.netConnection = null
        }
      })
    } catch (err) {
      const e = err as Error
      console.error('[NetworkMonitor] 启动失败: ' + e.message)
      this.netConnection = null
    }
  }

  stopMonitoring(): void {
    const monitor = this.netConnection
    if (monitor === null) {
      return
    }
    this.netConnection = null
    try {
      monitor.unregister((err: BusinessError) => {
        if (err) {
          console.error('[NetworkMonitor] 注销失败: ' + err.message)
        }
      })
    } catch (err) {
      const e = err as Error
      console.error('[NetworkMonitor] 注销异常: ' + e.message)
    }
  }

  private isVpnNetwork(net: connection.NetHandle): boolean {
    try {
      const capabilities = connection.getNetCapabilitiesSync(net)
      return capabilities.bearerTypes.indexOf(connection.NetBearType.BEARER_VPN) >= 0
    } catch (err) {
      return false
    }
  }

  getCurrentStatus(): NetworkStatus {
    return this.currentStatus
  }

  onStatusChange(listener: (status: NetworkStatus) => void): void {
    this.statusChangeListeners.push(listener)
  }

  onDisconnect(listener: () => void): void {
    this.disconnectListeners.push(listener)
  }

  onReconnect(listener: () => void): void {
    this.reconnectListeners.push(listener)
  }

  private notifyStatusChange(): void {
    const snapshot: NetworkStatus = {
      isConnected: this.currentStatus.isConnected,
      netType: this.currentStatus.netType,
      isWifi: this.currentStatus.isWifi,
      isCellular: this.currentStatus.isCellular
    }
    for (const listener of this.statusChangeListeners) {
      listener(snapshot)
    }
  }

  private notifyDisconnect(): void {
    for (const listener of this.disconnectListeners) {
      listener()
    }
  }

  private notifyReconnect(): void {
    for (const listener of this.reconnectListeners) {
      listener()
    }
  }
}

export const networkMonitor = new NetworkMonitorImpl()
