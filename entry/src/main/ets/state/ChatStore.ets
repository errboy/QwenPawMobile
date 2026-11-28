/**
 * Single source of truth for one chat window.
 *
 * Rules that keep the v1 defects out:
 *   - Membership changes publish a **new** array (so the page's @State re-renders);
 *     content changes mutate an @Observed UiMessage in place (so a token does not
 *     rebuild the list).
 *   - Reconnect reloads history but re-appends the queued bubbles instead of
 *     wiping them, which is how v1 lost an interjected message on every retry.
 *   - Nothing here polls: the page registers with GlobalPoller and forwards
 *     snapshots, so /api/chats is fetched once per tick for the whole app.
 */
import { common } from '@kit.AbilityKit';
import { ApprovalApi } from '../api/ApprovalApi';
import { ChatApi } from '../api/ChatApi';
import { UploadApi } from '../api/UploadApi';
import { Failure } from '../core/Failure';
import { nowStamp, stampText } from '../core/Format';
import { ChatPreferences } from '../core/Prefs';
import { ChatStatus, ContentType, MsgType, Role, RunStatus, ToolTypes } from '../core/Wire';
import { MediaLoader, MediaValue } from '../media/MediaLoader';
import { AudioPlayer } from '../media/AudioPlayer';
import { Export } from '../media/Export';
import { Attachment } from '../model/Attachment';
import { ChatPreference, SentMedia } from '../model/ChatPrefs';
import {
  ApprovalInfo,
  ChatHistory,
  ChatMessageModel,
  ChatRef,
  ChatSpec,
  LoopModeInfo,
  UploadResult
} from '../model/Dtos';
import { LoopModes } from '../model/LoopModes';
import { PartTemplates, Parts } from '../model/Parts';
import { POLL_INTERVAL_MS, PollSnapshot, PollTarget } from '../polling/GlobalPoller';
import { StreamReducer, Upsert } from '../stream/StreamReducer';
import { RunController, RunPhase, RunSink } from '../stream/RunController';
import { Copy } from '../l10n/Copy';
import { NoticeTone, UiKind, UiMessage } from './UiMessage';

/** Wire copy for part labels, sourced from Copy.ets instead of hardcoded. */
function partTemplates(): PartTemplates {
  const t = new PartTemplates();
  t.image = Copy.chat_part_image;
  t.video = Copy.chat_part_video;
  t.audio = Copy.chat_part_audio;
  t.fileTemplate = Copy.chat_part_file;
  t.unknownTool = Copy.chat_default_tool_name;
  t.inlineFile = Copy.chat_file_inline;
  t.outputSuffix = Copy.chat_tool_output_suffix;
  return t;
}

/**
 * Sends one chat keeps a media echo for, newest last. It is a display aid for the
 * turns this phone sent, and the ones a user still scrolls to are the recent ones;
 * an older turn simply comes back the way it does on the desktop.
 */
const MAX_SENT_MEDIA: number = 20;
/** A delayed history row gets three reads, then waits for a page return or idle edge. */
const MAX_CATCH_UP_ATTEMPTS: number = 3;

/** One visible owner per message, even if a recycled list draws it more than once. */
class MediaLease {
  ref: string = '';
  count: number = 0;
}

export class ChatStore implements RunSink, PollTarget {
  readonly ref: ChatRef;
  items: UiMessage[] = [];
  /** Changes when row membership, order or tool-grouping shape changes. */
  structureRev: number = 0;
  /** Distinct media/file references currently in the transcript. */
  assetCount: number = 0;
  approvals: ApprovalInfo[] = [];
  bgRunning: ChatSpec[] = [];
  phase: string = RunPhase.IDLE;
  loading: boolean = true;
  uploading: boolean = false;
  /** Seconds stamp for the approval countdown; a plain field the page mirrors. */
  nowSec: number = Math.floor(Date.now() / 1000);
  /**
   * Bumped when an image lands. Decoding changes a bubble's height long after the
   * history scroll settled, so the page cannot tell from the item list alone that
   * it has to stick to the tail again.
   */
  mediaRev: number = 0;

  /** The finish stamp this window has proved is already in its transcript. */
  private seenFinishedAt: string = '';
  /** A newer finish stamp stays pending until history actually covers it. */
  private pendingFinishedAt: string = '';
  private catchUpAttempts: number = 0;
  private catchUpTimer: number = -1;
  /** When history was last reloaded, so the poller does not fetch it twice. */
  private lastPullSec: number = 0;
  /**
   * History reads are shared, but a live update invalidates the read that was
   * already in flight. Its late reply must not rebuild the list underneath a send
   * or a stream. The next read gets a new ticket and a new request.
   */
  private historyTicket: number = 0;
  private historyPull?: Promise<boolean>;
  private liveRevision: number = 0;
  private bootstrapSeq: number = 0;
  private disposed: boolean = false;
  /** Hidden idle stores remember the latest poll so page return can replay it. */
  private lastSnapshot?: PollSnapshot;
  /** Local echoes stay protected until their POST has really been submitted. */
  private readonly pendingBubbles: Set<string> = new Set();
  /** Each channel stays visible even while a streaming bubble has no media ref yet. */
  private readonly visibleImageKeys: Set<string> = new Set();
  private readonly visibleVideoKeys: Set<string> = new Set();
  private audioTicket: number = 0;
  private approvalTicket: number = 0;
  /** Voice and attachment sends can overlap, so a boolean loses the last upload. */
  private uploadsInFlight: number = 0;

  private readonly api: ChatApi;
  private readonly uploadApi: UploadApi;
  private readonly approvalApi: ApprovalApi;
  private readonly media: MediaLoader;
  private readonly audio: AudioPlayer;
  private readonly templates: PartTemplates;
  private readonly controller: RunController;
  /** Message key -> current array position; rebuilt only when rows move. */
  private readonly keyIndex: Map<string, number> = new Map();
  /** Visible bubbles own media leases; off-screen history owns no decoded bitmap. */
  private readonly imageLeases: Map<string, MediaLease> = new Map();
  private readonly videoLeases: Map<string, MediaLease> = new Map();
  private views: Array<() => void> = [];
  private noticeSeq: number = 0;
  private clock: number = -1;

  constructor(ref: ChatRef, api: ChatApi, uploadApi: UploadApi, approvalApi: ApprovalApi,
    media: MediaLoader, audio: AudioPlayer) {
    this.ref = ref;
    this.api = api;
    this.uploadApi = uploadApi;
    this.approvalApi = approvalApi;
    this.media = media;
    this.audio = audio;
    this.templates = partTemplates();
    this.controller = new RunController(api, this, new StreamReducer(this.templates));
    this.controller.bind(ref.chatId, ref.sessionId, ref.userId);
  }

  // ---------- view plumbing ----------

