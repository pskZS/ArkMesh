import { accessibility } from '@kit.AccessibilityKit'

export const REDUCE_MOTION_KEY = 'arkmeshReduceMotion'
let listening = false

function publish(enabled: boolean): void {
  AppStorage.setOrCreate(REDUCE_MOTION_KEY, enabled)
}

export function initMotionPreference(): void {
  try {
    publish(accessibility.isAnimationReduceEnabledSync())
  } catch (err) {
    publish(false)
  }
  if (listening) {
    return
  }
  listening = true
  accessibility.onAnimationReduceStateChange((enabled: boolean) => {
    publish(enabled)
  })
}
