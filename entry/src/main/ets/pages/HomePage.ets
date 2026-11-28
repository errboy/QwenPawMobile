/**
 * Window list.
 *
 * The page holds no domain logic: AppStore owns the session, the agent picker and
 * the window list, GlobalPoller owns freshness, and this file only mirrors the
 * store's fields into @State so ArkUI re-renders.
 */
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { AppButton } from '../ui/common/AppButton';
import { ForegroundCard, SessionRow } from '../ui/home/SessionRow';
import { ChannelGroup, ChannelGroups, WindowSections } from '../ui/home/ChannelGroups';
import { AppColor, AppLine, AppMeasure, AppRadius, AppSize, AppSpace, AppType } from '../theme/Theme';
import { ThemeManager, ThemeMode } from '../theme/ThemeManager';
import { Copy } from '../l10n/Copy';
import { Bp } from '../core/Breakpoint';
import { humanBytes, zoneStamp } from '../core/Format';
import { AgentSummary, ChatRef, ChatSpec } from '../model/Dtos';
import { ChatStatus } from '../core/Wire';
import { Failure } from '../core/Failure';
import { ChatPreferences, Settings } from '../core/Prefs';
import { StoreHub } from '../state/StoreHub';

/** The collapsed section's key in the same `expanded` list the channel groups use. */
const ARCHIVED_KEY: string = 'archived';

@Entry
@Component
struct HomePage {
  /** The window's width bucket, published by Breakpoint; 'sm' means a phone. */
  @StorageProp(Bp.KEY) wBp: string = Bp.sm;
  @State server: string = '';
  @State user: string = '';
  @State chats: ChatSpec[] = [];
  @State agents: AgentSummary[] = [];
  @State agentText: string = '';
  @State offline: boolean = false;
  @State sessionExpired: boolean = false;
  @State pendingCount: number = 0;
  @State bgCount: number = 0;
  @State foregroundId: string = '';
  @State foreground: ChatSpec = new ChatSpec();
  /** Kept in state so the picker's tick follows a pick on the same visit. */
  @State themeMode: string = ThemeMode.SYSTEM;
  /** Told to true by the theme button; the menu writes it back when it closes. */
  @State themeOpen: boolean = false;
  @State expanded: string[] = [];
  /** Hide every window but the main one. Nothing here stops the poller. */
  @State compact: boolean = false;
  /** A create is in flight; the button must not start a second window. */
  @State creating: boolean = false;
  @State notice: string = '';
  /** Bytes this phone cached for video and voice playback. */
  @State mediaBytes: number = 0;
  /** Chats on this server whose composer still holds unsent text. */
  @State draftCount: number = 0;
  /** The snapshot split into the three sections the list renders. */
  @State sections: WindowSections = new WindowSections();
  /** Ids, not objects: a poll replaces the row it holds, and a sheet that kept the
   *  old object would then confirm against a name the user already changed. */
  @State renaming: string = '';
  @State renameText: string = '';
  @State deleting: string = '';
  /** Created once so detach can identify the same closure. */
  private pull: () => void = (): void => {};

  private hub(): StoreHub {
    return StoreHub.shared();
  }

  private ctx(): common.Context | undefined {
    return this.getUIContext().getHostContext() as common.Context | undefined;
  }

  aboutToAppear(): void {
    this.pull = (): void => {
      this.sync();
    };
    const ctx = this.ctx();
    if (ctx !== undefined) {
      Settings.homeCompact(ctx).then((compact: boolean): void => {
        this.compact = compact;
      });
    }
    this.hub().app.attachView(this.pull);
    this.sync();
    this.refreshStorage();
    this.hub().poller.poke();
  }

  aboutToDisappear(): void {
    this.hub().app.detachView(this.pull);
  }

  /** A covered page keeps its state but does not receive every poll snapshot. */
  onPageHide(): void {
    this.hub().app.detachView(this.pull);
  }

  /** Coming back from a chat: the foreground pointer and statuses may have moved. */
  onPageShow(): void {
    this.hub().app.attachView(this.pull);
    this.sync();
    this.refreshStorage();
    this.hub().poller.poke();
  }