  /**
   * A page subscribes with the closure it created once, so detach can identify it.
   * Closures rather than a view interface because an ArkUI struct cannot implement
   * one.
   */
  attachView(onChange: () => void): void {
    if (this.views.indexOf(onChange) < 0) {
      this.views.push(onChange);
    }
    this.startClock();
    // The poller deliberately suppresses equal snapshots. A hidden idle store may
    // have skipped the only notification carrying a newly finished remote turn.
    if (this.lastSnapshot !== undefined) {
      this.onPoll(this.lastSnapshot);
      // Page return is a fresh look, not a retry delayed by the last history read.
      this.resumeCatchUp(true);
    }
  }

  detachView(onChange: () => void): void {
    const index = this.views.indexOf(onChange);
    if (index >= 0) {
      this.views.splice(index, 1);
    }
    if (this.views.length === 0) {
      this.stopClock();
    }
  }

  /**
   * A second clock, 1s, purely for the approval countdown: it touches no network.
   * It only runs while a view is attached, so a backgrounded page stops ticking.
   */
  private startClock(): void {
    if (this.clock >= 0) {
      return;
    }
    this.clock = setInterval((): void => {
      if (this.approvals.length === 0) {
        return;
      }
      this.nowSec = Math.floor(Date.now() / 1000);
      this.emit();
    }, 1000);
  }

  private stopClock(): void {
    if (this.clock >= 0) {
      clearInterval(this.clock);
      this.clock = -1;
    }
  }

  private emit(): void {
    for (const view of this.views.slice()) {
      view();
    }
  }

  hasViews(): boolean {
    return this.views.length > 0;
  }

  /** Only a quiet, detached window may be dropped without losing user work. */
  canEvict(): boolean {
    return !this.disposed && !this.hasViews() && !this.loading && this.uploadsInFlight === 0
      && !this.controller.busy() && this.historyPull === undefined;
  }


  dispose(): void {
    this.disposed = true;
    this.views = [];
    this.clearCatchUpTimer();
    this.pendingFinishedAt = '';
    this.pendingBubbles.clear();
    this.visibleImageKeys.clear();
    this.visibleVideoKeys.clear();
    this.audioTicket += 1;
    this.approvalTicket += 1;
    this.invalidateHistory();
    this.stopClock();
    this.stopAudio();
    this.releaseMediaLeases();
    this.controller.dispose();
    this.items = [];
    this.keyIndex.clear();
    this.approvals = [];
    this.bgRunning = [];
    this.assetCount = 0;
    this.structureRev += 1;
  }

  /** Cache-file labels must survive an idle transcript being evicted. */
  rememberLabels(out: Map<string, string>, nameOf: (ref: string) => string): void {
    for (const item of this.items) {
      ChatStore.label(out, nameOf, item.videoRef, Parts.leafOf(item.videoRef));
      ChatStore.label(out, nameOf, item.audioRef, Parts.leafOf(item.audioRef));
      ChatStore.label(out, nameOf, item.fileRef, Parts.shortPath(item.fileName));
    }
  }

  private static label(out: Map<string, string>, nameOf: (ref: string) => string,
    ref: string, label: string): void {
    if (ref.length > 0 && label.length > 0) {
      out.set(nameOf(ref), label);
    }
  }

  // ---------- public actions ----------

  busy(): boolean {
    return this.controller.busy();
  }

  isDisposed(): boolean {
    return this.disposed;
  }

  /** Route params are known only after the page opens, so bind late too. */
  rebind(chatId: string, sessionId: string, userId: string): void {
    if (chatId !== this.ref.chatId || sessionId !== this.ref.sessionId
      || userId !== this.ref.userId) {
      this.invalidateHistory();
    }
    this.controller.bind(chatId, sessionId, userId);
  }

  // ---------- composer preferences ----------
  /** Loop catalog, kept here so a send can resolve a mode without refetching. */
  private loopModes: LoopModeInfo[] = [];

  setLoopModes(modes: LoopModeInfo[]): void {
    this.loopModes = modes;
  }

  /** Live composer choices. Empty fields mean 'follow the PC agent's default'. */
  prefs(): ChatPreference {
    return this.controller.pref;
  }

  /**
   * Load this chat's stored choices. The server keeps no per-session copy of the
   * approval level or the model slot, so the phone is the only place they exist.
   */
  async restorePrefs(ctx: common.Context): Promise<void> {
    const stored = await ChatPreferences.get(ctx, this.ref.chatId);
    stored.chatId = this.ref.chatId;
    this.controller.pref = stored;
    this.emit();
  }

  async savePrefs(ctx: common.Context, pref: ChatPreference): Promise<void> {
    pref.chatId = this.ref.chatId;
    this.controller.pref = pref;
    await ChatPreferences.set(ctx, pref);
    this.emit();
  }

  /**
   * Persist the composer draft. Deliberately does not emit: the text on screen is
   * already the source of truth while the page is open, and an emit per keystroke
   * would re-render the whole conversation.
   */
  async saveDraft(ctx: common.Context, draft: string): Promise<void> {
    const pref = this.controller.pref;
    if (pref.draft === draft) {
      return;
    }
    pref.draft = draft;
    pref.chatId = this.ref.chatId;
    await ChatPreferences.set(ctx, pref);
  }

  async bootstrap(): Promise<void> {
    const seq = ++this.bootstrapSeq;
    this.loading = true;
    this.emit();
    try {
      const running = await this.resyncFromHistory();
      if (running) {
        this.controller.adoptRunningHistory();
      }
    } catch (e) {
      if (seq === this.bootstrapSeq) {
        this.pushNotice(Copy.fill(Copy.notice_history_failed, Failure.from(e as Object).message),
          NoticeTone.ERROR);
      }
    } finally {
      // A second bootstrap owns the spinner now; the older request cannot clear it.
      if (seq === this.bootstrapSeq) {
        this.loading = false;
        this.resumeCatchUp();
        this.emit();
      }
    }
  }

