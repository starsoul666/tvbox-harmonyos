import { VodInfo } from '../../models/TvBoxModels';
import { localServerService } from '../../services/LocalServerService';
import { resolveImageDisplayUrl } from '../../utils/UrlUtil';

/**
 * 1:1 Android `item_user_hot_vod.xml` / `item_grid.xml` / `item_search.xml` poster card:
 * - Clean full-bleed portrait poster with subtle hairline border (no thick gray rim)
 * - Optional top-left translucent pill (source name on Search)
 * - Bottom-left dark note pill above full-width translucent dark title bar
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
  @Prop cardHeight: number = 0;
  @Prop aspectRatioValue: number = 0.72;
  @Prop topBadge: string = '';
  @Prop secondaryBadge: string = '';
  @Prop titleAlign: TextAlign = TextAlign.Center;
  @Prop deleteMode: boolean = false;
  @Prop accentColor: string = '#D81F26';
  onCardClick: () => void = () => {};
  onCardLongPress: () => void = () => {};

  private displayTopBadge(): string {
    return this.topBadge.trim();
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
      // Poster image or fallback film/vinyl icon
      if (this.displayPicUrl().length > 0) {
        Image(this.displayPicUrl())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .backgroundColor('#8024262A')
      } else {
        Column() {
          Image($r('app.media.icon_film'))
            .width(52)
            .height(52)
            .fillColor('#55000000')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#CC46484C')
      }

      // Top-left pills (explicitly passed, e.g. source name on Search)
      if (this.displayTopBadge().length > 0 || this.secondaryBadge.length > 0) {
        Row({ space: 4 }) {
          if (this.displayTopBadge().length > 0) {
            Text(this.displayTopBadge())
              .fontSize(11)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#B3000000')
              .borderRadius(4)
              .constraintSize({ maxWidth: '88%' })
          }
          if (this.secondaryBadge.length > 0) {
            Text(this.secondaryBadge)
              .fontSize(11)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#B3000000')
              .borderRadius(4)
          }
        }
        .position({ x: 4, y: 4 })
        .hitTestBehavior(HitTestMode.None)
      }

      // Bottom stack: Note pill + Title strip
      Column() {
        if (this.displayNote().length > 0) {
          Text(this.displayNote())
            .fontSize(11)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .margin({ left: 4, right: 4, bottom: 3 })
            .backgroundColor('#B3000000')
            .borderRadius(3)
            .constraintSize({ maxWidth: '92%' })
            .alignSelf(ItemAlign.Start)
        }
        Text(this.item.name)
          .width('100%')
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .textAlign(this.titleAlign)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 6, right: 6, top: 4, bottom: 5 })
          .backgroundColor('#B3000000')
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
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(this.cardWidth > 0 ? this.cardWidth : '100%')
    .height(this.cardHeight > 0 ? this.cardHeight : undefined)
    .aspectRatio(this.cardHeight > 0 ? undefined : this.aspectRatioValue)
    .borderRadius(6)
    .clip(true)
    .border({
      width: this.deleteMode ? 1.5 : 0.5,
      color: this.deleteMode ? this.accentColor : '#22FFFFFF'
    })
    .focusable(true)
    .onClick(() => this.onCardClick())
    .gesture(
      LongPressGesture()
        .onAction(() => this.onCardLongPress())
    )
  }
}
