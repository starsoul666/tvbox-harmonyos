import { VodInfo } from '../../models/TvBoxModels';
import { localServerService } from '../../services/LocalServerService';
import { resolveImageDisplayUrl } from '../../utils/UrlUtil';

/**
 * 1:1 Android `item_user_hot_vod.xml` / `item_grid.xml` poster card:
 * - Outer translucent glass rim (`#36FFFFFF`, radius 10)
 * - Full-bleed 214:280 poster
 * - Top-left translucent pills (site/year/area/lang)
 * - Bottom-left note badge above full-width translucent dark title bar
 * - Delete-mode translucent mask with centered `icon_delete`
 */
@Component
export struct VodPosterCard {
  @Prop item: VodInfo = {
    id: '',
    tid: 0,
    name: '',
    seriesFlags: [],
    seriesMap: {},
    playIndex: 0,
    playGroup: 0,
    playGroupCount: 0
  };
  @Prop cardWidth: number = 0;
  @Prop cardHeight: number = 176;
  @Prop topBadge: string = '';
  @Prop secondaryBadge: string = '';
  @Prop deleteMode: boolean = false;
  @Prop accentColor: string = '#D81F26';
  onCardClick: () => void = () => {};
  onCardLongPress: () => void = () => {};

  private displayTopBadge(): string {
    if (this.topBadge.length > 0) {
      return this.topBadge;
    }
    if (this.item.year !== undefined && this.item.year > 0) {
      return `${this.item.year}`;
    }
    return '';
  }

  private displayNote(): string {
    if (this.item.note !== undefined && this.item.note.trim().length > 0) {
      return this.item.note.trim();
    }
    if (this.item.playNote !== undefined && this.item.playNote.trim().length > 0) {
      return this.item.playNote.trim();
    }
    return '';
  }

  private displayPicUrl(): string {
    const proxyBase = localServerService.isRunning() ? localServerService.getLocalBaseUrl() : '';
    return resolveImageDisplayUrl(this.item.pic, proxyBase);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Poster image or fallback film icon
      if (this.displayPicUrl().length > 0) {
        Image(this.displayPicUrl())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .borderRadius(8)
          .backgroundColor('#66111318')
      } else {
        Column() {
          Image($r('app.media.icon_film'))
            .width(36)
            .height(36)
            .fillColor('#80FFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(8)
        .backgroundColor('#80181A20')
      }

      // Top-left pills (year / source / area)
      Row({ space: 4 }) {
        if (this.displayTopBadge().length > 0) {
          Text(this.displayTopBadge())
            .fontSize(10)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .backgroundColor('#99000000')
            .borderRadius(4)
        }
        if (this.secondaryBadge.length > 0) {
          Text(this.secondaryBadge)
            .fontSize(10)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .backgroundColor('#99000000')
            .borderRadius(4)
        }
      }
      .position({ x: 5, y: 5 })
      .hitTestBehavior(HitTestMode.None)

      // Bottom stack: Note pill + Title strip
      Column() {
        if (this.displayNote().length > 0) {
          Text(this.displayNote())
            .fontSize(10)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .margin({ left: 4, right: 4, bottom: 3 })
            .backgroundColor('#99000000')
            .borderRadius(4)
            .alignSelf(ItemAlign.Start)
        }
        Text(this.item.name)
          .width('100%')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 6, right: 6, top: 5, bottom: 5 })
          .backgroundColor('#99000000')
          .borderRadius({ bottomLeft: 8, bottomRight: 8 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .hitTestBehavior(HitTestMode.None)

      // Delete mode overlay (`delFrameLayout` in Android)
      if (this.deleteMode) {
        Column() {
          Image($r('app.media.icon_delete'))
            .width(38)
            .height(38)
            .fillColor('#FFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#99601216')
        .borderRadius(8)
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(this.cardWidth > 0 ? this.cardWidth : '100%')
    .height(this.cardHeight)
    .padding(1.5)
    .backgroundColor(this.deleteMode ? this.accentColor : '#36FFFFFF')
    .borderRadius(9.5)
    .focusable(true)
    .onClick(() => this.onCardClick())
    .gesture(
      LongPressGesture()
        .onAction(() => this.onCardLongPress())
    )
  }
}