  /** Send now, or interrupt the live run and queue this message behind it. */
  async send(ctx: common.Context | undefined, text: string,
    attachments: Attachment[]): Promise<void> {
    if (this.disposed) {
      return;
    }
    const trimmed = text.trim();
    if (trimmed.length === 0 && attachments.length === 0) {
      return;
    }
    let uploads: UploadResult[] = [];
    let pendingKey: string = '';
    if (attachments.length > 0) {
      // Keep the window non-evictable until the request is really submitted. The
      // local echo write is another await, and dropping the store in that gap used
      // to dispose the controller just before the send reached it.
      this.uploadsInFlight += 1;
      this.uploading = true;
      this.emit();
    }
    try {
      if (attachments.length > 0) {
        try {
          uploads = await this.uploadApi.uploadAll(attachments);
        } catch (e) {
          this.pushNotice(Copy.fill(Copy.notice_upload_failed,
            Failure.from(e as Object).message), NoticeTone.ERROR);
          return;
        }
      }
      if (this.disposed) {
        return;
      }
      const mimes: string[] = attachments.map((a: Attachment): string => a.mime);
      // The loop mode is a prefix on the text, not a field on the body, and a live
      // run must not have a second command queued in front of it.
      const wire = LoopModes.apply(trimmed, this.loopModes, this.controller.pref.loopSlash,
        !this.controller.busy());
      const parts = ChatApi.buildParts(wire, uploads, mimes);
      const bubble = this.addUserBubble(wire, uploads, mimes);
      pendingKey = bubble.key;
      this.pendingBubbles.add(pendingKey);
      // Recorded before the run opens: the point of the echo is that the media is
      // still here after a reload, and a reload can happen the moment the turn ends.
      // No context means no record, which costs a thumbnail and never the send.
      let cid: string = '';
      if (uploads.length > 0 && ctx !== undefined) {
        try {
          cid = await this.rememberSentMedia(ctx, bubble);
        } catch (e) {
          // The echo is a display aid. A preference failure must not eat the send.
          this.pushNotice(Copy.fill(Copy.notice_media_echo_failed,
            Failure.from(e as Object).message), NoticeTone.ERROR);
        }
      }
      if (this.disposed) {
        return;
      }
      this.controller.submit(bubble.key, parts, cid);
    } finally {
      if (pendingKey.length > 0) {
        this.pendingBubbles.delete(pendingKey);
      }
      this.uploadsInFlight -= 1;
      this.uploading = this.uploadsInFlight > 0;
      if (!this.disposed) {
        this.resumeCatchUp();
        this.emit();
      }
    }
  }

  recallQueued(key: string): void {
    this.controller.recall(key);
  }

  stopRun(): void {
    this.controller.requestStop();
  }

  /**
   * One tap plays a clip, the next stops it. The player is app-wide, so starting
   * here also silences whichever bubble was holding the speaker before.
   */
  async playAudio(m: UiMessage): Promise<void> {
    if (this.disposed || m.audioRef.length === 0) {
      return;
    }
    if (this.audio.current() === m.key) {
      this.audioTicket += 1;
      m.audioPlaying = false;
      this.audio.stop();
      this.emit();
      return;
    }
    const ticket = ++this.audioTicket;
    const source = await this.media.audioSource(m.audioRef);
    const held = this.messageAt(m.key);
    if (this.disposed || ticket !== this.audioTicket || held === undefined
      || held.audioRef !== m.audioRef) {
      return;
    }
    if (source.length === 0) {
      this.pushNotice(Copy.chat_audio_unavailable, NoticeTone.ERROR);
      return;
    }
    held.audioPlaying = true;
    this.emit();
    this.audio.play(held.key, source, (key: string): void => {
      this.clearPlaying(key, ticket);
    }, (message: string): void => {
      if (this.disposed || ticket !== this.audioTicket) {
        return;
      }
      this.clearPlaying(held.key, ticket);
      this.pushNotice(Copy.fill(Copy.notice_audio_failed, message), NoticeTone.ERROR);
    });
  }

  /** Leaving a window must not leave its voice note playing behind the page. */
  stopAudio(): void {
    this.audioTicket += 1;
    const current = this.audio.current();
    const index = this.indexOf(current);
    if (current.length > 0 && index >= 0) {
      this.items[index].audioPlaying = false;
      this.audio.stop();
      if (!this.disposed) {
        this.emit();
      }
    }
  }

  private clearPlaying(key: string, ticket: number): void {
    if (this.disposed || ticket !== this.audioTicket) {
      return;
    }
    const index = this.indexOf(key);
    if (index >= 0) {
      this.items[index].audioPlaying = false;
      this.emit();
    }
  }

  /**
   * Open a document in an app on the phone. Its bytes live on the PC, so they are
   * fetched into the media cache first — the same copy the asset panel would save —
   * and only then handed to whichever reader the system matches. A second tap while
   * the first is still fetching does nothing: two copies of one file, opened twice,
   * reads as the app being slow rather than as a busy flag nobody honoured.
   */
  async openFile(ctx: common.Context, m: UiMessage): Promise<void> {
    if (m.fileRef.length === 0 || m.fileBusy) {
      return;
    }
    m.fileBusy = true;
    this.emit();
    try {
      const name = m.fileName.length > 0 ? m.fileName : m.fileRef;
      const path = await this.media.localPath(m.fileRef);
      if (this.disposed) {
        return;
      }
      if (path.length === 0) {
        this.pushNotice(Copy.fill(Copy.assets_fetch_failed, Parts.leafOf(name)), NoticeTone.ERROR);
        return;
      }
      const detail = await Export.open(ctx as common.UIAbilityContext, path, name);
      if (!this.disposed && detail.length > 0) {
        this.pushNotice(detail, NoticeTone.ERROR);
      }
    } finally {
      m.fileBusy = false;
      if (!this.disposed) {
        this.emit();
      }
    }
  }

  /** The user's decision is never made for them: this only fires on a tap. */
  async decide(approval: ApprovalInfo, approved: boolean): Promise<void> {
    const ticket = ++this.approvalTicket;
    const display = approval.tool_display_name.length > 0
      ? approval.tool_display_name : approval.tool_name;
    try {
      if (approved) {
        const resp = await this.approvalApi.approve(approval, this.ref.userId);
        if (this.disposed || ticket !== this.approvalTicket) {
          return;
        }
        const serverMessage = Parts.str(resp.message);
        this.pushNotice(Copy.fill(Copy.approval_approved,
          serverMessage.length > 0 ? serverMessage : display), NoticeTone.MUTED);
      } else {
        await this.approvalApi.deny(approval, Copy.approval_denied_reason, this.ref.userId);
        if (this.disposed || ticket !== this.approvalTicket) {
          return;
        }
        this.pushNotice(Copy.fill(Copy.approval_denied, display), NoticeTone.MUTED);
      }
      this.dropApproval(approval.request_id);
      // The blocked run resumes server-side. If no stream is live the next poll
      // tick is up to 10s away, so re-attach now instead of leaving the bubble dry.
      if (!this.controller.busy()) {
        this.controller.attach();
      }
    } catch (e) {
      if (this.disposed || ticket !== this.approvalTicket) {
        return;
      }
      this.pushNotice(Copy.fill(Copy.notice_approval_failed, Failure.from(e as Object).message),
        NoticeTone.ERROR);
    }
  }

  /** The page owns the picker, so its failures still have to reach the notice feed. */
  reportPickFailure(detail: string): void {
    this.pushNotice(Copy.fill(Copy.notice_pick_failed, detail), NoticeTone.ERROR);
  }

  /** Files the picker handed over but the phone will not upload. */
  reportPickSkipped(detail: string): void {
    if (detail.length > 0) {
      this.pushNotice(Copy.fill(Copy.notice_pick_skipped, detail), NoticeTone.MUTED);
    }
  }