  /**
   * A clip played a moment ago, a draft typed a moment ago: both are read from the
   * device, so the numbers beside the cleanup button are current whenever the page
   * is on screen.
   */
  private refreshStorage(): void {
    const ctx = this.ctx();
    if (ctx === undefined) {
      return;
    }
    this.mediaBytes = this.hub().media.cacheBytes();
    ChatPreferences.draftCount(ctx).then((count: number): void => {
      this.draftCount = count;
    });
  }

  /**
   * Cleanup is a page, not a tap. What the phone holds is split into categories
   * that cost very different amounts to undo — re-downloading a clip is free,
   * retyping a saved password is not — so the choice belongs on its own screen
   * with a confirmation behind it.
   */
  private openCleanup(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/CleanupPage' });
  }

  private sync(): void {
    const app = this.hub().app;
    this.server = app.server;
    this.user = app.username;
    this.chats = app.chats;
    this.agents = app.agents;
    this.agentText = app.currentAgentLabel();
    this.offline = app.offline;
    this.sessionExpired = app.sessionExpired;
    this.pendingCount = app.approvals.length;
    this.bgCount = app.backgroundRunning();
    this.foregroundId = app.foregroundId();
    this.sections = ChannelGroups.sections(app.chats, app.foregroundId());
    const fg = app.foregroundChat();
    if (fg !== undefined) {
      this.foreground = fg;
    }
    this.themeMode = ThemeManager.current();
  }

  private chatsOf(group: ChannelGroup): ChatSpec[] {
    return group.key === ARCHIVED_KEY ? this.sections.archived : this.sections.of(group);
  }

  private groupTitle(group: ChannelGroup): string {
    return Copy.fill2(Copy.home_group_title, group.icon, group.label);
  }

  private groupCount(group: ChannelGroup): string {
    return Copy.fillN(Copy.home_group_n, this.chatsOf(group).length);
  }

  private runningIn(group: ChannelGroup): number {
    return this.sections.runningIn(group);
  }

  /**
   * The archived section borrows the channel group's header shape — title, count,
   * running chip, toggle — but it is not a channel: its rows are whatever the PC
   * (or this phone) put away, whatever channel they came in on.
   */
  private archivedGroup(): ChannelGroup {
    return new ChannelGroup(ARCHIVED_KEY, Copy.home_archived_icon, Copy.home_group_archived);
  }

  private chatById(id: string): ChatSpec | undefined {
    for (const c of this.chats) {
      if (c.id === id) {
        return c;
      }
    }
    return undefined;
  }

  /**
   * The row's key has to carry everything the row draws. ForEach keeps an item
   * whose key is unchanged, so a key of just the id leaves a pinned, renamed or
   * re-stamped window showing the row it had when it first appeared — the menu
   * write succeeds, the server answers with the new spec, and the screen still
   * reads `09-30 12:00`.
   */
  private rowKey(chat: ChatSpec): string {
    return `${chat.id}_${chat.status}_${chat.pinned}_${chat.archived}_${chat.updated_at}`;
  }

  private isExpanded(key: string): boolean {
    return this.expanded.indexOf(key) >= 0;
  }

  private toggleGroup(key: string): void {
    this.expanded = this.isExpanded(key)
      ? this.expanded.filter((k: string): boolean => k !== key)
      : this.expanded.concat([key]);
  }

  /**
   * Compact mode hides every window but the main one. The poller keeps reading
   * every chat, so background runs and pending approvals stay visible in the
   * badge counts — collapsing is UI-only, never a subscription change.
   */
  private hidingGroups(): boolean {
    return this.compact && this.foregroundId.length > 0;
  }

  /** The rows collapsing hides: the groups and the archived section, not the band. */
  private hiddenCount(): number {
    return this.hidingGroups() ? this.sections.collapsed() : 0;
  }

