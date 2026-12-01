import { HomeView } from '../view/HomeView'
import { NodesView } from '../view/NodesView'
import { SettingsView } from '../view/SettingsView'
import { Palette, Type, Space, Size, Icon } from '../common/Theme'
import { textOf } from '../common/Locale'
import { immersiveTabMaterial, supportsImmersiveMaterial } from '../common/Material'
import { deviceInfo } from '@kit.BasicServicesKit'
import { clearHomeReturn, consumeProgrammaticTab } from '../common/UiBus'

@Entry
@Component
struct Index {
  @State activeTab: number = 0
  // 设置二级页打开时禁用主页 Tab 手势。
  @StorageProp('arkmeshSubPageOpen') subPageOpen: boolean = false
  @StorageProp('arkmeshReduceMotion') reduceMotion: boolean = false
  @State materialSupported: boolean = false
  @StorageProp('arkmeshHomeTab') @Watch('goHome') homeTabToken: number = 0

  private goHome(): void {
    if (this.homeTabToken > 0) {
      this.activeTab = 0
    }
  }

  private changeTab(index: number): void {
    if (!consumeProgrammaticTab()) {
      clearHomeReturn()
    }
    this.activeTab = index
  }

  aboutToAppear(): void {
    this.materialSupported = supportsImmersiveMaterial()
  }

  private symbolOf(index: number): Resource {
    if (index === 1) {
      return Icon.tabNodes
    }
    if (index === 2) {
      return Icon.tabSettings
    }
    return Icon.tabHome
  }

  private labelOf(index: number): ResourceStr {
    if (index === 1) {
      return $r('app.string.tab_nodes')
    }
    if (index === 2) {
      return $r('app.string.tab_settings')
    }
    return $r('app.string.tab_overview')
  }

  @Builder
  tabBar(index: number) {
    Column({ space: Space.xxs }) {
      SymbolGlyph(this.symbolOf(index))
        .fontSize(Size.iconTab)
        .fontColor([this.activeTab === index ? Palette.accentIcon : Palette.iconTertiary])
      Text(this.labelOf(index))
        .fontSize(Type.micro)
        .fontColor(this.activeTab === index ? Palette.accentText : Palette.textTertiary)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .accessibilityText(textOf(this.getUIContext().getHostContext(), this.labelOf(index)))
  }

  @Builder
  tabPages() {
    TabContent() {
      HomeView({ activeTab: $activeTab })
    }
    .tabBar(this.tabBar(0))

    TabContent() {
      NodesView({ tabVisible: this.activeTab === 1 })
    }
    .tabBar(this.tabBar(1))

    TabContent() {
      SettingsView({ tabVisible: this.activeTab === 2 })
    }
    .tabBar(this.tabBar(2))
  }

  @Builder
  standardTabs() {
    Tabs({ barPosition: BarPosition.End, index: this.activeTab }) {
      this.tabPages()
    }
    .scrollable(!this.subPageOpen)
    .edgeEffect(EdgeEffect.Spring)
    .animationDuration(this.reduceMotion ? 0 : 200)
    .barBackgroundColor(Palette.card)
    .divider({ strokeWidth: 0.5, color: Palette.divider })
    .backgroundColor(Palette.page)
    .onChange((index: number) => {
      this.changeTab(index)
    })
  }

  build() {
    if (deviceInfo.sdkApiVersion >= 26 && this.materialSupported) {
      if (deviceInfo.apiAvailable('26.0.0')) {
        Tabs({ barPosition: BarPosition.End, index: this.activeTab }) {
          this.tabPages()
        }
        .scrollable(!this.subPageOpen)
        .edgeEffect(EdgeEffect.Spring)
        .animationDuration(this.reduceMotion ? 0 : 200)
        .barBackgroundColor(Color.Transparent)
        .barFloatingStyle({ systemMaterial: immersiveTabMaterial() })
        .divider({ strokeWidth: 0.5, color: Palette.divider })
        .backgroundColor(Palette.page)
        .onChange((index: number) => {
          this.changeTab(index)
        })
      } else {
        this.standardTabs()
      }
    } else {
      this.standardTabs()
    }
  }
}