  /** A recording that never became a file, including a refused microphone. */
  reportVoiceFailure(detail: string): void {
    this.pushNotice(detail, NoticeTone.ERROR);
  }

  onPoll(snapshot: PollSnapshot): void {
    if (this.disposed) {
      return;
    }
    this.lastSnapshot = snapshot;
    if (!this.hasViews() && !this.controller.busy()) {
      return;
    }
    const mine: ApprovalInfo[] = [];
    const bg: ChatSpec[] = [];
    let running = false;
    let finishedAt = '';
    for (const a of snapshot.approvals) {
      if (ApprovalApi.belongsTo(a, this.ref.sessionId)) {
        mine.push(a);
      }
    }
    for (const c of snapshot.chats) {
      if (c.id === this.ref.chatId) {
        running = c.status === ChatStatus.RUNNING;
        // The desktop sends null until this chat's first run ever finishes.
        finishedAt = c.last_finished_at === null ? '' : c.last_finished_at;
      } else if (c.status === ChatStatus.RUNNING) {
        bg.push(c);
      }
    }
    this.approvals = mine;
    this.bgRunning = bg;
    this.nowSec = Math.floor(Date.now() / 1000);
    this.controller.probe(running);
    this.catchUpTurn(finishedAt);
    this.emit();
  }

  /**
   * Catch a turn this window never watched. A run that starts and finishes inside
   * one 10s gap is never attached to, and even when it is attached the stream
   * never carries the other side's own message, so the chat's finish stamp is the
   * only remaining evidence that the transcript moved without us.
   */
  private catchUpTurn(finishedAt: string): void {
    if (this.disposed || finishedAt.length === 0 || finishedAt === this.seenFinishedAt
      || (this.pendingFinishedAt.length > 0 && finishedAt < this.pendingFinishedAt)) {
      return;
    }
    const newTarget = finishedAt !== this.pendingFinishedAt;
    if (newTarget) {
      this.pendingFinishedAt = finishedAt;
      this.catchUpAttempts = 0;
      this.clearCatchUpTimer();
    }
    if (this.loading || this.uploading || this.controller.busy() || this.historyPull !== undefined) {
      return;
    }
    if (this.catchUpAttempts >= MAX_CATCH_UP_ATTEMPTS) {
      return;
    }
    // A newly observed finish stamp may be newer than the just-loaded history.
    // Only retries of the same target use the recent-read cooldown.
    if (!newTarget && this.pulledRecently()) {
      this.scheduleCatchUp();
      return;
    }
    this.tryCatchUp();
  }

  /** A page return or a finished local run gets a fresh, bounded retry budget. */
  resumeCatchUp(force: boolean = false): void {
    if (this.disposed || this.pendingFinishedAt.length === 0 || this.loading
      || this.uploading || this.controller.busy()) {
      return;
    }
    if (this.catchUpAttempts >= MAX_CATCH_UP_ATTEMPTS) {
      this.catchUpAttempts = 0;
    }
    this.clearCatchUpTimer();
    if (this.historyPull !== undefined) {
      return;
    }
    if (!force && this.pulledRecently()) {
      this.scheduleCatchUp();
    } else {
      this.tryCatchUp();
    }
  }

  private tryCatchUp(): void {
    if (this.disposed || this.pendingFinishedAt.length === 0 || this.loading
      || this.uploading || this.controller.busy() || this.historyPull !== undefined
      || this.catchUpAttempts >= MAX_CATCH_UP_ATTEMPTS) {
      return;
    }
    this.clearCatchUpTimer();
    this.catchUpAttempts += 1;
    this.resyncFromHistory().then((): void => {
      if (!this.disposed && this.pendingFinishedAt.length > 0) {
        this.scheduleCatchUp();
      }
    }).catch((e: Object): void => {
      if (this.disposed || this.pendingFinishedAt.length === 0) {
        return;
      }
      if (this.catchUpAttempts >= MAX_CATCH_UP_ATTEMPTS) {
        this.pushNotice(Copy.fill(Copy.notice_history_failed, Failure.from(e).message),
          NoticeTone.ERROR);
      }
      this.scheduleCatchUp();
    });
  }

  private scheduleCatchUp(): void {
    if (this.disposed || this.pendingFinishedAt.length === 0
      || this.catchUpAttempts >= MAX_CATCH_UP_ATTEMPTS || this.catchUpTimer >= 0) {
      return;
    }
    this.catchUpTimer = setTimeout((): void => {
      this.catchUpTimer = -1;
      this.tryCatchUp();
    }, POLL_INTERVAL_MS);
  }

  private clearCatchUpTimer(): void {
    if (this.catchUpTimer >= 0) {
      clearTimeout(this.catchUpTimer);
      this.catchUpTimer = -1;
    }
  }

  /** True while a reload from the run's own terminal frame still covers this turn. */
  private pulledRecently(): boolean {
    return this.lastPullSec > 0
      && Math.floor(Date.now() / 1000) - this.lastPullSec < POLL_INTERVAL_MS / 1000;
  }

  /** Only a history row at or beyond the observed finish stamp proves coverage. */
  private coversFinishedAt(h: ChatHistory, target: string): boolean {
    let hasStamp = false;
    for (const m of h.messages) {
      const stamp = Parts.str(m.metadata?.finished_at);
      if (stamp.length > 0) {
        hasStamp = true;
        if (stamp >= target) {
          return true;
        }
      }
    }
    if (hasStamp) {
      return false;
    }
    // Older servers did not put finished_at on messages. A successful idle,
    // non-empty read is the best evidence available there; a failed or stale read
    // never reaches this fallback.
    return !this.controller.busy() && h.status !== ChatStatus.RUNNING && h.messages.length > 0;
  }

  private commitCoveredHistory(h: ChatHistory, target: string): void {
    if (target.length === 0 || !this.coversFinishedAt(h, target)) {
      return;
    }
    this.seenFinishedAt = target;
    this.pendingFinishedAt = '';
    this.catchUpAttempts = 0;
    this.clearCatchUpTimer();
  }

  // ---------- RunSink ----------

