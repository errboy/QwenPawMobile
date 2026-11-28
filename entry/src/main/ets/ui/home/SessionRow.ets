/**
 * Window rows for the home list.
 *
 * The foreground chat gets its own card because it is the one the phone is
 * actually sharing with the desktop; everything else is a compact row.
 *
 * Neither row owns a gesture beyond the tap: the long-press menu lives on the list
 * row wrapper in HomePage, where one builder serves the card, the live band, the
 * channel groups and the archived section alike.
 */
import { AppColor, AppLine, AppRadius, AppSize, AppSpace, AppType } from '../../theme/Theme';
import { ChatSpec } from '../../model/Dtos';
import { ChatStatus } from '../../core/Wire';
import { zoneStamp } from '../../core/Format';
import { Copy } from '../../l10n/Copy';

@Component
export struct ForegroundCard {
  @Prop chat: ChatSpec;
  onOpen: (chat: ChatSpec) => void = (): void => {};

  private running(): boolean {
    return this.chat.status === ChatStatus.RUNNING;
  }

  private openLabel(): string {
    const open = Copy.fill(Copy.a11y_open_main_session, this.chat.name);
    const pinned = this.chat.pinned
      ? Copy.fill2(Copy.a11y_selection, open, Copy.a11y_session_pinned) : open;
    return this.running()
      ? Copy.fill2(Copy.a11y_selection, pinned, Copy.a11y_session_running) : pinned;
  }

  build() {
    Column({ space: AppSpace.xxs }) {
      Row({ space: AppSpace.xs }) {
        Text(Copy.home_foreground_badge)
          .fontSize(AppType.caption)
          .fontColor(AppColor.on_action)
          .backgroundColor(AppColor.accent_action)
          .padding({ left: AppSpace.sm, right: AppSpace.sm, top: AppSpace.xxs, bottom: AppSpace.xxs })
          .borderRadius(AppRadius.control)
          .accessibilityLevel('no')
        if (this.chat.pinned) {
          Text(Copy.home_row_pinned)
            .fontSize(AppType.caption)
            .accessibilityLevel('no')
        }
        if (this.running()) {
          Text(Copy.home_row_running)
            .fontSize(AppType.caption)
            .fontColor(AppColor.success)
        }
        Blank()
        Text(Copy.home_resume)
          .fontSize(AppType.secondary)
          .fontColor(AppColor.accent_text)
          .accessibilityLevel('no')
      }
      .width('100%')

      Text(this.chat.name)
        .fontSize(AppType.subtitle)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppColor.text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(Copy.home_foreground_hint)
        .fontSize(AppType.caption)
        .fontColor(AppColor.text_tertiary)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(AppSpace.md)
    .backgroundColor(AppColor.surface)
    .borderRadius(AppRadius.card)
    .border({ width: AppLine.emphasis, color: AppColor.accent_action })
    .onClick(() => {
      this.onOpen(this.chat);
    })
    .accessibilityText(this.openLabel())
    .accessibilityDescription(Copy.a11y_session_menu_hint)
  }
}

@Component
export struct SessionRow {
  @Prop chat: ChatSpec;
  onOpen: (chat: ChatSpec) => void = (): void => {};

  private running(): boolean {
    return this.chat.status === ChatStatus.RUNNING;
  }

  private stamp(): string {
    return zoneStamp(this.chat.updated_at);
  }

  private openLabel(): string {
    const template = this.chat.archived ? Copy.a11y_open_archived_session : Copy.a11y_open_session;
    const open = Copy.fill(template, this.chat.name);
    const pinned = this.chat.pinned
      ? Copy.fill2(Copy.a11y_selection, open, Copy.a11y_session_pinned) : open;
    return this.running()
      ? Copy.fill2(Copy.a11y_selection, pinned, Copy.a11y_session_running) : pinned;
  }

  build() {
    Column({ space: AppSpace.xxs }) {
      Row({ space: AppSpace.xs }) {
        // Both marks go ahead of the name, so the row's right end stays free for
        // the stamp: a tail pushed past the window edge is the failure this page has
        // already been measured for twice.
        if (this.chat.pinned) {
          Text(Copy.home_row_pinned)
            .fontSize(AppType.caption)
            .accessibilityLevel('no')
        }
        if (this.running()) {
          // A plain filled box, not Circle().fill(): that overload landed after
          // this project's compatible SDK version.
          Row()
            .width(AppSize.status_dot)
            .height(AppSize.status_dot)
            .backgroundColor(AppColor.success)
            .borderRadius(AppRadius.pill)
            .accessibilityLevel('no')
        }
        Text(this.chat.name)
          .fontSize(AppType.body)
          .fontColor(AppColor.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.running()) {
          Text(Copy.home_row_running)
            .fontSize(AppType.caption)
            .fontColor(AppColor.success)
        }
        // The window list sorts by this same value, so the row that reads newest
        // is the newest. Names repeat — the desktop calls a fresh window '新会话'
        // and every one of them keeps that name until it is renamed on the PC.
        if (this.stamp().length > 0) {
          Text(this.stamp())
            .fontSize(AppType.caption)
            .fontColor(AppColor.text_tertiary)
        }
      }
      .width('100%')

      Text(this.chat.channel)
        .fontSize(AppType.caption)
        .fontColor(AppColor.text_tertiary)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(AppSpace.sm)
    .backgroundColor(AppColor.surface)
    .borderRadius(AppRadius.card)
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .onClick(() => {
      this.onOpen(this.chat);
    })
    .accessibilityText(this.openLabel())
    .accessibilityDescription(Copy.a11y_session_menu_hint)
  }
}
