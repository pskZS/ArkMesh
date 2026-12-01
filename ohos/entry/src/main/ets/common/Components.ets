// ArkMesh 通用组件。
import { Palette, Type, Space, Radius, Size, Icon, Tone, toneColor, toneIcon } from './Theme'
import { textOf, tr } from './Locale'
import { DiagItem, DiagStatus, countStatus, parseDiag, sortDiag } from './DiagParser'
import { immersiveCardMaterial, supportsImmersiveMaterial } from './Material'
import { deviceInfo } from '@kit.BasicServicesKit'

@Builder
function EmptySlot() {
}

// 密码框自绘小眼睛点开后, 明文保持多久再自动遮蔽。
const REVEAL_HOLD_MS: number = 5000

export enum ButtonVariant {
  Primary,
  Neutral,
  Danger
}

// 卡片容器：全站统一的白/深色面板。内容通过尾随闭包传进来。
@Component
export struct Card {
  @BuilderParam content: () => void = EmptySlot
  @Prop immersive: boolean = false
  @State materialSupported: boolean = false

  aboutToAppear(): void {
    this.materialSupported = this.immersive && supportsImmersiveMaterial()
  }

  @Builder
  standardCard() {
    Column({ space: Space.md }) {
      this.content()
    }
    .width('100%')
    .padding(Space.lg)
    .backgroundColor(Palette.card)
    .borderRadius(Radius.lg)
    .alignItems(HorizontalAlign.Start)
    .shadow(ShadowStyle.OUTER_DEFAULT_SM)
  }

  build() {
    if (deviceInfo.sdkApiVersion >= 26 && this.immersive && this.materialSupported) {
      if (deviceInfo.apiAvailable('26.0.0')) {
        Column({ space: Space.md }) {
          this.content()
        }
        .width('100%')
        .padding(Space.lg)
        .backgroundColor(Color.Transparent)
        .borderRadius(Radius.lg)
        .clip(true)
        .alignItems(HorizontalAlign.Start)
        .systemMaterial(immersiveCardMaterial())
      } else {
        this.standardCard()
      }
    } else {
      this.standardCard()
    }
  }
}

// 卡片标题 + 一句说明。说明可省。
@Component
export struct SectionHead {
  @Prop title: ResourceStr = ''
  @Prop desc: ResourceStr = ''