  applyUpsert(u: Upsert): void {
    if (this.disposed) {
      return;
    }
    this.bumpLive();
    const index = this.indexOf(u.key);
    if (index < 0) {
      const created = new UiMessage();
      created.key = u.key;
      created.kind = u.kind;
      created.role = u.role;
      created.name = u.name;
      created.text = u.text;
      created.streaming = u.streaming;
      created.imageRef = u.imageUrl;
      created.videoRef = u.videoUrl;
      created.audioRef = u.audioUrl;
      created.fileRef = u.fileUrl;
      created.fileName = u.fileName;
      // A live turn has no server instant yet — the stream carries none — so the
      // phone stamps its own. The reload that follows replaces it with the server's.
      created.stamp = nowStamp();
      this.push(created);
      this.ensureVisibleMedia(created);
      this.emit();
      return;
    }
    const held = this.items[index];
    const kindChanged = held.kind !== u.kind;
    let assetsChanged = false;
    held.kind = u.kind;
    held.name = u.name;
    held.text = u.text;
    held.streaming = u.streaming;
    if (u.imageUrl.length > 0 && held.imageRef !== u.imageUrl) {
      this.replaceImageRef(held, u.imageUrl);
      assetsChanged = true;
    }
    if (u.videoUrl.length > 0) {
      const moved = held.videoRef !== u.videoUrl;
      held.videoRef = u.videoUrl;
      if (moved) {
        this.replaceVideoRef(held, u.videoUrl);
        assetsChanged = true;
      }
    }
    if (u.audioUrl.length > 0 && held.audioRef !== u.audioUrl) {
      held.audioRef = u.audioUrl;
      assetsChanged = true;
    }
    if (u.fileUrl.length > 0 || u.fileName.length > 0) {
      if (held.fileRef !== u.fileUrl) {
        assetsChanged = true;
      }
      held.fileRef = u.fileUrl;
      held.fileName = u.fileName;
    }
    if (assetsChanged) {
      this.recountAssets();
    }
    if (kindChanged || assetsChanged) {
      this.structureRev += 1;
    }
    this.ensureVisibleMedia(held);
    this.emit();
  }

  markQueued(key: string): void {
    const index = this.indexOf(key);
    if (index < 0) {
      return;
    }
    const held = this.items[index];
    if (held.kind !== UiKind.QUEUED) {
      held.kind = UiKind.QUEUED;
      this.structureRev += 1;
    }
    this.emit();
  }

  markUnqueued(key: string): void {
    const index = this.indexOf(key);
    if (index < 0) {
      return;
    }
    const m = this.items[index];
    const kind = m.text.length > 0 ? UiKind.TEXT : UiKind.QUEUED;
    if (m.kind !== kind) {
      m.kind = kind;
      this.structureRev += 1;
    }
    m.streaming = false;
    this.emit();
  }

  forgetBubble(key: string): void {
    this.visibleImageKeys.delete(key);
    this.visibleVideoKeys.delete(key);
    this.dropImageLease(key);
    this.dropVideoLease(key);
    const index = this.indexOf(key);
    if (index >= 0) {
      this.spliceAt(index);
    }
  }

  /**
   * Marks the bubble as one the server refused to take, which also makes it
   * survive the history rebuild that follows: an ordinary optimistic bubble is
   * dropped there because a rebuild assumes every message it removed went out.
   * Without this the user's text disappears with no trace of the rejected send.
   */
  onSendUndelivered(key: string): void {
    const index = this.indexOf(key);
    if (index < 0) {
      return;
    }
    const m = this.items[index];
    m.undelivered = true;
    m.streaming = false;
    this.pushNotice(Copy.notice_undelivered, NoticeTone.ERROR);
  }

  onRunFinished(status: string, errorText: string): void {
    if (this.disposed) {
      return;
    }
    this.bumpLive();
    this.finishStreaming();
    if (status === RunStatus.FAILED) {
      this.pushNotice(Copy.fill(Copy.notice_generation_failed,
        errorText.length > 0 ? errorText : Copy.notice_unknown_error), NoticeTone.ERROR);
    } else if (status === RunStatus.CANCELLED) {
      this.pushNotice(Copy.notice_stopped, NoticeTone.MUTED);
    }
    this.emit();
  }

  onRateLimited(detail: string): void {
    this.pushNotice(Copy.fill(Copy.notice_rate_limited, detail), NoticeTone.ERROR);
  }

  onTransportError(detail: string): void {
    this.pushNotice(detail, NoticeTone.ERROR);
  }

  onStopFailed(detail: string): void {
    this.pushNotice(Copy.fill(Copy.notice_stop_failed, detail), NoticeTone.ERROR);
  }

  onRetrying(delaySeconds: number, detail: string): void {
    const text = detail.length > 0
      ? Copy.fillN2(Copy.notice_interrupted_with, detail, delaySeconds)
      : Copy.fillN(Copy.notice_interrupted, delaySeconds);
    this.pushNotice(text, NoticeTone.RETRYING);
  }

  /**
   * Drop the pending-reconnect lines. The controller calls this whenever the wait
   * they describe stops being the current one — the link is demonstrated to work
   * again, the wait ends for good, or the ladder moves to its next rung — because
   * nothing else makes them stop being true, and history reloads keep every notice
   * on purpose. Left alone, a screen the connection has long since recovered shows
   * "reconnecting in 2 seconds" forever, and each retry attempt adds another.
   */
  retireRetrying(): void {
    const kept: UiMessage[] = [];
    for (const m of this.items) {
      if (m.kind === UiKind.NOTICE && m.tone === NoticeTone.RETRYING) {
        continue;
      }
      kept.push(m);
    }
    if (kept.length === this.items.length) {
      return;
    }
    this.items = kept;
    this.reindex();
    this.emit();
  }

  onGaveUp(): void {
    this.pushNotice(Copy.notice_reconnect_failed, NoticeTone.ERROR);
  }

  onPhase(phase: string): void {
    if (this.disposed) {
      return;
    }
    if (phase === RunPhase.STREAMING) {
      this.bumpLive();
    }
    this.phase = phase;
    if (phase === RunPhase.IDLE) {
      // finish() drains a queued send synchronously after this callback. Let that
      // submit claim the run before a history rebuild is allowed to start.
      Promise.resolve().then((): void => {
        this.resumeCatchUp();
      });
    }
    this.emit();
  }

  async resyncFromHistory(): Promise<boolean> {
    if (this.disposed) {
      return false;
    }
    this.lastPullSec = Math.floor(Date.now() / 1000);
    if (this.historyPull !== undefined) {
      return this.historyPull;
    }
    const ticket = ++this.historyTicket;
    const revision = this.liveRevision;
    const target = this.pendingFinishedAt;
    const pull = this.loadHistory(ticket, revision, target);
    this.historyPull = pull;
    const clear = (): void => {
      if (this.historyPull === pull) {
        this.historyPull = undefined;
      }
    };
    pull.then(clear, clear);
    return pull;
  }

  /** One network read. Only the still-current ticket and finish target may publish. */
  private async loadHistory(ticket: number, revision: number, target: string): Promise<boolean> {
    try {
      const h: ChatHistory = await this.api.history(this.ref.chatId);
      if (!this.isHistoryCurrent(ticket, revision, target)) {
        // A newer finish stamp may have arrived while this read was in flight. Its
        // legacy no-stamp fallback must never certify that newer target as covered.
        this.lastPullSec = 0;
        return false;
      }
      this.replaceFromHistory(h);
      this.commitCoveredHistory(h, target);
      return h.status === ChatStatus.RUNNING;
    } catch (e) {
      if (!this.isHistoryCurrent(ticket, revision, target)) {
        this.lastPullSec = 0;
        return false;
      }
      throw Failure.from(e);
    }
  }

