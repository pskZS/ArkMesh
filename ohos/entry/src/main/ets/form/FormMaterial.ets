import { uiMaterial } from '@kit.ArkUI'

export function formImmersiveMaterial(): SystemUiMaterial | undefined {
  try {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      return new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.REGULAR,
        materialColor: Color.Transparent,
        applyShadow: true,
        interactive: true,
        lightEffect: { color: Color.White }
      })
    }
  } catch (err) {
    return undefined
  }
  return undefined
}