  build() {
    Column({ space: Space.xs }) {
      Text(this.title)
        .fontSize(Type.section)
        .fontWeight(FontWeight.Bold)
        .fontColor(Palette.textPrimary)
        .lineHeight(Type.sectionLine)
      if (this.desc !== '') {
        Text(this.desc)
          .fontSize(Type.caption)
          .fontColor(Palette.textSecondary)
          .lineHeight(Type.captionLine)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

// 状态圆点。只认 tone，颜色由 token 决定。
@Component
export struct StatusDot {
  @Prop tone: Tone = Tone.Neutral

  build() {
    Circle()
      .width(Space.sm)
      .height(Space.sm)
      .foregroundColor(toneIcon(this.tone))
      .accessibilityText(this.label())
  }

  private label(): string {
    switch (this.tone) {
      case Tone.Ok:
        return tr($r('app.string.a11y_status_ok'))
      case Tone.Warn:
        return tr($r('app.string.a11y_status_warn'))
      case Tone.Danger:
        return tr($r('app.string.a11y_status_danger'))
      default:
        return tr($r('app.string.a11y_status_inactive'))
    }
  }
}

// 小标签：通过/失败/在线/离线 这类短状态词。
@Component
export struct Chip {
  @Prop label: ResourceStr = ''
  @Prop tone: Tone = Tone.Neutral

  build() {
    Text(this.label)
      .fontSize(Type.micro)
      .lineHeight(Type.microLine)
      .fontColor(toneColor(this.tone))
      .padding({ left: Space.sm, right: Space.sm, top: Space.xs, bottom: Space.xs })
      .backgroundColor(Palette.chip)
      .borderRadius(Radius.sm)
  }
}

// 一行"标签 + 值"。可复制、可点进下一页，两种意图互斥。
@Component
export struct KeyValueRow {
  @Prop label: ResourceStr = ''
  @Prop value: ResourceStr = ''
  @Prop valueTone: Tone = Tone.Neutral
  @Prop copyable: boolean = false
  @Prop arrow: boolean = false
  onCopy: () => void = () => {
  }
  onTap: () => void = () => {
  }

  build() {
    Row() {
      Text(this.label)
        .fontSize(Type.body)
        .fontColor(Palette.textSecondary)
        .layoutWeight(1)
      Text(this.value)
        .fontSize(Type.body)
        .fontColor(this.value === '' ? Palette.textQuaternary : toneColor(this.valueTone))
        .textAlign(TextAlign.End)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '58%' })
      if (this.copyable) {
        SymbolGlyph(Icon.copy)
          .fontSize(Size.iconInline)
          .fontColor([Palette.iconTertiary])
          .margin({ left: Space.sm })
      }
      if (this.arrow) {
        SymbolGlyph(Icon.chevron)
          .fontSize(Size.iconInline)
          .fontColor([Palette.iconTertiary])
          .margin({ left: Space.xs })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: Size.touchTarget })
    .padding({ top: Space.sm, bottom: Space.sm })
    .alignItems(VerticalAlign.Center)
    .accessibilityText(`${this.label} ${this.value}`)
    .onClick(() => {
      if (this.copyable) {
        this.onCopy()
        return
      }
      if (this.arrow) {
        this.onTap()
      }
    })
  }
}

// 主按钮：整行宽的胶囊。四种语义变体，颜色全部来自 token。
@Component
export struct ActionButton {
  @Prop label: ResourceStr = ''
  @Prop variant: ButtonVariant = ButtonVariant.Primary
  @Prop loading: boolean = false
  @Prop disabled: boolean = false
  // 图标随父组件状态更新。
  @Prop symbol: Resource | null = null
  @State pressed: boolean = false
  @StorageProp('arkmeshReduceMotion') reduceMotion: boolean = false
  action: () => void = () => {
  }

  private bg(): ResourceColor {
    // 禁用态使用无底主色文字以保持对比度。
    if (this.disabled) {
      return Color.Transparent
    }
    switch (this.variant) {
      case ButtonVariant.Neutral:
        return Palette.field
      case ButtonVariant.Danger:
        return Palette.danger
      default:
        return Palette.accent
    }
  }

  private fg(): ResourceColor {
    if (this.disabled) {
      return Palette.textPrimary
    }
    switch (this.variant) {
      case ButtonVariant.Neutral:
        return Palette.textPrimary
      default:
        return Palette.onAccent
    }
  }

  build() {
    Button() {
      Row({ space: Space.sm }) {
        if (this.loading) {
          LoadingProgress()
            .width(Size.iconAction)
            .height(Size.iconAction)
            .color(this.fg())
        } else if (this.symbol !== null) {
          SymbolGlyph(this.symbol)
            .fontSize(Size.iconAction)
            .fontColor([this.fg()])
        }
        Text(this.label)
          .fontSize(Type.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.fg())
      }
      .justifyContent(FlexAlign.Center)
    }
    .type(ButtonType.Capsule)
    .width('100%')
    .height(Size.buttonHeight)
    .backgroundColor(this.bg())
    .enabled(!this.disabled && !this.loading)
    .scale({ x: this.pressed && !this.reduceMotion ? 0.98 : 1, y: this.pressed && !this.reduceMotion ? 0.98 : 1 })
    .animation({ duration: this.reduceMotion ? 0 : 120, curve: Curve.EaseOut })
    .accessibilityText(textOf(this.getUIContext().getHostContext(), this.label))
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false
      }
    })
    .onClick(() => this.action())
  }
}

// 行内动作：图标 + 文字，没有按钮底色。用在卡片标题栏这种次要操作上。
@Component
export struct InlineAction {
  @Prop label: ResourceStr = ''
  @Prop disabled: boolean = false
  @Prop busy: boolean = false
  symbol: Resource = Icon.chevron
  action: () => void = () => {
  }

  build() {
    Row({ space: Space.xs }) {
      if (this.busy) {
        LoadingProgress()
          .width(Size.iconAction)
          .height(Size.iconAction)
          .color(Palette.accentIcon)
      } else {
        SymbolGlyph(this.symbol)
          .fontSize(Size.iconAction)
          .fontColor([this.disabled ? Palette.iconSecondary : Palette.accentIcon])
      }
      Text(this.label)
        .fontSize(Type.caption)
        .fontColor(this.disabled ? Palette.textSecondary : Palette.accentText)
    }
    .constraintSize({ minHeight: Space.hero })
    .padding({ left: Space.sm, right: Space.sm })
    .enabled(!this.disabled)
    .accessibilityText(textOf(this.getUIContext().getHostContext(), this.label))
    .onClick(() => this.action())
  }
}