  private isHistoryCurrent(ticket: number, revision: number, target: string): boolean {
    return !this.disposed && ticket === this.historyTicket && revision === this.liveRevision
      && target === this.pendingFinishedAt;
  }

  /** A send, stream frame or terminal verdict makes an older snapshot unsafe. */
  private bumpLive(): void {
    this.liveRevision += 1;
    this.invalidateHistory();
  }

  private invalidateHistory(): void {
    this.historyTicket += 1;
    this.historyPull = undefined;
  }

  // ---------- internals ----------

  /** Rebuild from the server, keeping queued sends so a retry cannot eat them. */
  private replaceFromHistory(h: ChatHistory): void {
    const rebuilt: UiMessage[] = [];
    const previous: Map<string, UiMessage> = new Map();
    for (const m of this.items) {
      previous.set(m.key, m);
    }
    for (const m of h.messages) {
      const ui = this.toUi(m);
      if (ui !== undefined) {
        this.restoreVisibleMedia(ui, previous.get(ui.key));
        rebuilt.push(ui);
      }
    }
    for (const m of this.items) {
      // Notices are the phone's own commentary and never come back from history,
      // so a rebuild that dropped them would silently erase "stopped" / "failed"
      // lines the user had just been told about. An undelivered send is kept for
      // the same reason: the server has no copy of it, so history cannot bring it
      // back either.
      if (m.kind === UiKind.QUEUED || m.kind === UiKind.NOTICE || m.undelivered
        || this.pendingBubbles.has(m.key)) {
        rebuilt.push(m);
      }
    }
    this.items = rebuilt;
    this.reindex();
    this.recountAssets();
    this.pruneMediaLeases();
    for (const m of this.items) {
      this.ensureVisibleMedia(m);
    }
    this.emit();
  }

  /** A row history removed must not keep a decoded image or video request alive. */
  private pruneMediaLeases(): void {
    for (const key of Array.from(this.imageLeases.keys())) {
      if (this.indexOf(key) < 0) {
        this.dropImageLease(key);
      }
    }
    for (const key of Array.from(this.videoLeases.keys())) {
      if (this.indexOf(key) < 0) {
        this.dropVideoLease(key);
      }
    }
    for (const key of Array.from(this.visibleImageKeys)) {
      if (this.indexOf(key) < 0) {
        this.visibleImageKeys.delete(key);
      }
    }
    for (const key of Array.from(this.visibleVideoKeys)) {
      if (this.indexOf(key) < 0) {
        this.visibleVideoKeys.delete(key);
      }
    }
  }

  /**
   * A LazyForEach subtree can be rebound to a new UiMessage without running its
   * appear callback again. Carry the visible media across a history rebuild, and
   * start a fresh request when the old decode was still in flight.
   */
  private restoreVisibleMedia(ui: UiMessage, old: UiMessage | undefined): void {
    if (old === undefined) {
      return;
    }
    const imageLease = this.imageLeases.get(ui.key);
    if (imageLease !== undefined) {
      const nextRef = ui.imageRef;
      old.imageTicket += 1;
      old.imageLoading = false;
      if (nextRef === imageLease.ref) {
        if (old.image !== undefined && !old.image.failed && !old.image.isEmpty()) {
          ui.image = old.image;
        } else {
          this.requestImage(ui);
        }
      } else {
        // The server's current reference wins, including an empty one. Keeping the
        // old ref here made a deleted attachment reappear after every reload.
        this.replaceImageRef(ui, nextRef);
      }
    }
    const videoLease = this.videoLeases.get(ui.key);
    if (videoLease !== undefined) {
      const nextRef = ui.videoRef;
      old.videoTicket += 1;
      old.videoLoading = false;
      if (nextRef === videoLease.ref) {
        if (old.video !== undefined && !old.video.failed && !old.video.isEmpty()) {
          ui.video = old.video;
        } else {
          this.requestVideo(ui);
        }
      } else {
        this.replaceVideoRef(ui, nextRef);
      }
    }
  }

  private toUi(src: ChatMessageModel): UiMessage | undefined {
    const m = new UiMessage();
    m.key = src.id;
    m.role = src.role === Role.USER ? Role.USER : Role.ASSISTANT;
    // The reply's landing time beats the turn's creation time: a turn with long
    // tool calls is created long before it answers, and the asset list reads as
    // "this arrived now". Legacy rows carry no finished_at.
    const meta = src.metadata;
    m.stamp = stampText(Parts.str(meta?.finished_at ?? meta?.timestamp));
    const type = src.type;
    if (ToolTypes.isTool(type)) {
      const data = Parts.firstData(src.content);
      m.kind = UiKind.TOOL;
      m.name = Parts.toolName(data, this.templates)
        + (ToolTypes.isOutput(type) ? this.templates.outputSuffix : '');
      m.text = Parts.clip(Parts.asText(ToolTypes.isOutput(type) ? data?.output : data?.arguments),
        this.templates.toolClipChars);
      // History keeps a sent file the same way the stream does — inside the tool's
      // output — so reopening a chat has to list those files too, or the transcript
      // the user watched fill up would lose its attachments on the way back.
      const media = ToolTypes.isOutput(type)
        ? Parts.toolMedia(src.content, this.templates) : undefined;
      const files = media === undefined ? [] : media.files;
      if (files.length > 0) {
        for (const f of files) {
          if (f.kind === ContentType.IMAGE) {
            m.imageRef = f.ref;
          } else if (f.kind === ContentType.VIDEO) {
            m.videoRef = f.ref;
          } else if (f.kind === ContentType.AUDIO) {
            m.audioRef = f.ref;
          } else {
            m.fileRef = f.ref;
            m.fileName = f.name;
          }
        }
        m.text = Parts.clip(Parts.str(media?.text), this.templates.toolClipChars);
      }
      return m;
    }
    if (type === MsgType.REASONING) {
      m.kind = UiKind.REASONING;
      m.text = Parts.displayText(src.content, this.templates);
    } else {
      m.kind = UiKind.TEXT;
      m.text = Parts.displayText(src.content, this.templates);
      m.imageRef = Parts.firstImage(src.content);
      m.videoRef = Parts.firstVideo(src.content);
      m.audioRef = Parts.firstAudio(src.content);
      const file = Parts.firstFile(src.content);
      if (file !== undefined) {
        m.fileRef = file.url;
        m.fileName = file.name;
      }
    }
    if (m.role === Role.USER) {
      this.applySentMedia(src, m);
    }
    if (m.text.length === 0 && m.imageRef.length === 0
      && m.videoRef.length === 0 && m.audioRef.length === 0
      && m.fileRef.length === 0 && m.fileName.length === 0) {
      return undefined;
    }
    return m;
  }

