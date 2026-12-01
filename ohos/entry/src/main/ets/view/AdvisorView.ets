import { GoCoreStatus, TunnelSnapshot, TunnelStatusStore } from '../core/TunnelStatusStore'
import { AdvisorQuestion, LocalAdvice, LocalAdvisor } from '../core/LocalAdvisor'
import { Card, SectionHead, ActionButton, ButtonVariant } from '../common/Components'
import { Icon, Palette, Space, Type } from '../common/Theme'
import { tr } from '../common/Locale'

@Component
export struct AdvisorView {
  @State answerCode: string = ''
  @State answerDetail: string = ''
  private core: GoCoreStatus | null = null

  aboutToAppear(): void {
    try {
      const context = this.getUIContext().getHostContext()
      if (context !== undefined) {
        const snapshot: TunnelSnapshot | null = new TunnelStatusStore(context.filesDir).read()
        this.core = snapshot === null ? null : snapshot.core
      }
    } catch (err) {
      this.core = null
    }
  }

  private ask(question: AdvisorQuestion): void {
    const advice: LocalAdvice = LocalAdvisor.advise(question, this.core)
    this.answerCode = advice.code
    this.answerDetail = advice.detail
  }

  private answerText(): Resource {
    switch (this.answerCode) {
      case 'no_status':
        return $r('app.string.advisor_no_status')
      case 'not_connected':
        return $r('app.string.advisor_not_connected')
      case 'failure_none':
        return $r('app.string.advisor_failure_none')
      case 'failure_needs_login':
      case 'failure_auth_rejected':
        return $r('app.string.advisor_failure_auth')
      case 'failure_dns':
      case 'failure_tls':
      case 'failure_unreachable':
      case 'failure_wrong_endpoint':
      case 'failure_timeout':
        return $r('app.string.advisor_failure_network')
      case 'failure_exit_node':
      case 'failure_tun':
        return $r('app.string.advisor_failure_tunnel')
      case 'speed_dns':
        return $r('app.string.advisor_speed_dns')
      case 'speed_health':
        return $r('app.string.advisor_speed_health')
      case 'speed_derp':
        return $r('app.string.advisor_speed_derp')
      case 'speed_direct':
        return $r('app.string.advisor_speed_direct')
      case 'speed_latency':
        return $r('app.string.advisor_speed_latency')
      case 'speed_reachable':
        return $r('app.string.advisor_speed_reachable')
      case 'speed_unknown':
        return $r('app.string.advisor_speed_unknown')
      case 'exit_off':
        return $r('app.string.advisor_exit_off')
      case 'exit_on':
        return $r('app.string.advisor_exit_on')
      default:
        return $r('app.string.advisor_failure_unknown')
    }
  }

  private formattedAnswer(): string {
    const latency = Number.parseInt(this.answerDetail, 10)
    if (this.answerCode === 'speed_derp') {
      return tr($r('app.string.advisor_speed_derp', latency))
    }
    if (this.answerCode === 'speed_direct') {
      return tr($r('app.string.advisor_speed_direct', latency))
    }
    if (this.answerCode === 'speed_latency') {
      return tr($r('app.string.advisor_speed_latency', latency))
    }
    if (this.answerCode === 'speed_reachable') {
      return tr($r('app.string.advisor_speed_reachable', latency))
    }
    if (this.answerCode === 'exit_off') {
      return tr($r('app.string.advisor_exit_off', Number.parseInt(this.answerDetail, 10)))
    }
    if (this.answerCode === 'exit_on') {
      const parts = this.answerDetail.split('|')
      return tr($r('app.string.advisor_exit_on', parts[0], Number.parseInt(parts.length > 1 ? parts[1] : '0', 10)))
    }
    return tr(this.answerText())
  }

  build() {
    Column({ space: Space.lg }) {
      Card() {
        SectionHead({ title: $r('app.string.advisor_title'), desc: $r('app.string.advisor_desc') })
        ActionButton({
          label: $r('app.string.advisor_speed'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.diagnostics,
          action: (): void => this.ask(AdvisorQuestion.Speed)
        })
        ActionButton({
          label: $r('app.string.advisor_failure'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.statusInfo,
          action: (): void => this.ask(AdvisorQuestion.Failure)
        })
        ActionButton({
          label: $r('app.string.advisor_exit'),
          variant: ButtonVariant.Neutral,
          symbol: Icon.server,
          action: (): void => this.ask(AdvisorQuestion.Exit)
        })
      }
      if (this.answerCode !== '') {
        Card() {
          Text(this.formattedAnswer())
            .fontSize(Type.body)
            .fontColor(Palette.textPrimary)
            .lineHeight(Type.bodyLine)
            .width('100%')
          if (this.answerDetail !== '' && this.answerCode !== 'exit_on' && this.answerCode !== 'exit_off'
            && !this.answerCode.startsWith('speed_derp') && !this.answerCode.startsWith('speed_direct')
            && this.answerCode !== 'speed_latency' && this.answerCode !== 'speed_reachable') {
            Text(this.answerDetail)
              .fontSize(Type.micro)
              .fontColor(Palette.textTertiary)
              .lineHeight(Type.microLine)
              .width('100%')
              .copyOption(CopyOptions.LocalDevice)
          }
        }
      }
    }
    .width('100%')
  }
}
