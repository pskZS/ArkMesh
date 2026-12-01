import { uiMaterial } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import { REDUCE_MOTION_KEY } from './Motion'

export function supportsImmersiveMaterial(): boolean {
  if (deviceInfo.sdkApiVersion < 26) {
    return false
  }
  try {
    if (deviceInfo.apiAvailable('26.0.0')) {
      return uiMaterial.isImmersiveMaterialSupported()
    }
  } catch (err) {
    return false
  }
  return false
}

export function immersiveCardMaterial(): SystemUiMaterial | undefined {
  if (deviceInfo.sdkApiVersion < 26) {
    return undefined
  }
  if (!supportsImmersiveMaterial()) {
    return undefined
  }
  if (deviceInfo.apiAvailable('26.0.0')) {
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.REGULAR,
      materialColor: Color.Transparent,
      applyShadow: true,
      interactive: false
    })
  }
  return undefined
}

export function immersiveTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (deviceInfo.sdkApiVersion < 26) {
    return undefined
  }
  if (!supportsImmersiveMaterial()) {
    return undefined
  }
  const reduceMotion = AppStorage.get<boolean>(REDUCE_MOTION_KEY)
  const interactive = reduceMotion !== true
  if (deviceInfo.apiAvailable('26.0.0')) {
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      materialColor: Color.Transparent,
      applyShadow: true,
      interactive: interactive,
      lightEffect: interactive ? { color: Color.White } : null
    })
  }
  return undefined
}