  /**
   * The echo shown the instant the message leaves, before the server answers.
   *
   * It is built from the same labelling, the same mime list and the same refs as
   * toUi(), which is what replaces it once history comes back: an echo that named a
   * take 'voice-1791121878906.m4a' would watch its own attachment turn into '[语音]'
   * a few seconds later, and a name that only ever existed on this phone is not
   * something the transcript can agree with. The mimes are read the way
   * ChatApi.buildParts reads them, because the type that server part got is the
   * type this bubble has to show — the stored name is the server's to choose.
   */
  private addUserBubble(text: string, uploads: UploadResult[], mimes: string[]): UiMessage {
    this.bumpLive();
    const m = new UiMessage();
    m.key = `local_${Date.now()}_${this.noticeSeq}`;
    this.noticeSeq += 1;
    m.role = Role.USER;
    m.kind = UiKind.TEXT;
    m.stamp = nowStamp();
    let labels = '';
    for (let i = 0; i < uploads.length; i++) {
      const up = uploads[i];
      const type = ContentType.forMime(i < mimes.length ? mimes[i] : '');
      labels += Parts.label(type, up.file_name, this.templates);
      if (type === ContentType.IMAGE && m.imageRef.length === 0) {
        m.imageRef = up.url;
      } else if (type === ContentType.VIDEO && m.videoRef.length === 0) {
        m.videoRef = up.url;
      } else if (type === ContentType.AUDIO && m.audioRef.length === 0) {
        m.audioRef = up.url;
      } else if (type === ContentType.FILE && m.fileRef.length === 0) {
        // The sent clip is addressable by its stored path, so the phone previews
        // and replays it exactly the way it plays one received from the PC.
        m.fileRef = up.url;
        m.fileName = up.file_name;
      }
    }
    m.text = `${text}${labels}`;
    this.push(m);
    return m;
  }

  /**
   * Keep what this phone just showed for an outgoing turn, so its own media can be
   * put back after a history reload.
   *
   * The server stores a turn's attachments for history only when that turn carried
   * a `file` part, so an uploaded image comes back as the model-facing sentence the
   * desktop built — on the desktop's own client too (docs/07 §8.1). The id written
   * into the message metadata is what ties a history row back to this record: the
   * history `id` is re-minted per request, so nothing else on the wire identifies
   * a turn this phone sent. Once the desktop starts echoing attachments the record
   * simply stops matching, and the phone shows the server's answer.
   *
   * Resolves to the id to stamp on the request.
   */
  private async rememberSentMedia(ctx: common.Context, bubble: UiMessage): Promise<string> {
    const rec = new SentMedia();
    rec.cid = `cm_${Date.now()}_${this.noticeSeq}`;
    rec.imageRef = bubble.imageRef;
    rec.videoRef = bubble.videoRef;
    rec.audioRef = bubble.audioRef;
    rec.fileRef = bubble.fileRef;
    rec.fileName = bubble.fileName;
    const pref = this.controller.pref;
    const previous = pref.sentMedia;
    const kept = pref.sentMedia.concat([rec]);
    pref.sentMedia = kept.length > MAX_SENT_MEDIA
      ? kept.slice(kept.length - MAX_SENT_MEDIA) : kept;
    try {
      await ChatPreferences.set(ctx, pref);
    } catch (e) {
      pref.sentMedia = previous;
      throw Failure.from(e);
    }
    return rec.cid;
  }

  /**
   * Paste the phone's own attachments back into a history row that arrived without
   * any. Only a row that carries this phone's id and has nothing of its own to show
   * qualifies, so a turn the server did render is never overwritten and a message
   * sent from the PC is never claimed.
   */
  private applySentMedia(src: ChatMessageModel, m: UiMessage): void {
    const cid = src.metadata?.metadata?.qwenpaw_client_message_id ?? '';
    if (cid.length === 0) {
      return;
    }
    if (m.imageRef.length > 0 || m.videoRef.length > 0 || m.audioRef.length > 0
      || m.fileRef.length > 0 || m.fileName.length > 0) {
      return;
    }
    for (const rec of this.controller.pref.sentMedia) {
      if (rec.cid !== cid) {
        continue;
      }
      m.imageRef = rec.imageRef;
      m.videoRef = rec.videoRef;
      m.audioRef = rec.audioRef;
      m.fileRef = rec.fileRef;
      m.fileName = rec.fileName;
      return;
    }
  }

  /** Called by a mounted bubble. Off-screen history never starts a media fetch. */
  setImageVisible(key: string, visible: boolean): void {
    if (this.disposed) {
      return;
    }
    const m = this.messageAt(key);
    if (m === undefined) {
      // A recycled bubble can report invisible after history already removed it.
      if (!visible) {
        this.visibleImageKeys.delete(key);
        this.dropImageLease(key);
      }
      return;
    }
    if (!visible) {
      this.visibleImageKeys.delete(key);
      this.dropImageLease(key);
      return;
    }
    // Remember visibility before checking the ref: a text-only streaming bubble can
    // gain an image later without another appear callback.
    this.visibleImageKeys.add(key);
    this.ensureImageMedia(m);
  }

  /** Video bytes use the same visibility rule; only images need a native lease. */
  setVideoVisible(key: string, visible: boolean): void {
    if (this.disposed) {
      return;
    }
    const m = this.messageAt(key);
    if (m === undefined) {
      if (!visible) {
        this.visibleVideoKeys.delete(key);
        this.dropVideoLease(key);
      }
      return;
    }
    if (!visible) {
      this.visibleVideoKeys.delete(key);
      this.dropVideoLease(key);
      return;
    }
    this.visibleVideoKeys.add(key);
    this.ensureVideoMedia(m);
  }

  /** Reconcile a visible row after history reload or a streamed media reference. */
  private ensureVisibleMedia(m: UiMessage): void {
    if (this.visibleImageKeys.has(m.key)) {
      this.ensureImageMedia(m);
    }
    if (this.visibleVideoKeys.has(m.key)) {
      this.ensureVideoMedia(m);
    }
  }

  private ensureImageMedia(m: UiMessage): void {
    if (m.imageRef.length === 0) {
      this.dropImageLease(m.key);
      return;
    }
    let lease = this.imageLeases.get(m.key);
    if (lease !== undefined && lease.ref !== m.imageRef) {
      this.replaceImageRef(m, m.imageRef);
      lease = this.imageLeases.get(m.key);
    }
    if (lease === undefined) {
      lease = new MediaLease();
      lease.ref = m.imageRef;
      lease.count = 1;
      this.imageLeases.set(m.key, lease);
      this.media.retain(lease.ref);
    }
    if (m.image === undefined && !m.imageLoading) {
      this.requestImage(m);
    }
  }

  private ensureVideoMedia(m: UiMessage): void {
    if (m.videoRef.length === 0) {
      this.dropVideoLease(m.key);
      return;
    }
    let lease = this.videoLeases.get(m.key);
    if (lease !== undefined && lease.ref !== m.videoRef) {
      this.replaceVideoRef(m, m.videoRef);
      lease = this.videoLeases.get(m.key);
    }
    if (lease === undefined) {
      lease = new MediaLease();
      lease.ref = m.videoRef;
      lease.count = 1;
      this.videoLeases.set(m.key, lease);
    }
    if (m.video === undefined && !m.videoLoading) {
      this.requestVideo(m);
    }
  }