  private agentOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const a of this.agents) {
      const option: SelectOption = { value: this.hub().app.agentLabel(a) };
      out.push(option);
    }
    return out;
  }

  private agentIndex(): number {
    const id = this.hub().app.agentId;
    for (let i = 0; i < this.agents.length; i++) {
      if (this.agents[i].id === id) {
        return i;
      }
    }
    return 0;
  }

  private pickAgent(index: number): void {
    const ctx = this.ctx();
    if (ctx === undefined || index >= this.agents.length) {
      return;
    }
    const app = this.hub().app;
    const picked = this.agents[index];
    if (picked.id === app.agentId) {
      return;
    }
    app.setAgent(picked.id);
    app.saveAgent(ctx);
    this.hub().poller.poke();
  }

  /** Jump to the window owning the oldest pending approval, when listed here. */
  private jumpToApproval(): void {
    const id = this.hub().app.approvalChatId();
    if (id.length === 0) {
      return;
    }
    for (const c of this.chats) {
      if (c.id === id) {
        this.openChat(c);
        return;
      }
    }
  }

  private openChat(chat: ChatSpec): void {
    const ref = new ChatRef();
    ref.chatId = chat.id;
    ref.sessionId = chat.session_id;
    ref.userId = chat.user_id;
    ref.title = chat.name;
    const ctx = this.ctx();
    if (ctx !== undefined) {
      this.hub().app.openChat(ctx, ref);
    }
    this.getUIContext().getRouter().pushUrl({ url: 'pages/ChatPage', params: ref });
  }

  /**
   * Start a window from the phone instead of the PC. The hub already made it the
   * foreground one, so the last thing the user touched is what opens next time.
   */
  private createChat(): void {
    const ctx = this.ctx();
    if (ctx === undefined || this.creating) {
      return;
    }
    this.creating = true;
    this.notice = '';
    this.hub().newChat(ctx, Copy.chat_new_title)
      .then((ref: ChatRef): void => {
        this.creating = false;
        this.getUIContext().getRouter().pushUrl({ url: 'pages/ChatPage', params: ref });
      })
      .catch((err: Object): void => {
        this.creating = false;
        this.notice = Copy.fill(Copy.notice_new_chat_failed, Failure.from(err).message);
      });
  }

  /**
   * Toggle the compact view. Nothing here stops the poller, so background runs
   * and pending approvals stay visible in the badge counts.
   */
  private toggleCompact(): void {
    const ctx = this.ctx();
    if (ctx === undefined) {
      return;
    }
    this.compact = !this.compact;
    Settings.saveHomeCompact(ctx, this.compact);
  }

  /**
   * Promote a chat to the main one without navigating to it. The foreground card
   * updates immediately because the store emits a view refresh.
   *
   * Named for what it does rather than for `pinned`, which is the server's own flag
   * and a different thing: pinning lifts a row inside its group, this picks which
   * window the phone treats as the one in hand.
   */
  private makeMain(chat: ChatSpec): void {
    const ctx = this.ctx();
    if (ctx === undefined) {
      return;
    }
    const ref = new ChatRef();
    ref.chatId = chat.id;
    ref.sessionId = chat.session_id;
    ref.userId = chat.user_id;
    ref.title = chat.name;
    this.hub().app.openChat(ctx, ref);
  }

  // ---------- the window menu ----------

  /**
   * One place where a refused window write turns into a line the user can read.
   * Success needs nothing: the store folds the server's answer into its list and
   * emits, so the row redraws on its own.
   */
  private rowWork(work: Promise<void>): void {
    work.catch((err: Object): void => {
      this.notice = Copy.fill(Copy.notice_chat_action_failed, Failure.from(err).message);
    });
  }

  private togglePinned(chat: ChatSpec): void {
    this.rowWork(this.hub().setPinned(chat.id, !chat.pinned));
  }

  private archive(chat: ChatSpec): void {
    this.rowWork(this.hub().archiveChat(chat.id));
  }

  private unarchive(chat: ChatSpec): void {
    this.rowWork(this.hub().unarchiveChat(chat.id));
  }

  /**
   * The id is what the desktop's logs and the server's files are named by, and a
   * phone cannot read it off anywhere else — the row shows the name the user gave
   * the window, not the UUID that addresses it.
   */
  private copyId(chat: ChatSpec): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, chat.id);
    pasteboard.getSystemPasteboard().setData(data)
      .then((): void => {
        this.getUIContext().getPromptAction().showToast({ message: Copy.home_id_copied });
      })
      .catch((): void => {
        this.getUIContext().getPromptAction().showToast({ message: Copy.home_id_copy_failed });
      });
  }

  private openRename(chat: ChatSpec): void {
    this.renaming = chat.id;
    this.renameText = chat.name;
  }

  private saveRename(): void {
    const id = this.renaming;
    const name = this.renameText.trim();
    this.renaming = '';
    if (id.length === 0 || name.length === 0) {
      return;
    }
    const chat = this.chatById(id);
    if (chat === undefined || name === chat.name) {
      return;
    }
    this.rowWork(this.hub().renameChat(id, name));
  }

  private confirmDelete(): void {
    const id = this.deleting;
    const ctx = this.ctx();
    this.deleting = '';
    if (id.length === 0 || ctx === undefined) {
      return;
    }
    this.rowWork(this.hub().dropChat(ctx, id));
  }

  /**
   * The long-press menu for one window, in the order the PC console offers its own
   * items. Two kinds of rule shape it:
   *
   * - a running window keeps only the harmless actions. The server refuses an
   *   archive with a 409 while a run is live, and a delete would drop the window a
   *   reply is still streaming into;
   * - an archived window keeps only what undoes the archive, besides reading its id
   *   and removing it. Renaming or pinning a window the user put away would be a
   *   label on a row that is meant to be out of the way.
   */
  @Builder
  rowMenu(chat: ChatSpec, isMain: boolean) {
    Menu() {
      if (!chat.archived) {
        if (!isMain) {
          MenuItem({ content: Copy.menu_set_main })
            .onClick((): void => {
              this.makeMain(chat);
            })
        }
        MenuItem({ content: Copy.menu_rename })
          .onClick((): void => {
            this.openRename(chat);
          })
        MenuItem({
          content: chat.pinned ? Copy.menu_unpin : Copy.menu_pin
        })
          .onClick((): void => {
            this.togglePinned(chat);
          })
        if (chat.status !== ChatStatus.RUNNING) {
          MenuItem({ content: Copy.menu_archive })
            .onClick((): void => {
              this.archive(chat);
            })
        }
      } else {
        MenuItem({ content: Copy.menu_unarchive })
          .onClick((): void => {
            this.unarchive(chat);
          })
      }
      MenuItem({ content: Copy.menu_copy_id })
        .onClick((): void => {
          this.copyId(chat);
        })
      if (chat.status !== ChatStatus.RUNNING) {
        MenuItem({ content: Copy.menu_delete })
          .contentFontColor(AppColor.error_text)
          .onClick((): void => {
            this.deleting = chat.id;
          })
      }
    }
  }

  /**
   * The three states as a picker rather than a cycle: a cycle shows one name per
   * tap and makes the user step through the modes to reach the one they want.
   */
  private themeMenu(): MenuElement[] {
    const out: MenuElement[] = [];
    for (const mode of ThemeMode.all()) {
      const m = mode;
      const label = ThemeMode.label(m);
      const item: MenuElement = {
        value: m === this.themeMode ? `✓ ${label}` : label,
        action: (): void => {
          this.pickTheme(m);
        }
      };
      out.push(item);
    }
    return out;
  }

  private pickTheme(mode: string): void {
    const ctx = this.ctx();
    if (ctx === undefined || mode === this.themeMode) {
      return;
    }
    ThemeManager.choose(ctx, mode).then((applied: string): void => {
      this.themeMode = applied;
    });
  }

  private logout(): void {
    const ctx = this.ctx();
    const hub = this.hub();
    hub.app.detachView(this.pull);
    hub.reset();
    const back = (): void => {
      this.getUIContext().getRouter().replaceUrl({ url: 'pages/Index' });
    };
    if (ctx === undefined) {
      back();
      return;
    }
    hub.app.signOut(ctx).then((): void => {
      back();
    });
  }

  @Builder
  headerButtons() {
    AppButton({
      label: Copy.home_theme,
      a11yLabel: Copy.a11y_theme_picker,
      quiet: true,
      onTap: (): void => {
        this.themeOpen = true;
      }
    })
      // The plain bindMenu(content) form binds to the __Common__ node this custom
      // component generates, where the inner Button wins the tap and the menu never
      // opens (seen on the emulator). The isShow overload is driven by state instead,
      // so no gesture has to reach that node; onWillDisappear hands the flag back.
      .bindMenu(this.themeOpen, this.themeMenu(), {
        onWillDisappear: (): void => {
          this.themeOpen = false;
        }
      })
    AppButton({
      label: Copy.home_logout,
      quiet: true,
      onTap: (): void => {
        this.logout();
      }
    })
  }

  @Builder
  header() {
    Column({ space: AppSpace.xs }) {
      if (this.wBp === Bp.xs) {
        // At xs the title itself measured one glyph (39px of 720px at 240vp),
        // so it is dropped rather than rendered as "Q…". The two buttons alone
        // can still outgrow the row once the font scale is turned up (measured
        // at 240vp, "特大": 507px + 200px against 624px of content, the logout
        // label clipped at the window edge), so this row wraps instead of
        // squeezing; at standard scale both still share one line, right-aligned.
        Flex({
          wrap: FlexWrap.Wrap,
          justifyContent: FlexAlign.End,
          alignItems: ItemAlign.Center,
          space: { main: LengthMetrics.resource(AppSpace.sm), cross: LengthMetrics.resource(AppSpace.sm) }
        }) {
          this.headerButtons()
        }
        .width('100%')
      } else {
        Row({ space: AppSpace.sm }) {
          Text(Copy.home_title)
            .fontSize(AppType.title)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppColor.text)
            .accessibilityLevel('header')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          this.headerButtons()
        }
        .width('100%')
      }

      Text(Copy.fill(Copy.home_server_line, this.server)
        + '    '
        + Copy.fill(Copy.home_user_line,
          this.user.length > 0 ? this.user : Copy.home_no_auth_user))
        .fontSize(AppType.caption)
        .fontColor(AppColor.text_tertiary)
        .width('100%')
        // The visible line carries the address; the spoken summary must not.
        .accessibilityText(this.offline ? Copy.a11y_server_offline : Copy.a11y_server_summary)

      // Wrapping, not one Row: a long agent name takes the whole row and the
      // status chips — the approval one being this page's only way in to pending
      // approvals — are then measured past the window edge, off screen.
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        Text(Copy.home_agent_label)
          .fontSize(AppType.body)
          .fontColor(AppColor.text_secondary)
          .margin({ right: AppSpace.sm })
        if (this.agents.length > 0) {
          Select(this.agentOptions())
            .value(this.agentText)
            .font({ size: AppType.body })
            .fontColor(AppColor.accent_text)
            .selected(this.agentIndex())
            .constraintSize({ maxWidth: '100%' })
            .accessibilityText(Copy.a11y_agent_picker)
            .accessibilityDescription(Copy.fill(Copy.a11y_current_value, this.agentText))
            .onSelect((index: number): void => {
              this.pickAgent(index);
            })
        } else {
          Text(this.agentText)
            .fontSize(AppType.body)
            .fontColor(AppColor.accent_text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '100%' })
        }
        Blank()
        if (this.pendingCount > 0) {
          Text(Copy.fillN(Copy.home_approvals, this.pendingCount))
            .fontSize(AppType.caption)
            .fontColor(AppColor.error_text)
            .margin({ left: AppSpace.sm })
            .accessibilityText(Copy.fillN(Copy.a11y_pending_approvals, this.pendingCount))
            .onClick(() => {
              this.jumpToApproval();
            })
        }
        if (this.bgCount > 0) {
          Text(Copy.fillN(Copy.home_bg_running, this.bgCount))
            .fontSize(AppType.caption)
            .fontColor(AppColor.success)
            .margin({ left: AppSpace.sm })
            .accessibilityText(Copy.fillN(Copy.a11y_background_running, this.bgCount))
        }
      }
      .width('100%')

      if (this.sessionExpired) {
        // A refused token never heals on its own, so this line is the way out:
        // tapping it runs the same sign-out the header button does.
        Text(Copy.home_session_expired)
          .fontSize(AppType.caption)
          .fontColor(AppColor.error_text)
          .width('100%')
          .onClick((): void => {
            this.logout();
          })
      } else if (this.offline) {
        Text(Copy.home_offline)
          .fontSize(AppType.caption)
          .fontColor(AppColor.warning_text)
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width(AppMeasure.panel(this.wBp))
    .padding({ top: AppSpace.lg })
  }

  /**
   * The compact toggle: a quiet bar that reads as a section header. When compact
   * is on, it also shows how many chats are hidden so the user knows the list
   * is not empty.
   */
  @Builder
  viewBar() {
    Row({ space: AppSpace.xs }) {
      Text(this.compact ? Copy.home_show_all : Copy.home_only_main)
        .fontSize(AppType.caption)
        .fontColor(AppColor.accent_text)
      Blank()
      if (this.compact) {
        Text(Copy.fillN(Copy.home_collapsed_hint, this.hiddenCount()))
          .fontSize(AppType.caption)
          .fontColor(AppColor.text_tertiary)
      }
    }
    .width('100%')
    .padding(AppSpace.sm)
    .backgroundColor(AppColor.surface_subtle)
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.row)
    .onClick(() => {
      this.toggleCompact();
    })
    .accessibilityGroup(true)
    .accessibilityText(this.compact ? Copy.a11y_view_all : Copy.a11y_view_main)
    .accessibilityDescription(this.compact
      ? Copy.fillN(Copy.home_collapsed_hint, this.hiddenCount()) : '')
  }

  @Builder
  groupHeader(group: ChannelGroup) {
    Row({ space: AppSpace.xs }) {
      // Only the label carries weight, so the count, the running chip and the
      // toggle label are a fixed tail that can never be pushed past the row edge;
      // at worst the label ellipsizes. This is what xs + "特大" needed: the tail
      // used to ride off-screen (measured 400px label + 226px chip + toggle
      // against 624px of content), which hid the very control that expands it.
      // The count is its own Text rather than the tail of the title string, so
      // the ellipsis eats the label and not `· 5`.
      Text(this.groupTitle(group))
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppColor.text_secondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(this.groupCount(group))
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppColor.text_secondary)
      // The page-level banner above the list already counts every running session,
      // and each expanded row says `进行中` on itself, so at xs this chip is the
      // one fact the narrowest bucket can give up to keep the label readable.
      if (this.runningIn(group) > 0 && this.wBp !== Bp.xs) {
        Text(Copy.fillN(Copy.home_group_running, this.runningIn(group)))
          .fontSize(AppType.caption)
          .fontColor(AppColor.success)
      }
      Text(this.isExpanded(group.key) ? Copy.home_group_collapse : Copy.home_group_expand)
        .fontSize(AppType.caption)
        .fontColor(AppColor.text_tertiary)
    }
    .width('100%')
    .padding(AppSpace.sm)
    .backgroundColor(AppColor.surface_subtle)
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.row)
    .onClick(() => {
      this.toggleGroup(group.key);
    })
    .accessibilityGroup(true)
    .accessibilityText(Copy.fill2(
      this.isExpanded(group.key) ? Copy.a11y_group_collapse : Copy.a11y_group_expand,
      group.label, `${this.chatsOf(group).length}`))
    .accessibilityDescription(this.runningIn(group) > 0 && this.wBp !== Bp.xs
      ? Copy.fillN(Copy.a11y_running_sessions, this.runningIn(group)) : '')
  }

  /**
   * Local storage and the way to clean it. It sits outside the list because it is
   * about the device, not about any one conversation.
   */
  @Builder
  storageBar() {
    Row({ space: AppSpace.sm }) {
      Column({ space: AppSpace.xxs }) {
        Text(Copy.fillN2(Copy.home_storage_line, humanBytes(this.mediaBytes), this.draftCount))
          .fontSize(AppType.caption)
          .fontColor(AppColor.text_secondary)
        Text(Copy.home_storage_note)
          .fontSize(AppType.caption)
          .fontColor(AppColor.text_quaternary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      AppButton({
        label: Copy.home_storage_clear,
        a11yLabel: Copy.a11y_cleanup_open,
        quiet: true,
        onTap: (): void => {
          this.openCleanup();
        }
      })
    }
    /** Same centered column as the list above it; '100%' reads flush-left on a tablet. */
    .width(AppMeasure.panel(this.wBp))
    .padding(AppSpace.sm)
    .backgroundColor(AppColor.surface_subtle)
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.row)
  }

  /**
   * The live band: every window working on a reply the phone is not reading, from
   * every channel at once.
   *
   * It sits above the groups because that is where a running answer belongs on a
   * phone: the same window can be buried under a collapsed 微信机器人 header, and
   * the one fact worth a scroll is which of them is still thinking. It is not a
   * group, so it has no toggle and no running chip of its own — the rows it lists
   * already say 进行中, and the header banner already counts them.
   */
  @Builder
  bandHeader() {
    Row({ space: AppSpace.xs }) {
      Text(Copy.home_running_chip)
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppColor.text_secondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(Copy.fillN(Copy.home_group_n, this.sections.band.length))
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppColor.text_secondary)
    }
    .width('100%')
    .padding(AppSpace.sm)
    .backgroundColor(AppColor.surface_subtle)
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.row)
    .accessibilityGroup(true)
    .accessibilityText(Copy.fillN(Copy.a11y_running_sessions, this.sections.band.length))
  }

  /**
   * A window's name is the only handle on it, so a rename that came from a row
   * showing '新会话' has to say which row it is about. The stamp does that: the list
   * sorts by the same value, so the newest row is the one the sheet names.
   */
  @Builder
  renameSheet(name: string, stamp: string) {
    Column() {
      Column({ space: AppSpace.sm }) {
        Text(Copy.rename_title)
          .fontSize(AppType.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppColor.text)
          .accessibilityLevel('header')
        Text(Copy.fill2(Copy.home_group_title, name, stamp))
          .fontSize(AppType.caption)
          .fontColor(AppColor.text_tertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        TextInput({ text: this.renameText, placeholder: Copy.rename_placeholder })
          .fontSize(AppType.body)
          .fontColor(AppColor.text)
          .backgroundColor(AppColor.surface)
          .border({ width: AppLine.thin, color: AppColor.border })
          .borderRadius(AppRadius.control)
          .height(AppSize.input_min)
          .width('100%')
          .onChange((v: string): void => {
            this.renameText = v;
          })
        Row({ space: AppSpace.sm }) {
          Blank()
          Text(Copy.cancel)
            .fontSize(AppType.body)
            .fontColor(AppColor.text_secondary)
            .padding(AppSpace.sm)
            .onClick((): void => {
              this.renaming = '';
            })
          Text(Copy.rename_save)
            .fontSize(AppType.body)
            .fontColor(AppColor.accent_text)
            .padding(AppSpace.sm)
            .onClick((): void => {
              this.saveRename();
            })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(AppSpace.lg)
      .backgroundColor(AppColor.surface_raised)
      .borderRadius(AppRadius.card)
      .width(AppMeasure.panel(this.wBp))
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.scrim)
  }

  /**
   * Deleting a window reaches every device sharing the account, so it is the one
   * menu item with a sheet behind it — and the sheet names the window rather than
   * saying 'this one', because a mis-tap on the wrong row would otherwise be
   * confirmed against a sentence that never told the user which row it was.
   */
  @Builder
  deleteSheet(name: string, stamp: string) {
    Column() {
      Column({ space: AppSpace.sm }) {
        Text(Copy.delete_title)
          .fontSize(AppType.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppColor.text)
          .accessibilityLevel('header')
        Text(Copy.fill(Copy.delete_body, name))
          .fontSize(AppType.body)
          .fontColor(AppColor.text_secondary)
        Row({ space: AppSpace.sm }) {
          Blank()
          Text(Copy.cancel)
            .fontSize(AppType.body)
            .fontColor(AppColor.text_secondary)
            .padding(AppSpace.sm)
            .onClick((): void => {
              this.deleting = '';
            })
          Text(Copy.delete_confirm)
            .fontSize(AppType.body)
            .fontColor(AppColor.error_text)
            .padding(AppSpace.sm)
            .onClick((): void => {
              this.confirmDelete();
            })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(AppSpace.lg)
      .backgroundColor(AppColor.surface_raised)
      .borderRadius(AppRadius.card)
      .width(AppMeasure.panel(this.wBp))
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.scrim)
  }

  /** The sheet copy reads the row by id: a poll may have renamed it in the meantime. */
  private sheetName(id: string): string {
    const chat = this.chatById(id);
    return chat === undefined ? '' : chat.name;
  }

  private sheetStamp(id: string): string {
    const chat = this.chatById(id);
    return chat === undefined ? '' : zoneStamp(chat.updated_at);
  }

  build() {
    Stack() {
      Column({ space: AppSpace.sm }) {
        this.header()

        if (this.chats.length === 0) {
          Text(Copy.home_empty)
            .fontSize(AppType.body)
            .fontColor(AppColor.text_secondary)
            .width(AppMeasure.panel(this.wBp))
        } else {
          // List.space takes number|string only, so the gap comes from item margins.
          List() {
            if (this.foregroundId.length > 0) {
              ListItem() {
                ForegroundCard({
                  chat: this.foreground,
                  onOpen: (chat: ChatSpec): void => {
                    this.openChat(chat);
                  }
                })
              }
              .margin({ bottom: AppSpace.sm })
              .bindContextMenu(this.rowMenu(this.foreground, true), ResponseType.LongPress)
              ListItem() {
                this.viewBar()
              }
              .margin({ bottom: AppSpace.xs })
            }
            // The live band comes before the groups: a running window can sit under
            // a channel header the user folded away, and on a phone the scroll spent
            // finding it is the cost of not having it here.
            if (this.sections.band.length > 0) {
              ListItem() {
                this.bandHeader()
              }
              .margin({ bottom: AppSpace.xs })
              ForEach(this.sections.band, (chat: ChatSpec) => {
                ListItem() {
                  SessionRow({
                    chat: chat,
                    onOpen: (target: ChatSpec): void => {
                      this.openChat(target);
                    }
                  })
                }
                .margin({ bottom: AppSpace.xs })
                .bindContextMenu(this.rowMenu(chat, false), ResponseType.LongPress)
              }, (chat: ChatSpec): string => this.rowKey(chat))
            }
            if (!this.hidingGroups()) {
              ForEach(ChannelGroups.all(), (group: ChannelGroup) => {
                if (this.chatsOf(group).length > 0) {
                  ListItem() {
                    this.groupHeader(group)
                  }
                  .margin({ bottom: AppSpace.xs })
                  if (this.isExpanded(group.key)) {
                    ForEach(this.chatsOf(group), (chat: ChatSpec) => {
                      ListItem() {
                        SessionRow({
                          chat: chat,
                          onOpen: (target: ChatSpec): void => {
                            this.openChat(target);
                          }
                        })
                      }
                      .margin({ bottom: AppSpace.xs })
                      .bindContextMenu(this.rowMenu(chat, false), ResponseType.LongPress)
                    }, (chat: ChatSpec): string => this.rowKey(chat))
                  }
                }
              }, (group: ChannelGroup): string => group.key)

              if (this.sections.archived.length > 0) {
                ListItem() {
                  this.groupHeader(this.archivedGroup())
                }
                .margin({ bottom: AppSpace.xs })
                if (this.isExpanded(ARCHIVED_KEY)) {
                  ForEach(this.sections.archived, (chat: ChatSpec) => {
                    ListItem() {
                      SessionRow({
                        chat: chat,
                        onOpen: (target: ChatSpec): void => {
                          this.openChat(target);
                        }
                      })
                    }
                    .margin({ bottom: AppSpace.xs })
                    .bindContextMenu(this.rowMenu(chat, false), ResponseType.LongPress)
                  }, (chat: ChatSpec): string => this.rowKey(chat))
                }
              }
            }
          }
          .width(AppMeasure.panel(this.wBp))
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        }

        this.storageBar()

        if (this.notice.length > 0) {
          Text(this.notice)
            .fontSize(AppType.caption)
            .fontColor(AppColor.error_text)
            .width(AppMeasure.panel(this.wBp))
        }

        Row({ space: AppSpace.sm }) {
          Column() {
            AppButton({
              label: Copy.home_new_chat,
              grow: true,
              disabled: this.creating,
              onTap: (): void => {
                this.createChat();
              }
            })
          }
          .layoutWeight(1)
          Column() {
            AppButton({
              label: Copy.home_refresh,
              quiet: true,
              grow: true,
              onTap: (): void => {
                this.hub().app.refreshAgents();
                this.hub().poller.poke();
              }
            })
          }
          .layoutWeight(1)
        }
        .width(AppMeasure.panel(this.wBp))
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Center)
      .padding({ left: AppSpace.lg, right: AppSpace.lg, bottom: AppSpace.lg })
      .width('100%')
      .height('100%')
      .backgroundColor(AppColor.bg)

      // The two sheets are layers over the page, and only the one whose row started
      // it exists: a menu tap sets an id, and setting it back to '' tears the sheet
      // down. Read by id, so a poll that renames the row renames what the sheet says.
      if (this.renaming.length > 0) {
        this.renameSheet(this.sheetName(this.renaming), this.sheetStamp(this.renaming))
      }
      if (this.deleting.length > 0) {
        this.deleteSheet(this.sheetName(this.deleting), this.sheetStamp(this.deleting))
      }
    }
    .width('100%')
    .height('100%')
  }
}
