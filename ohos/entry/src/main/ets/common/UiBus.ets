// 跨 Tab 的一次性意图传递。
//
export const DIAG_FOCUS_KEY = 'arkmeshDiagFocus'

export function requestDiagnostics(): void {
  AppStorage.setOrCreate(DIAG_FOCUS_KEY, Date.now())
}

export const CONNECTION_FOCUS_KEY = 'arkmeshConnFocus'

export function requestConnection(): void {
  AppStorage.setOrCreate(CONNECTION_FOCUS_KEY, Date.now())
}
