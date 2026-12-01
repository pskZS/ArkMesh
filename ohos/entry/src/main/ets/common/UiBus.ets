// 跨 Tab 的一次性意图传递。
export const DIAG_FOCUS_KEY = 'arkmeshDiagFocus'

export function requestDiagnostics(): void {
  AppStorage.setOrCreate(DIAG_FOCUS_KEY, Date.now())
}

// 跳转到设置配置页的递增 token。
export const CONNECTION_FOCUS_KEY = 'arkmeshConnFocus'

export function requestConnection(): void {
  AppStorage.setOrCreate(CONNECTION_FOCUS_KEY, Date.now())
}

// 设置二级页打开状态，用于禁用主页 Tab 手势。
export const SUBPAGE_OPEN_KEY = 'arkmeshSubPageOpen'

export function setSubPageOpen(open: boolean): void {
  AppStorage.setOrCreate(SUBPAGE_OPEN_KEY, open)
}

export const ADVISOR_FOCUS_KEY = 'arkmeshAdvisorFocus'

export function requestAdvisor(): void {
  AppStorage.setOrCreate(ADVISOR_FOCUS_KEY, Date.now())
}

export const HOME_RETURN_KEY = 'arkmeshHomeReturn'
export const HOME_TAB_KEY = 'arkmeshHomeTab'

export function markHomeReturn(): void {
  markProgrammaticTab()
  AppStorage.setOrCreate(HOME_RETURN_KEY, Date.now())
}

export function clearHomeReturn(): void {
  AppStorage.setOrCreate(HOME_RETURN_KEY, 0)
}

export function requestHomeTab(): void {
  clearHomeReturn()
  markProgrammaticTab()
  AppStorage.setOrCreate(HOME_TAB_KEY, Date.now())
}

export const PROGRAMMATIC_TAB_KEY = 'arkmeshProgrammaticTab'

export function markProgrammaticTab(): void {
  AppStorage.setOrCreate(PROGRAMMATIC_TAB_KEY, true)
}

export function consumeProgrammaticTab(): boolean {
  const programmatic = AppStorage.get<boolean>(PROGRAMMATIC_TAB_KEY) === true
  AppStorage.setOrCreate(PROGRAMMATIC_TAB_KEY, false)
  return programmatic
}

export function clearFocusIntent(key: string): void {
  AppStorage.setOrCreate(key, 0)
}