  private dropImageLease(key: string): void {
    const lease = this.imageLeases.get(key);
    if (lease !== undefined) {
      this.media.release(lease.ref);
      this.imageLeases.delete(key);
    }
    const m = this.messageAt(key);
    if (m !== undefined && (m.image !== undefined || m.imageLoading)) {
      m.image = undefined;
      m.imageTicket += 1;
      m.imageLoading = false;
    }
  }

  private dropVideoLease(key: string): void {
    this.videoLeases.delete(key);
    const m = this.messageAt(key);
    if (m !== undefined && (m.video !== undefined || m.videoLoading)) {
      m.video = undefined;
      m.videoTicket += 1;
      m.videoLoading = false;
    }
  }

  private messageAt(key: string): UiMessage | undefined {
    const index = this.indexOf(key);
    return index < 0 ? undefined : this.items[index];
  }

  private replaceImageRef(m: UiMessage, ref: string): void {
    const lease = this.imageLeases.get(m.key);
    if (ref.length === 0) {
      this.dropImageLease(m.key);
      m.imageRef = '';
      return;
    }
    if (lease !== undefined && lease.ref !== ref) {
      this.media.release(lease.ref);
      lease.ref = ref;
      this.media.retain(ref);
    }
    m.imageRef = ref;
    m.image = undefined;
    m.imageTicket += 1;
    m.imageLoading = false;
    if (lease !== undefined && lease.count > 0) {
      this.requestImage(m);
    }
  }

  private replaceVideoRef(m: UiMessage, ref: string): void {
    const lease = this.videoLeases.get(m.key);
    if (ref.length === 0) {
      this.dropVideoLease(m.key);
      m.videoRef = '';
      return;
    }
    if (lease !== undefined) {
      lease.ref = ref;
    }
    m.videoRef = ref;
    m.video = undefined;
    m.videoTicket += 1;
    m.videoLoading = false;
    if (lease !== undefined && lease.count > 0) {
      this.requestVideo(m);
    }
  }

  /** Header-authenticated byte fetch -> PixelMap; never a token in a URL. */
  private requestImage(m: UiMessage): void {
    const ref = m.imageRef;
    const ticket = ++m.imageTicket;
    m.imageLoading = true;
    this.media.load(ref).then((value: MediaValue): void => {
      if (ticket !== m.imageTicket) {
        return;
      }
      m.imageLoading = false;
      if (!this.imageVisible(m.key, ref)) {
        return;
      }
      m.image = value;
      this.mediaRev += 1;
      this.emit();
    });
  }

  /** A Video component cannot carry the bearer header, so its bytes become a file. */
  private requestVideo(m: UiMessage): void {
    const ref = m.videoRef;
    const ticket = ++m.videoTicket;
    m.videoLoading = true;
    this.media.videoSource(ref).then((value: MediaValue): void => {
      if (ticket !== m.videoTicket) {
        return;
      }
      m.videoLoading = false;
      if (!this.videoVisible(m.key, ref)) {
        return;
      }
      m.video = value;
      this.mediaRev += 1;
      this.emit();
    });
  }

  private imageVisible(key: string, ref: string): boolean {
    const lease = this.imageLeases.get(key);
    return !this.disposed && lease !== undefined && lease.count > 0 && lease.ref === ref;
  }

  private videoVisible(key: string, ref: string): boolean {
    const lease = this.videoLeases.get(key);
    return !this.disposed && lease !== undefined && lease.count > 0 && lease.ref === ref;
  }

  private releaseMediaLeases(): void {
    for (const lease of this.imageLeases.values()) {
      this.media.release(lease.ref);
    }
    for (const lease of this.videoLeases.values()) {
      lease.count = 0;
    }
    this.imageLeases.clear();
    this.videoLeases.clear();
    for (const m of this.items) {
      m.image = undefined;
      m.video = undefined;
      m.imageTicket += 1;
      m.videoTicket += 1;
      m.imageLoading = false;
      m.videoLoading = false;
    }
  }

  private finishStreaming(): void {
    for (const m of this.items) {
      if (m.streaming) {
        m.streaming = false;
      }
    }
  }

  private indexOf(key: string): number {
    const index = this.keyIndex.get(key);
    return index === undefined ? -1 : index;
  }

  /** Bulk row replacements rebuild the key index and invalidate cached view rows. */
  private reindex(): void {
    this.keyIndex.clear();
    for (let i = 0; i < this.items.length; i++) {
      const key = this.items[i].key;
      if (!this.keyIndex.has(key)) {
        this.keyIndex.set(key, i);
      }
    }
    this.structureRev += 1;
  }

  /** Same distinct-reference rule as the asset panel, without touching files. */
  private recountAssets(): void {
    const seen: Set<string> = new Set();
    for (const m of this.items) {
      ChatStore.addAsset(seen, ContentType.IMAGE, m.imageRef);
      ChatStore.addAsset(seen, ContentType.VIDEO, m.videoRef);
      ChatStore.addAsset(seen, ContentType.AUDIO, m.audioRef);
      ChatStore.addAsset(seen, ContentType.FILE, m.fileRef);
    }
    this.assetCount = seen.size;
  }

  private static addAsset(seen: Set<string>, kind: string, ref: string): void {
    if (ref.length > 0 && !ref.startsWith('data:')) {
      seen.add(`${kind}_${ref}`);
    }
  }

  /** New array reference, or the page's @State would not see the change. */
  private push(msg: UiMessage): void {
    const copy = this.items.slice();
    const index = copy.length;
    copy.push(msg);
    this.items = copy;
    if (!this.keyIndex.has(msg.key)) {
      this.keyIndex.set(msg.key, index);
    }
    this.structureRev += 1;
    this.recountAssets();
  }

  private spliceAt(index: number): void {
    const copy = this.items.slice();
    copy.splice(index, 1);
    this.items = copy;
    this.reindex();
    this.recountAssets();
    this.emit();
  }

  private dropApproval(requestId: string): void {
    const kept: ApprovalInfo[] = [];
    for (const a of this.approvals) {
      if (a.request_id !== requestId) {
        kept.push(a);
      }
    }
    this.approvals = kept;
    this.emit();
  }

  private pushNotice(text: string, tone: string): void {
    if (this.disposed) {
      return;
    }
    const m = new UiMessage();
    m.key = `notice_${Date.now()}_${this.noticeSeq}`;
    this.noticeSeq += 1;
    m.kind = UiKind.NOTICE;
    m.role = Role.SYSTEM;
    m.text = text;
    m.tone = tone;
    this.push(m);
    this.emit();
  }
}
