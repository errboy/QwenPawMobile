/**
 * Chat, history and the streaming run endpoint, plus the window metadata writes
 * the home page's long-press menu makes. Endpoints are the console ones the web UI
 * uses, so a phone run and a PC run share the same ChatSpec and the same
 * 409-while-running semantics.
 */
import { ApiClient } from '../net/ApiClient';
import { SseHandler, SseSession } from '../net/SseSession';
import { Failure } from '../core/Failure';
import { AgentRequest, ChatHistory, ChatSpec, ChatUpdate, NewChatRequest, OutgoingMessage, OutgoingMeta, RequestPart, UploadResult } from '../model/Dtos';
import { ChatPreference } from '../model/ChatPrefs';
import { ApiPath, ContentType } from '../core/Wire';
import { Copy } from '../l10n/Copy';
import { expectList } from './Shape';

export class ChatApi {
  private readonly client: ApiClient;

  constructor(client: ApiClient) {
    this.client = client;
  }

  /**
   * GET /api/chats — the same window list the PC console shows.
   *
   * Archived windows come back on purpose (the server's default is `archived=omit
   * =all`): the home page buckets them into its own collapsed section, and one read
   * keeps the two sections agreeing with each other instead of a second timer.
   *
   * PawApp-owned windows are dropped the way the console's own chat surface drops
   * them — they are addressed by an app rather than typed into, so listing them as
   * phone windows would offer actions on a window the user did not open.
   */
  async list(): Promise<ChatSpec[]> {
    const raw = await this.client.get(`${ApiPath.CHATS}?include_app_owned=false`);
    return expectList<ChatSpec>(JSON.parse(raw), ApiPath.CHATS);
  }

  private static chatPath(chatId: string): string {
    return `${ApiPath.CHATS}/${encodeURIComponent(chatId)}`;
  }

  /**
   * PUT /api/chats/{id} — one field per call. See ChatUpdate: the server reads a
   * field as "change this" only when it is present in the body.
   */
  private async patch(chatId: string, body: ChatUpdate): Promise<ChatSpec> {
    const raw = await this.client.put(ChatApi.chatPath(chatId), JSON.stringify(body));
    return JSON.parse(raw) as ChatSpec;
  }

  rename(chatId: string, name: string): Promise<ChatSpec> {
    const body = new ChatUpdate();
    body.name = name;
    return this.patch(chatId, body);
  }

  setPinned(chatId: string, pinned: boolean): Promise<ChatSpec> {
    const body = new ChatUpdate();
    body.pinned = pinned;
    return this.patch(chatId, body);
  }

  /** POST /api/chats/{id}/archive — the server answers 409 while a run is live. */
  async archive(chatId: string): Promise<ChatSpec> {
    const raw = await this.client.post(`${ChatApi.chatPath(chatId)}/archive`);
    return JSON.parse(raw) as ChatSpec;
  }

  /** POST /api/chats/{id}/unarchive — idempotent, and never refused for a run. */
  async unarchive(chatId: string): Promise<ChatSpec> {
    const raw = await this.client.post(`${ChatApi.chatPath(chatId)}/unarchive`);
    return JSON.parse(raw) as ChatSpec;
  }

  /**
   * DELETE /api/chats/{id} — removes the window from the server's catalog, so it
   * goes on the PC too. The transcript itself is kept on the disk by the server;
   * what disappears is the window that names and addresses it.
   */
  async remove(chatId: string): Promise<void> {
    await this.client.del(ChatApi.chatPath(chatId));
  }

  /**
   * POST /chats — start a window from the phone. The server generates the chat
   * UUID; the client supplies only the session key, so approvals and runs stay
   * addressable exactly as they are for a window created on the PC.
   */
  async create(name: string, sessionId: string): Promise<ChatSpec> {
    const body = new NewChatRequest();
    body.session_id = sessionId;
    body.name = name;
    const raw = await this.client.post(ApiPath.CHATS, JSON.stringify(body));
    const parsed = JSON.parse(raw) as ChatSpec;
    if (parsed === undefined || parsed.id === undefined || parsed.id.length === 0) {
      throw Failure.parse(Copy.notice_chat_no_id);
    }
    return parsed;
  }

  async history(chatId: string): Promise<ChatHistory> {
    const raw = await this.client.get(ChatApi.chatPath(chatId));
    const parsed = JSON.parse(raw) as ChatHistory;
    if (parsed === undefined) {
      throw Failure.parse(Copy.notice_history_empty);
    }
    if (parsed.messages === undefined) {
      parsed.messages = [];
    }
    return parsed;
  }

  /** POST /api/console/chat/stop?chat_id=... — query parameter, no request body. */
  async stop(chatId: string): Promise<void> {
    await this.client.post(`${ApiPath.CONSOLE_CHAT_STOP}?chat_id=${encodeURIComponent(chatId)}`);
  }

  stream(bodyJson: string, handler: SseHandler): SseSession {
    return this.client.startStream(ApiPath.CONSOLE_CHAT, bodyJson, handler);
  }

  /**
   * Map uploaded attachments plus optional text onto content parts, in the same
   * shapes the web console sends: audio carries its path under `data`.
   */
  static buildParts(text: string, uploads: UploadResult[], mimes: string[]): RequestPart[] {
    const parts: RequestPart[] = [];
    if (text.length > 0) {
      const t = new RequestPart();
      t.type = ContentType.TEXT;
      t.text = text;
      parts.push(t);
    }
    for (let i = 0; i < uploads.length; i++) {
      const upload = uploads[i];
      const mime = i < mimes.length ? mimes[i] : '';
      const part = new RequestPart();
      const type = ContentType.forMime(mime);
      part.type = type;
      if (type === ContentType.IMAGE) {
        part.image_url = upload.url;
      } else if (type === ContentType.VIDEO) {
        part.video_url = upload.url;
      } else if (type === ContentType.AUDIO) {
        part.data = upload.url;
      } else {
        part.file_url = upload.url;
        part.file_name = upload.file_name;
      }
      parts.push(part);
    }
    return parts;
  }

  /**
   * `pref` rides along as pass-through body fields: leaving both unset is what
   * "follow the desktop's own default" means on the wire, because the server only
   * reads them when they are present.
   *
   * `cid` is stamped on the message metadata, which the server stores for a user
   * turn and echoes back in history. It is sent only for a turn that carried an
   * attachment, so a plain message stays byte-for-byte what it was.
   */
  static bodyOf(sessionId: string, parts: RequestPart[], userId: string | undefined,
    pref?: ChatPreference, cid?: string): string {
    const message = new OutgoingMessage();
    message.role = 'user';
    message.content = parts;
    if (cid !== undefined && cid.length > 0) {
      const meta = new OutgoingMeta();
      meta.qwenpaw_client_message_id = cid;
      message.metadata = meta;
    }
    const body = new AgentRequest();
    body.input = [message];
    body.session_id = sessionId;
    if (userId !== undefined && userId.length > 0) {
      body.user_id = userId;
    }
    if (pref !== undefined) {
      // An unknown stored level sends nothing, which is the server's own AUTO.
      body.request_context = pref.approvalOverride();
      body.model_slot_override = pref.modelOverride();
    }
    return JSON.stringify(body);
  }

  /** reconnect=true attaches to a run started elsewhere and replays its buffer. */
  static reconnectBody(sessionId: string, userId: string | undefined): string {
    const body = new AgentRequest();
    body.session_id = sessionId;
    body.reconnect = true;
    body.input = [];
    if (userId !== undefined && userId.length > 0) {
      body.user_id = userId;
    }
    return JSON.stringify(body);
  }
}
