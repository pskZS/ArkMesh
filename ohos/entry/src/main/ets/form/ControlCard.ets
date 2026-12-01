import { formImmersiveMaterial } from './FormMaterial'

let controlCardStorage = new LocalStorage()

@Entry(controlCardStorage)
@Component
struct ControlCard {
  @LocalStorageProp('status') @Watch('onCardUpdate') status: string = 'disconnected'
  @LocalStorageProp('meshIP') meshIP: string = ''
  @LocalStorageProp('exitNode') @Watch('onCardUpdate') exitNode: string = ''
  @LocalStorageProp('downloadSpeed') downloadSpeed: string = '0 B/s'
  @LocalStorageProp('uploadSpeed') uploadSpeed: string = '0 B/s'
  @LocalStorageProp('sessionTraffic') sessionTraffic: string = '0 B'
  @LocalStorageProp('revision') @Watch('onCardUpdate') revision: number = 0
  @LocalStorageProp('hasExitOptions') hasExitOptions: boolean = false
  @LocalStorageProp('exitNames') exitNames: string[] = []
  @LocalStorageProp('exitIPs') exitIPs: string[] = []
  @State showExitPanel: boolean = false
  @State actionPending: boolean = false
  private material: SystemUiMaterial | undefined = formImmersiveMaterial()

  private onCardUpdate(): void {
    this.actionPending = false
  }

  private beginPending(): void {
    this.actionPending = true
  }

  private statusText(): Resource {
    if (this.actionPending) {
      return $r('app.string.card_working')
    }
    switch (this.status) {
      case 'connecting':
        return $r('app.string.card_connecting')
      case 'connected':
        return $r('app.string.card_connected')
      case 'error':
        return $r('app.string.card_error')
      default:
        return $r('app.string.card_disconnected')
    }
  }

  private statusColor(): string {
    switch (this.status) {
      case 'connecting':
        return '#FFD08A24'
      case 'connected':
        return '#FF188A55'
      case 'error':
        return '#FFC43D4B'
      default:
        return '#FF687386'
    }
  }

  private command(name: string, ip: string = '', nodeName: string = ''): void {
    this.beginPending()
    postCardAction(this, {
      action: 'call',
      abilityName: 'EntryAbility',
      params: { method: 'tunnel', command: name, ip: ip, name: nodeName }
    })
  }

  @Builder
  cardContent() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Image($r('app.media.startIcon'))
          .width(20)
          .height(20)
          .borderRadius(6)
        Text('ArkMesh')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FF17233D')
          .maxLines(1)
        Text(this.statusText())
          .fontSize(10)
          .fontColor(this.statusColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.status === 'connected' || this.status === 'connecting' })
          .enabled(!this.actionPending)
          .onClick(() => {
            this.command('toggle')
          })
      }
      .width('100%')
      .height(28)

      if (!this.showExitPanel) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text($r('app.string.card_download_speed', this.downloadSpeed))
              .fontSize(11)
              .lineHeight(16)
              .fontColor('#FF17233D')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text($r('app.string.card_upload_speed', this.uploadSpeed))
              .fontSize(11)
              .lineHeight(16)
              .fontColor('#FF17233D')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Column({ space: 8 }) {
            Text(this.meshIP === '' ? $r('app.string.card_not_connected') : this.meshIP)
              .fontSize(12)
              .fontColor('#FF17233D')
              .textAlign(TextAlign.End)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.exitNode === '' ? $r('app.string.card_exit_off') : this.exitNode)
              .fontSize(11)
              .fontColor('#FF687386')
              .textAlign(TextAlign.End)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text($r('app.string.card_session', this.sessionTraffic))
              .fontSize(11)
              .lineHeight(16)
              .fontColor('#FF687386')
              .textAlign(TextAlign.End)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        .padding(8)
        .backgroundColor('#FFF7F9FC')
        .border({ width: 1, color: '#FFE1E6EF' })
        .borderRadius(12)
      } else {
        List({ space: 6 }) {
          ListItem() {
            Button($r('app.string.card_direct'))
              .width('100%')
              .height(32)
              .fontSize(12)
              .fontColor('#FF315ECE')
              .backgroundColor('#FFF2F5FA')
              .borderRadius(10)
              .onClick(() => {
                this.showExitPanel = false
                this.command('clear_exit')
              })
          }
          ForEach(this.exitNames, (name: string, index: number) => {
            ListItem() {
              Button(name)
                .width('100%')
                .height(32)
                .fontSize(12)
                .fontColor('#FF17233D')
                .backgroundColor('#FFF2F5FA')
                .borderRadius(10)
                .onClick(() => {
                  this.showExitPanel = false
                  this.command('set_exit', this.exitIPs[index], name)
                })
            }
          }, (name: string, index: number) => this.exitIPs[index])
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }

      Button(this.showExitPanel ? $r('app.string.card_exit_list_hide')
        : (this.exitNode === '' ? $r('app.string.card_choose_exit') : this.exitNode))
        .width('100%')
        .height(28)
        .fontSize(11)
        .fontColor('#FF315ECE')
        .backgroundColor('#FFE8EEFD')
        .borderRadius(10)
        .enabled(!this.actionPending && (this.hasExitOptions || this.exitNode !== ''))
        .onClick(() => {
          this.showExitPanel = !this.showExitPanel
        })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Start)
  }

  build() {
    if (this.material !== undefined) {
      Column() {
        this.cardContent()
      }
      .width('100%')
      .height('100%')
      .padding(10)
      .backgroundColor(Color.Transparent)
      .borderRadius(16)
      .clip(true)
      .systemMaterial(this.material)
    } else {
      Column() {
        this.cardContent()
      }
      .width('100%')
      .height('100%')
      .padding(10)
      .backgroundColor('#FFF7F9FC')
      .borderRadius(16)
    }
  }
}
