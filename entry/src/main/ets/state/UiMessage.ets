/**
 * The one bubble type the chat UI renders.
 *
 * It is @Observed on purpose: a streaming token mutates `text` in place, so the
 * bubble redraws without the store replacing the whole array. Array membership
 * changes are the store's job and arrive as a new array reference.
 */
import { BubbleKind } from '../stream/StreamReducer';
import { MediaValue } from '../media/MediaLoader';
import { Role } from '../core/Wire';

export class UiKind {
  static readonly TEXT: string = BubbleKind.TEXT;
  static readonly REASONING: string = BubbleKind.REASONING;
  static readonly TOOL: string = BubbleKind.TOOL;
  /** Centered line for a server verdict, a retry notice or a rate limit. */
  static readonly NOTICE: string = 'notice';
  /** A user message waiting behind a live run; tapping it recalls the send. */
  static readonly QUEUED: string = 'queued';
}

export class NoticeTone {
  static readonly ERROR: string = 'error';
  static readonly MUTED: string = 'muted';
  /**
   * A countdown, not a fact: it says the phone will try again in N seconds.
   * Once the link is back — or the run turns out to be over — the sentence is
   * false, so this tone is what the store retires. ERROR/MUTED stay forever,
   * because "you stopped it" and "generation failed" remain true.
   */
  static readonly RETRYING: string = 'retrying';
}

@Observed
export class UiMessage {
  key: string = '';
  kind: string = UiKind.TEXT;
  role: string = Role.ASSISTANT;
  /** Tool name for a tool card; empty otherwise. */
  name: string = '';
  text: string = '';
  streaming: boolean = false;
  /** Notice colouring: a server verdict reads louder than a status line. */
  tone: string = NoticeTone.ERROR;
  /** Raw reference as it arrived: stored path, data: URI or URL. */
  imageRef: string = '';
  /** Resolved through MediaLoader; undefined until it lands. */
  image?: MediaValue;
  imageLoading: boolean = false;
  /** Invalidates a decode that finishes after the bubble hides or its ref changes. */
  imageTicket: number = 0;
  videoRef: string = '';
  /** Resolved to a sandbox file:// URI (or a direct URL) once the bytes land. */
  video?: MediaValue;
  videoLoading: boolean = false;
  videoTicket: number = 0;
  audioRef: string = '';
  /** This clip holds the speaker. Only one bubble can, app-wide. */
  audioPlaying: boolean = false;
  fileRef: string = '';
  fileName: string = '';
  /** Set while a document's bytes are fetched so another app can open them. */
  fileBusy: boolean = false;
  /** When this turn happened, as a list shows it ('10-06 21:30'); '' if unknown. */
  stamp: string = '';
  /** This outgoing message never reached the server; see Copy.chat_undelivered. */
  undelivered: boolean = false;
}
