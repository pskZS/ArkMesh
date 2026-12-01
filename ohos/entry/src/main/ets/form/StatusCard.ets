import { formImmersiveMaterial } from './FormMaterial'

let statusCardStorage = new LocalStorage()

@Entry(statusCardStorage)
@Component
struct StatusCard {
  @LocalStorageProp('status') status: string = 'disconnected'
  @LocalStorageProp('meshIP') meshIP: string = ''
  @LocalStorageProp('exitNode') exitNode: string = ''
  @LocalStorageProp('downloadSpeed') downloadSpeed: string = '0 B/s'
  @LocalStorageProp('uploadSpeed') uploadSpeed: string = '0 B/s'
  @LocalStorageProp('sessionTraffic') sessionTraffic: string = '0 B'
  private material: SystemUiMaterial | undefined = formImmersiveMaterial()

  private statusText(): Resource {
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

  @Builder
  cardContent() {
    Column({ space: 6 }) {
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Image($r('app.media.startIcon'))
            .width(20)
            .height(20)
            .borderRadius(6)
          Text('ArkMesh')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FF17233D')
            .maxLines(1)
        }
        .justifyContent(FlexAlign.Center)
        Text(this.statusText())
          .fontSize(10)
          .fontColor(this.statusColor())
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text($r('app.string.card_download'))
            .fontSize(10)
            .fontColor('#FF687386')
            .textAlign(TextAlign.Center)
          Text(this.downloadSpeed)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FF17233D')
            .width('100%')
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        Column({ space: 2 }) {
          Text($r('app.string.card_upload'))
            .fontSize(10)
            .fontColor('#FF687386')
            .textAlign(TextAlign.Center)
          Text(this.uploadSpeed)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FF17233D')
            .width('100%')
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding(6)
      .backgroundColor('#FFF2F5FA')
      .borderRadius(12)

      Text($r('app.string.card_session', this.sessionTraffic))
        .fontSize(11)
        .fontColor('#FF17233D')
        .width('100%')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.exitNode === '' ? $r('app.string.card_exit_off') : this.exitNode)
        .fontSize(11)
        .fontColor('#FF687386')
        .width('100%')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.meshIP === '' ? $r('app.string.card_not_connected') : this.meshIP)
        .fontSize(10)
        .fontColor('#FF687386')
        .width('100%')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      postCardAction(this, { action: 'router', abilityName: 'EntryAbility' })
    })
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
