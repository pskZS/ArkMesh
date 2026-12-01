import { Want } from '@kit.AbilityKit'
import { FormExtensionAbility, formBindingData, formInfo } from '@kit.FormKit'
import { TunnelStatusStore } from '../core/TunnelStatusStore'
import { statusCardBinding } from './StatusCardData'

export default class ArkMeshFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const value = want.parameters !== undefined
      ? want.parameters[formInfo.FormParam.IDENTITY_KEY] : undefined
    if (typeof value === 'string' && value !== '') {
      new TunnelStatusStore(this.context.filesDir).addFormId(value)
    } else if (typeof value === 'number' && Number.isFinite(value)) {
      new TunnelStatusStore(this.context.filesDir).addFormId(`${value}`)
    }
    return statusCardBinding(this.context.filesDir)
  }

  onUpdateForm(_formId: string): formBindingData.FormBindingData {
    return statusCardBinding(this.context.filesDir)
  }

  onRemoveForm(formId: string): void {
    new TunnelStatusStore(this.context.filesDir).removeFormId(formId)
  }

  onFormEvent(_formId: string, _message: string): void {
  }
}