// 表单字段；密码明文显示 5 秒后自动遮蔽。
@Component
export struct FormField {
  @Prop label: ResourceStr = ''
  @Prop placeholder: ResourceStr = ''
  @Prop hint: ResourceStr = ''
  @Prop error: ResourceStr = ''
  @Prop password: boolean = false
  @Link value: string
  @State reveal: boolean = false
  private revealTimerId: number = -1

  aboutToDisappear() {
    this.stopRevealTimer()
  }

  private stopRevealTimer(): void {
    if (this.revealTimerId !== -1) {
      clearTimeout(this.revealTimerId)
      this.revealTimerId = -1
    }
  }

  private toggleReveal(): void {
    this.stopRevealTimer()
    if (this.reveal) {
      this.reveal = false
      return
    }
    this.reveal = true
    this.revealTimerId = setTimeout(() => {
      this.revealTimerId = -1
      this.reveal = false
    }, REVEAL_HOLD_MS)
  }

  build() {
    Column({ space: Space.xs }) {
      Text(this.label)
        .fontSize(Type.caption)
        .fontColor(Palette.textSecondary)
      Stack({ alignContent: Alignment.End }) {
        TextInput({ placeholder: this.placeholder, text: this.value })
          .width('100%')
          .height(Size.controlHeight)
          .fontSize(Type.body)
          .fontColor(Palette.textPrimary)
          .placeholderColor(Palette.textQuaternary)
          .backgroundColor(Palette.field)
          .borderRadius(Radius.sm)
          .padding({ left: Space.lg, right: this.password ? Size.fieldIconInset : Space.lg })
          .type(this.password && !this.reveal ? InputType.Password : InputType.Normal)
          .showPasswordIcon(false)
          .border({ width: 1, color: this.error !== '' ? Palette.danger : Color.Transparent })
          .accessibilityText(textOf(this.getUIContext().getHostContext(), this.label))
          .onChange((v: string) => {
            this.value = v
          })
        if (this.password) {
          SymbolGlyph(this.reveal ? Icon.eye : Icon.eyeSlash)
            .fontSize(Size.iconAction)
            .fontColor([Palette.iconSecondary])
            .margin({ right: Space.md })
            .accessibilityText(tr(this.reveal ? $r('app.string.a11y_hide_password') : $r('app.string.a11y_show_password')))
            .onClick(() => this.toggleReveal())
        }
      }
      .width('100%')
      if (this.error !== '') {
        Row({ space: Space.xs }) {
          SymbolGlyph(Icon.warn)
            .fontSize(Size.iconInline)
            .fontColor([Palette.danger])
          Text(this.error)
            .fontSize(Type.micro)
            .fontColor(Palette.danger)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      } else if (this.hint !== '') {
        Text(this.hint)
          .fontSize(Type.micro)
          .fontColor(Palette.textQuaternary)
          .lineHeight(Type.microLine)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

// 空状态组件。
@Component
export struct EmptyState {
  @Prop title: ResourceStr = ''
  @Prop desc: ResourceStr = ''
  symbol: Resource = Icon.statusInfo

  build() {
    Column({ space: Space.sm }) {
      SymbolGlyph(this.symbol)
        .fontSize(Size.iconHero)
        .fontColor([Palette.iconTertiary])
      Text(this.title)
        .fontSize(Type.body)
        .fontColor(Palette.textSecondary)
      if (this.desc !== '') {
        Text(this.desc)
          .fontSize(Type.caption)
          .fontColor(Palette.textQuaternary)
          .textAlign(TextAlign.Center)
          .lineHeight(Type.captionLine)
      }
    }
    .width('100%')
    .padding({ top: Space.xxl, bottom: Space.xxl })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }
}

// 诊断结果的一行：状态图标 + 项目名 + 细节。
@Component
struct DiagRow {
  @Prop name: string = ''
  @Prop detail: string = ''
  @Prop status: DiagStatus = DiagStatus.Info

  private tone(): Tone {
    switch (this.status) {
      case DiagStatus.Pass:
        return Tone.Ok
      case DiagStatus.Fail:
        return Tone.Danger
      case DiagStatus.Warn:
        return Tone.Warn
      default:
        return Tone.Neutral
    }
  }

  private glyph(): Resource {
    switch (this.status) {
      case DiagStatus.Pass:
        return Icon.pass
      case DiagStatus.Fail:
        return Icon.fail
      case DiagStatus.Warn:
        return Icon.warn
      default:
        return Icon.statusInfo
    }
  }

  build() {
    Row({ space: Space.sm }) {
      SymbolGlyph(this.glyph())
        .fontSize(Size.iconAction)
        .fontColor([toneIcon(this.tone())])
        .margin({ top: Space.xxs })
      Column({ space: Space.xxs }) {
        Text(this.name)
          .fontSize(Type.caption)
          .fontColor(Palette.textPrimary)
          .width('100%')
        if (this.detail !== '') {
          Text(this.detail)
            .fontSize(Type.micro)
            .fontColor(Palette.textTertiary)
            .lineHeight(Type.microLine)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .accessibilityText(`${this.name} ${this.detail}`)
  }
}

// 诊断结果分组；通过项默认折叠。
@Component
export struct DiagSection {
  @Prop title: ResourceStr = ''
  @Prop raw: string = ''
  @Prop note: string = ''
  @State showPass: boolean = false

  private items(): DiagItem[] {
    return sortDiag(parseDiag(this.raw))
  }

  private passItems(): DiagItem[] {
    return this.items().filter((i: DiagItem): boolean => i.status === DiagStatus.Pass)
  }

  private issueItems(): DiagItem[] {
    return this.items().filter((i: DiagItem): boolean => i.status !== DiagStatus.Pass)
  }

  private failCount(): number {
    return countStatus(this.items(), DiagStatus.Fail) + countStatus(this.items(), DiagStatus.Warn)
  }

  build() {
    Column({ space: Space.sm }) {
      Row({ space: Space.sm }) {
        Text(this.title)
          .fontSize(Type.caption)
          .fontWeight(FontWeight.Medium)
          .fontColor(Palette.textPrimary)
          .layoutWeight(1)
        if (this.failCount() > 0) {
          Chip({ label: $r('app.string.diag_issue_count', this.failCount()), tone: Tone.Danger })
        } else {
          Chip({ label: $r('app.string.diag_pass_count', this.passItems().length), tone: Tone.Ok })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.note !== '') {
        Text(this.note)
          .fontSize(Type.micro)
          .fontColor(Palette.textQuaternary)
          .lineHeight(Type.microLine)
          .width('100%')
      }

      ForEach(this.issueItems(), (it: DiagItem) => {
        DiagRow({ name: it.name, detail: it.detail, status: it.status })
      }, (it: DiagItem) => `${it.name}:${it.status}:${it.detail}`)

      if (this.passItems().length > 0) {
        Row({ space: Space.xs }) {
          SymbolGlyph(Icon.pass)
            .fontSize(Size.iconInline)
            .fontColor([toneIcon(Tone.Ok)])
          Text(this.showPass ? $r('app.string.diag_hide_pass') : $r('app.string.diag_show_pass', this.passItems().length))
            .fontSize(Type.micro)
            .fontColor(Palette.accentText)
          SymbolGlyph(Icon.chevron)
            .fontSize(Size.iconInline)
            .fontColor([Palette.iconTertiary])
            .rotate({ angle: this.showPass ? 90 : 0 })
            .animation({ duration: 200, curve: Curve.EaseOut })
        }
        .constraintSize({ minHeight: Size.touchTarget })
        .alignItems(VerticalAlign.Center)
        .accessibilityText(tr(this.showPass ? $r('app.string.diag_hide_pass') : $r('app.string.diag_show_pass', this.passItems().length)))
        .onClick(() => {
          this.showPass = !this.showPass
        })
      }

      if (this.showPass) {
        ForEach(this.passItems(), (it: DiagItem) => {
          DiagRow({ name: it.name, detail: it.detail, status: it.status })
        }, (it: DiagItem) => `${it.name}:${it.status}:${it.detail}`)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

// 判断是否存在可展示的诊断结果。
export function hasDiag(raw: string): boolean {
  return raw.trim() !== ''
}
