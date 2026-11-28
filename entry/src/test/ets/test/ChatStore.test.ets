import { describe, expect, it } from '@ohos/hypium';
import { ApprovalApi } from '../../../main/ets/api/ApprovalApi';
import { ChatApi } from '../../../main/ets/api/ChatApi';
import { UploadApi } from '../../../main/ets/api/UploadApi';
import { ApiClient } from '../../../main/ets/net/ApiClient';
import { RequestSpec, ResponseShape, StreamHandle, StreamSink, Transport } from '../../../main/ets/net/Transport';
import { AudioPlayer } from '../../../main/ets/media/AudioPlayer';
import { MediaLoader, MediaValue } from '../../../main/ets/media/MediaLoader';
import { Attachment } from '../../../main/ets/model/Attachment';
import { ApprovalActionResponse, ApprovalInfo, ChatRef, ChatSpec, UploadResult } from '../../../main/ets/model/Dtos';
import { ChatStore } from '../../../main/ets/state/ChatStore';
import { UiKind, UiMessage } from '../../../main/ets/state/UiMessage';
import { StoreHub } from '../../../main/ets/state/StoreHub';
import { PollSnapshot } from '../../../main/ets/polling/GlobalPoller';
import { Upsert } from '../../../main/ets/stream/StreamReducer';

class PendingResponse {
  readonly promise: Promise<ResponseShape>;
  private solve: (value: ResponseShape) => void = (_value: ResponseShape): void => {};

  constructor() {
    this.promise = new Promise<ResponseShape>((resolve: (value: ResponseShape) => void): void => {
      this.solve = resolve;
    });
  }

  answer(body: string): void {
    const response = new ResponseShape();
    response.status = 200;
    response.body = body;
    this.solve(response);
  }

  answerError(status: number): void {
    const response = new ResponseShape();
    response.status = status;
    response.body = '{"detail":"history failed"}';
    this.solve(response);
  }
}

class NoopStream implements StreamHandle {
  cancel(): void {}
}

class HistoryTransport implements Transport {
  readonly pending: PendingResponse[] = [];
  readonly streamSpecs: RequestSpec[] = [];

  send(_spec: RequestSpec): Promise<ResponseShape> {
    const request = new PendingResponse();
    this.pending.push(request);
    return request.promise;
  }

  stream(spec: RequestSpec, _sink: StreamSink): StreamHandle {
    this.streamSpecs.push(spec);
    return new NoopStream();
  }
}

function history(id: string, text: string, status: string = 'idle', finishedAt: string = ''): string {
  const meta = finishedAt.length > 0 ? `,"metadata":{"finished_at":"${finishedAt}"}` : '';
  return `{"status":"${status}","messages":[{"id":"${id}","type":"message",` +
    `"role":"assistant"${meta},"content":[{"type":"text","text":"${text}"}]}]}`;
}

function mediaHistory(image: string = '', video: string = ''): string {
  const parts: string[] = [];
  if (image.length > 0) {
    parts.push(`{"type":"image","image_url":"${image}"}`);
  }
  if (video.length > 0) {
    parts.push(`{"type":"video","video_url":"${video}"}`);
  }
  if (parts.length === 0) {
    parts.push('{"type":"text","text":"server"}');
  }
  return `{"status":"idle","messages":[{"id":"media","type":"message",` +
    `"role":"assistant","content":[${parts.join(',')}]}]}`;
}

class PendingUpload {
  readonly promise: Promise<UploadResult[]>;
  private solve: (value: UploadResult[]) => void = (_value: UploadResult[]): void => {};
  private reject: (error: Error) => void = (_error: Error): void => {};

  constructor() {
    this.promise = new Promise<UploadResult[]>((resolve: (value: UploadResult[]) => void,
      reject: (error: Error) => void): void => {
      this.solve = resolve;
      this.reject = reject;
    });
  }

  answer(url: string): void {
    const result = new UploadResult();
    result.url = url;
    result.file_name = 'photo.png';
    this.solve([result]);
  }

  fail(): void {
    this.reject(new Error('upload failed'));
  }
}

class FakeUpload extends UploadApi {
  readonly pending = new PendingUpload();

  constructor(client: ApiClient) {
    super(client);
  }

  override uploadAll(_files: Attachment[]): Promise<UploadResult[]> {
    return this.pending.promise;
  }
}

class QueuedUpload extends UploadApi {
  readonly waiting: PendingUpload[] = [];

  constructor(client: ApiClient) {
    super(client);
  }

  override uploadAll(_files: Attachment[]): Promise<UploadResult[]> {
    const pending = new PendingUpload();
    this.waiting.push(pending);
    return pending.promise;
  }
}

class FakeMedia extends MediaLoader {
  loads: number = 0;
  retains: number = 0;
  releases: number = 0;

  constructor(client: ApiClient) {
    super(client);
  }

  override load(ref: string): Promise<MediaValue> {
    this.loads += 1;
    return Promise.resolve(MediaValue.ofUrl(ref));
  }

  override videoSource(ref: string): Promise<MediaValue> {
    this.loads += 1;
    return Promise.resolve(MediaValue.ofUrl(ref));
  }

  override retain(ref: string): void {
    if (ref.length > 0) {
      this.retains += 1;
    }
  }

  override release(ref: string): void {
    if (ref.length > 0) {
      this.releases += 1;
    }
  }
}

class FakeAudio extends AudioPlayer {
  currentKey: string = '';
  plays: number = 0;
  stops: number = 0;

  override current(): string {
    return this.currentKey;
  }

  override async play(key: string, _source: string, _onEnd: (key: string) => void,
    _onFail: (message: string) => void): Promise<void> {
    this.plays += 1;
    this.currentKey = key;
  }

  override stop(): void {
    this.stops += 1;
    this.currentKey = '';
  }
}

class PendingAudioSource extends MediaLoader {
  readonly waiting: Array<(source: string) => void> = [];

  constructor(client: ApiClient) {
    super(client);
  }

  override audioSource(_ref: string): Promise<string> {
    return new Promise<string>((resolve: (source: string) => void): void => {
      this.waiting.push(resolve);
    });
  }

  answer(index: number, source: string): void {
    this.waiting[index](source);
  }
}

class PendingApproval {
  readonly promise: Promise<ApprovalActionResponse>;
  private solve: (value: ApprovalActionResponse) => void = (_value: ApprovalActionResponse): void => {};

  constructor() {
    this.promise = new Promise<ApprovalActionResponse>((resolve: (value: ApprovalActionResponse) => void): void => {
      this.solve = resolve;
    });
  }

  answer(): void {
    const response = new ApprovalActionResponse();
    response.message = 'ok';
    this.solve(response);
  }
}

class FakeApproval extends ApprovalApi {
  readonly waiting: PendingApproval[] = [];

  constructor(client: ApiClient) {
    super(client);
  }

  override approve(_approval: ApprovalInfo, _userId: string | undefined): Promise<ApprovalActionResponse> {
    const pending = new PendingApproval();
    this.waiting.push(pending);
    return pending.promise;
  }

  override deny(_approval: ApprovalInfo, _reason: string,
    _userId: string | undefined): Promise<ApprovalActionResponse> {
    const pending = new PendingApproval();
    this.waiting.push(pending);
    return pending.promise;
  }
}

class Fixture {
  readonly store: ChatStore;
  readonly transport: HistoryTransport;

  constructor(store: ChatStore, transport: HistoryTransport) {
    this.store = store;
    this.transport = transport;
  }
}

function fixture(media?: MediaLoader, upload?: UploadApi, audio?: AudioPlayer,
  approval?: ApprovalApi): Fixture {
  const transport = new HistoryTransport();
  const client = new ApiClient(transport);
  client.serverUrl = 'http://127.0.0.1:61700';
  const ref = new ChatRef();
  ref.chatId = 'chat-1';
  ref.sessionId = 'session-1';
  ref.userId = 'user-1';
  const store = new ChatStore(ref, new ChatApi(client),
    upload === undefined ? new UploadApi(client) : upload,
    approval === undefined ? new ApprovalApi(client) : approval,
    media === undefined ? new MediaLoader(client) : media,
    audio === undefined ? new AudioPlayer() : audio);
  return new Fixture(store, transport);
}

async function settle(): Promise<void> {
  // History, the single-flight clear and catch-up continuation are separate jobs.
  for (let i = 0; i < 6; i++) {
    await Promise.resolve();
  }
}

async function bootstrap(f: Fixture, text: string = 'answer', finishedAt: string = ''): Promise<void> {
  const boot = f.store.bootstrap();
  f.transport.pending[0].answer(history('server', text, 'idle', finishedAt));
  await boot;
}

function live(key: string, text: string): Upsert {
  const upsert = new Upsert();
  upsert.key = key;
  upsert.text = text;
  upsert.streaming = true;
  return upsert;
}

function fileUpsert(key: string, ref: string): Upsert {
  const upsert = live(key, key);
  upsert.fileUrl = ref;
  upsert.fileName = ref;
  return upsert;
}

function mediaUpsert(key: string): Upsert {
  const upsert = live(key, key);
  upsert.imageUrl = 'https://example.invalid/image.png';
  upsert.videoUrl = 'https://example.invalid/clip.mp4';
  return upsert;
}

function audioUpsert(key: string): Upsert {
  const upsert = live(key, key);
  upsert.audioUrl = `https://example.invalid/${key}.mp3`;
  return upsert;
}

function approval(id: string = 'approval-1'): ApprovalInfo {
  const value = new ApprovalInfo();
  value.request_id = id;
  value.session_id = 'session-1';
  value.root_session_id = 'session-1';
  value.tool_name = 'shell';
  value.tool_display_name = 'Shell';
  return value;
}

export function chatStoreSuite(): void {
  describe('ChatStore history', () => {
    it('shares one history request between bootstrap and resync', 0, async (): Promise<void> => {
      const f = fixture();
      const boot = f.store.bootstrap();
      const resync = f.store.resyncFromHistory();
      expect(f.transport.pending.length).assertEqual(1);
      f.transport.pending[0].answer(history('server', 'answer'));
      await boot;
      await resync;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].text).assertEqual('answer');
      f.store.dispose();
    });

    it('drops a history reply when a live update started after it', 0, async (): Promise<void> => {
      const f = fixture();
      const boot = f.store.bootstrap();
      f.store.applyUpsert(live('live', 'still here'));
      f.transport.pending[0].answer(history('old', 'old snapshot'));
      await boot;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('live');
      expect(f.store.items[0].text).assertEqual('still here');
      f.store.dispose();
    });

    it('keeps newer history when an older reply lands last', 0, async (): Promise<void> => {
      const f = fixture();
      const older = f.store.resyncFromHistory();
      f.store.applyUpsert(live('live', 'interrupt'));
      const newer = f.store.resyncFromHistory();
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answer(history('new', 'new snapshot'));
      await newer;
      f.transport.pending[0].answer(history('old', 'old snapshot'));
      await older;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('new');
      expect(f.store.items[0].text).assertEqual('new snapshot');
      f.store.dispose();
    });

    it('suppresses an invalidated request error', 0, async (): Promise<void> => {
      const f = fixture();
      const boot = f.store.bootstrap();
      f.store.applyUpsert(live('live', 'still here'));
      f.transport.pending[0].answerError(502);
      await boot;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('live');
      f.store.dispose();
    });

    it('ignores history after the store is disposed', 0, async (): Promise<void> => {
      const f = fixture();
      const boot = f.store.bootstrap();
      f.store.dispose();
      f.transport.pending[0].answer(history('late', 'must not appear'));
      await boot;
      expect(f.store.items.length).assertEqual(0);
    });
  });

  describe('ChatStore structure', () => {
    it('keeps the key index valid after removal and re-addition', 0, () => {
      const f = fixture();
      f.store.applyUpsert(live('a', 'first'));
      const addedRev = f.store.structureRev;
      f.store.applyUpsert(live('a', 'updated'));
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].text).assertEqual('updated');
      expect(f.store.structureRev).assertEqual(addedRev);

      f.store.forgetBubble('a');
      expect(f.store.items.length).assertEqual(0);
      expect(f.store.structureRev).assertEqual(addedRev + 1);
      f.store.applyUpsert(live('a', 'again'));
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].text).assertEqual('again');
      f.store.dispose();
    });

    it('counts distinct usable file references only when they change', 0, () => {
      const f = fixture();
      f.store.applyUpsert(fileUpsert('a', 'shared.txt'));
      f.store.applyUpsert(fileUpsert('b', 'shared.txt'));
      f.store.applyUpsert(fileUpsert('c', 'data:text/plain,inline'));
      expect(f.store.assetCount).assertEqual(1);
      const countedRev = f.store.structureRev;

      f.store.applyUpsert(fileUpsert('a', 'other.txt'));
      expect(f.store.assetCount).assertEqual(2);
      expect(f.store.structureRev).assertEqual(countedRev + 1);
      f.store.forgetBubble('a');
      expect(f.store.assetCount).assertEqual(1);
      f.store.dispose();
    });
  });

  describe('ChatStore lifecycle', () => {
    it('fetches image and video only while their bubble is visible', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new FakeMedia(client);
      const f = fixture(media);
      f.store.applyUpsert(mediaUpsert('media'));
      expect(media.loads).assertEqual(0);

      f.store.setImageVisible('media', true);
      await settle();
      expect(media.loads).assertEqual(1);
      expect(f.store.items[0].image?.url).assertEqual('https://example.invalid/image.png');
      f.store.setVideoVisible('media', true);
      await settle();
      expect(media.loads).assertEqual(2);
      expect(f.store.items[0].video?.url).assertEqual('https://example.invalid/clip.mp4');

      f.store.setImageVisible('media', false);
      expect(f.store.items[0].image === undefined).assertTrue();
      expect(media.releases).assertEqual(1);
      f.store.dispose();
      expect(media.releases).assertEqual(1);
    });

    it('reads an audio path from real history data string', 0, async (): Promise<void> => {
      const f = fixture();
      const boot = f.store.bootstrap();
      f.transport.pending[0].answer('{"status":"idle","messages":[{"id":"audio","type":"message",' +
        '"role":"user","content":[{"type":"text","text":"sample"},' +
        '{"type":"audio","data":"D:/Demo/media/sample.wav","format":"wav"}]}]}');
      await boot;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].audioRef).assertEqual('D:/Demo/media/sample.wav');
      f.store.dispose();
    });

    it('loads media added later to a visible row and ignores duplicate visibility', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new FakeMedia(client);
      const f = fixture(media);
      f.store.applyUpsert(live('media', 'waiting'));
      f.store.setImageVisible('media', true);
      f.store.setVideoVisible('media', true);
      expect(media.loads).assertEqual(0);
      expect(media.retains).assertEqual(0);

      f.store.applyUpsert(mediaUpsert('media'));
      await settle();
      expect(media.loads).assertEqual(2);
      expect(media.retains).assertEqual(1);
      f.store.setImageVisible('media', true);
      f.store.setVideoVisible('media', true);
      await settle();
      expect(media.loads).assertEqual(2);
      expect(media.retains).assertEqual(1);
      f.store.dispose();
      expect(media.releases).assertEqual(1);
    });

    it('does not mutate an empty image when visibility callbacks repeat', 0, () => {
      const f = fixture();
      f.store.applyUpsert(live('media', 'waiting'));
      f.store.setImageVisible('media', true);
      const item = f.store.items[0];
      const imageTicket = item.imageTicket;

      f.store.setImageVisible('media', false);
      f.store.setImageVisible('media', false);
      expect(item.imageTicket).assertEqual(imageTicket);
      expect(item.imageLoading).assertFalse();
      f.store.dispose();
    });

    it('does not mutate an empty video when visibility callbacks repeat', 0, () => {
      const f = fixture();
      f.store.applyUpsert(live('media', 'waiting'));
      f.store.setVideoVisible('media', true);
      const item = f.store.items[0];
      const videoTicket = item.videoTicket;

      f.store.setVideoVisible('media', false);
      f.store.setVideoVisible('media', false);
      expect(item.videoTicket).assertEqual(videoTicket);
      expect(item.videoLoading).assertFalse();
      f.store.dispose();
    });

    it('releases a visible image when history removes its row', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new FakeMedia(client);
      const f = fixture(media);
      const boot = f.store.bootstrap();
      f.transport.pending[0].answer(mediaHistory('image.png', 'clip.mp4'));
      await boot;
      f.store.setImageVisible('media', true);
      f.store.setVideoVisible('media', true);
      await settle();
      expect(media.retains).assertEqual(1);
      expect(media.loads).assertEqual(2);

      const reload = f.store.resyncFromHistory();
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answer('{"status":"idle","messages":[]}');
      await reload;
      // A recycled LazyForEach child can report invisible after the row is gone.
      f.store.setImageVisible('media', false);
      f.store.setVideoVisible('media', false);
      expect(f.store.items.length).assertEqual(0);
      expect(f.store.assetCount).assertEqual(0);
      expect(media.releases).assertEqual(1);
      f.store.dispose();
      expect(media.releases).assertEqual(1);
    });

    it('does not revive an old media reference when the same history key becomes text', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new FakeMedia(client);
      const f = fixture(media);
      const boot = f.store.bootstrap();
      f.transport.pending[0].answer(mediaHistory('image.png', 'clip.mp4'));
      await boot;
      f.store.setImageVisible('media', true);
      f.store.setVideoVisible('media', true);
      await settle();
      expect(media.loads).assertEqual(2);

      const reload = f.store.resyncFromHistory();
      f.transport.pending[1].answer(mediaHistory());
      await reload;
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].imageRef).assertEqual('');
      expect(f.store.items[0].videoRef).assertEqual('');
      expect(f.store.items[0].image === undefined).assertTrue();
      expect(f.store.items[0].video === undefined).assertTrue();
      expect(media.releases).assertEqual(1);
      f.store.setImageVisible('media', true);
      f.store.setVideoVisible('media', true);
      await settle();
      expect(media.loads).assertEqual(2);
      f.store.dispose();
    });

    it('keeps the store protected while upload is pending and submits after it', 0, async (): Promise<void> => {
      const upload = new FakeUpload(new ApiClient(new HistoryTransport()));
      const f = fixture(undefined, upload);
      const boot = f.store.bootstrap();
      f.transport.pending[0].answer(history('server', 'answer'));
      await boot;
      expect(f.store.canEvict()).assertTrue();
      const attachment = new Attachment();
      attachment.mime = 'image/png';
      attachment.uri = 'file://media/photo.png';
      const sending = f.store.send(undefined, '', [attachment]);
      expect(f.store.uploading).assertTrue();
      expect(f.store.canEvict()).assertFalse();
      expect(f.transport.pending.length).assertEqual(1);
      expect(f.transport.streamSpecs.length).assertEqual(0);

      upload.pending.answer('https://example.invalid/photo.png');
      await sending;
      expect(f.store.uploading).assertFalse();
      // The upload produced a local echo and the controller opened one SSE POST.
      expect(f.transport.pending.length).assertEqual(1);
      expect(f.transport.streamSpecs.length).assertEqual(1);
      expect(f.transport.streamSpecs[0].method).assertEqual('POST');
      expect(f.transport.streamSpecs[0].url).assertEqual('http://127.0.0.1:61700/api/console/chat');
      expect((f.transport.streamSpecs[0].bodyText ?? '').includes('https://example.invalid/photo.png')).assertTrue();
      expect(f.store.items.length).assertEqual(2);
      expect(f.store.items[1].imageRef).assertEqual('https://example.invalid/photo.png');
      f.store.dispose();
    });

    it('keeps the store protected until every overlapping upload finishes', 0, async (): Promise<void> => {
      const upload = new QueuedUpload(new ApiClient(new HistoryTransport()));
      const f = fixture(undefined, upload);
      await bootstrap(f);
      const attachment = new Attachment();
      attachment.mime = 'audio/mpeg';
      attachment.uri = 'file://sandbox/voice.m4a';
      const first = f.store.send(undefined, '', [attachment]);
      const second = f.store.send(undefined, '', [attachment]);
      expect(upload.waiting.length).assertEqual(2);
      expect(f.store.canEvict()).assertFalse();

      upload.waiting[0].fail();
      await first;
      expect(f.store.uploading).assertTrue();
      expect(f.transport.streamSpecs.length).assertEqual(0);
      // The failed send left the controller idle. Only the second upload blocks eviction.
      expect(f.store.canEvict()).assertFalse();

      upload.waiting[1].answer('https://example.invalid/second.m4a');
      await second;
      expect(f.store.uploading).assertFalse();
      expect(f.transport.streamSpecs.length).assertEqual(1);
      f.store.dispose();
    });

    it('does not submit an upload that finishes after dispose', 0, async (): Promise<void> => {
      const upload = new FakeUpload(new ApiClient(new HistoryTransport()));
      const f = fixture(undefined, upload);
      const boot = f.store.bootstrap();
      f.transport.pending[0].answer(history('server', 'answer'));
      await boot;
      const attachment = new Attachment();
      attachment.mime = 'image/png';
      attachment.uri = 'file://media/photo.png';
      const sending = f.store.send(undefined, '', [attachment]);
      expect(f.store.canEvict()).assertFalse();
      f.store.dispose();
      upload.pending.answer('https://example.invalid/photo.png');
      await sending;
      expect(f.transport.pending.length).assertEqual(1);
      expect(f.transport.streamSpecs.length).assertEqual(0);
      expect(f.store.items.length).assertEqual(0);
    });

    it('evicts only a detached idle store and dispose clears its transcript', 0, async (): Promise<void> => {
      const f = fixture();
      // A store that has never loaded history still owns unknown user work.
      expect(f.store.canEvict()).assertFalse();
      const view = (): void => {};
      f.store.attachView(view);
      expect(f.store.canEvict()).assertFalse();

      const boot = f.store.bootstrap();
      expect(f.store.canEvict()).assertFalse();
      f.transport.pending[0].answer(history('server', 'answer'));
      await boot;
      expect(f.store.items.length).assertEqual(1);
      f.store.detachView(view);
      expect(f.store.canEvict()).assertTrue();
      f.store.dispose();
      expect(f.store.items.length).assertEqual(0);
      expect(f.store.assetCount).assertEqual(0);
    });

    it('replays a hidden idle snapshot and catches up on page return', 0, async (): Promise<void> => {
      const f = fixture();
      await bootstrap(f);
      const snapshot = new PollSnapshot();
      const chat = new ChatSpec();
      chat.id = 'chat-1';
      chat.status = 'idle';
      chat.last_finished_at = '2026-01-01T00:00:00Z';
      snapshot.chats = [chat];
      f.store.onPoll(snapshot);
      expect(f.transport.pending.length).assertEqual(1);

      const view = (): void => {};
      f.store.attachView(view);
      // attachView replays the saved snapshot; an equal poll would be deduplicated.
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answer(history('server', 'answer',
        'idle', '2026-01-01T00:00:00Z'));
      await settle();
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('server');
      f.store.detachView(view);
      f.store.dispose();
    });
  });

  describe('ChatStore catch-up', () => {
    it('keeps a failed finish stamp pending and retries on a forced resume', 0, async (): Promise<void> => {
      const f = fixture();
      await bootstrap(f);
      const view = (): void => {};
      f.store.attachView(view);
      const snapshot = new PollSnapshot();
      const chat = new ChatSpec();
      chat.id = 'chat-1';
      chat.status = 'idle';
      chat.last_finished_at = '2026-01-01T00:01:00Z';
      snapshot.chats = [chat];
      f.store.onPoll(snapshot);
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answerError(502);
      await settle();
      expect(f.store.items.length).assertEqual(1);

      f.store.resumeCatchUp(true);
      expect(f.transport.pending.length).assertEqual(3);
      f.transport.pending[2].answer(history('server', 'answer',
        'idle', '2026-01-01T00:01:00Z'));
      await settle();
      expect(f.store.items.length).assertEqual(1);
      // Once covered, the same poll must not start another history request.
      f.store.onPoll(snapshot);
      expect(f.transport.pending.length).assertEqual(3);
      f.store.detachView(view);
      f.store.dispose();
    });

    it('does not let an older unstamped request cover a newer target', 0, async (): Promise<void> => {
      const f = fixture();
      await bootstrap(f);
      const view = (): void => {};
      f.store.attachView(view);
      const first = new PollSnapshot();
      const oldChat = new ChatSpec();
      oldChat.id = 'chat-1';
      oldChat.status = 'idle';
      oldChat.last_finished_at = '2026-01-01T00:03:00Z';
      first.chats = [oldChat];
      f.store.onPoll(first);
      expect(f.transport.pending.length).assertEqual(2);

      const second = new PollSnapshot();
      const newChat = new ChatSpec();
      newChat.id = 'chat-1';
      newChat.status = 'idle';
      newChat.last_finished_at = '2026-01-01T00:04:00Z';
      second.chats = [newChat];
      f.store.onPoll(second);
      // The newer target stays pending behind the in-flight older read.
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answer(history('stale', 'old snapshot'));
      await settle();
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('server');

      f.store.resumeCatchUp(true);
      expect(f.transport.pending.length).assertEqual(3);
      f.transport.pending[2].answer(history('new', 'new snapshot',
        'idle', '2026-01-01T00:04:00Z'));
      await settle();
      expect(f.store.items[0].key).assertEqual('new');
      f.store.detachView(view);
      f.store.dispose();
    });

    it('does not mark a target covered when every history stamp is older', 0, async (): Promise<void> => {
      const f = fixture();
      await bootstrap(f);
      const view = (): void => {};
      f.store.attachView(view);
      const snapshot = new PollSnapshot();
      const chat = new ChatSpec();
      chat.id = 'chat-1';
      chat.status = 'idle';
      chat.last_finished_at = '2026-01-01T00:02:00Z';
      snapshot.chats = [chat];
      f.store.onPoll(snapshot);
      expect(f.transport.pending.length).assertEqual(2);
      f.transport.pending[1].answer(history('old', 'old answer',
        'idle', '2026-01-01T00:01:00Z'));
      await settle();
      expect(f.store.items[0].key).assertEqual('old');

      f.store.resumeCatchUp(true);
      expect(f.transport.pending.length).assertEqual(3);
      f.transport.pending[2].answer(history('new', 'new answer',
        'idle', '2026-01-01T00:02:00Z'));
      await settle();
      expect(f.store.items.length).assertEqual(1);
      expect(f.store.items[0].key).assertEqual('new');
      f.store.onPoll(snapshot);
      expect(f.transport.pending.length).assertEqual(3);
      f.store.detachView(view);
      f.store.dispose();
    });
  });

  describe('ChatStore late callbacks', () => {
    it('does not play an old audio source after a newer play or stop', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new PendingAudioSource(client);
      const audio = new FakeAudio();
      const f = fixture(media, undefined, audio);
      f.store.applyUpsert(audioUpsert('one'));
      f.store.applyUpsert(audioUpsert('two'));
      const first = f.store.playAudio(f.store.items[0]);
      const second = f.store.playAudio(f.store.items[1]);
      media.answer(1, 'file://two.mp3');
      await second;
      expect(audio.plays).assertEqual(1);
      expect(audio.current()).assertEqual('two');
      media.answer(0, 'file://one.mp3');
      await first;
      expect(audio.plays).assertEqual(1);
      expect(audio.current()).assertEqual('two');

      const stopped = f.store.playAudio(f.store.items[0]);
      f.store.stopAudio();
      media.answer(2, 'file://one.mp3');
      await stopped;
      expect(audio.plays).assertEqual(1);
      f.store.dispose();
    });

    it('does not replay a disposed store audio request', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const media = new PendingAudioSource(client);
      const audio = new FakeAudio();
      const f = fixture(media, undefined, audio);
      f.store.applyUpsert(audioUpsert('one'));
      const playing = f.store.playAudio(f.store.items[0]);
      f.store.dispose();
      media.answer(0, 'file://one.mp3');
      await playing;
      expect(audio.plays).assertEqual(0);
    });

    it('ignores an older approval reply after a newer decision', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const api = new FakeApproval(client);
      const f = fixture(undefined, undefined, undefined, api);
      await bootstrap(f);
      const pending = approval();
      f.store.approvals = [pending];
      const first = f.store.decide(pending, true);
      const second = f.store.decide(pending, false);
      expect(api.waiting.length).assertEqual(2);
      api.waiting[1].answer();
      await second;
      expect(f.store.approvals.length).assertEqual(0);
      const notices = f.store.items.filter((m: UiMessage) => m.kind === UiKind.NOTICE).length;
      expect(f.transport.streamSpecs.length).assertEqual(1);

      api.waiting[0].answer();
      await first;
      expect(f.store.approvals.length).assertEqual(0);
      expect(f.store.items.filter((m: UiMessage) => m.kind === UiKind.NOTICE).length).assertEqual(notices);
      expect(f.transport.streamSpecs.length).assertEqual(1);
      f.store.dispose();
    });

    it('ignores an approval reply after dispose', 0, async (): Promise<void> => {
      const client = new ApiClient(new HistoryTransport());
      client.serverUrl = 'http://127.0.0.1:61700';
      const api = new FakeApproval(client);
      const f = fixture(undefined, undefined, undefined, api);
      await bootstrap(f);
      const pending = approval();
      f.store.approvals = [pending];
      const deciding = f.store.decide(pending, true);
      f.store.dispose();
      api.waiting[0].answer();
      await deciding;
      expect(f.store.approvals.length).assertEqual(0);
      expect(f.store.items.length).assertEqual(0);
      expect(f.transport.streamSpecs.length).assertEqual(0);
    });
  });

  describe('StoreHub lifecycle', () => {
    it('does not resume polling before the saved session is restored', 0, async (): Promise<void> => {
      const transport = new HistoryTransport();
      const hub = new StoreHub(transport);
      hub.app.server = 'http://127.0.0.1:61700';
      hub.app.signedIn = true;
      await hub.resumePolling();
      await settle();
      expect(transport.pending.length).assertEqual(0);
    });

    it('keeps four finished chat stores and drops the oldest', 0, async (): Promise<void> => {
      const transport = new HistoryTransport();
      const hub = new StoreHub(transport);
      hub.client.serverUrl = 'http://127.0.0.1:61700';
      for (let i = 1; i <= 6; i++) {
        const ref = new ChatRef();
        ref.chatId = `chat-${i}`;
        ref.sessionId = `session-${i}`;
        ref.userId = 'user-1';
        const store = hub.chatStoreFor(ref);
        const boot = store.bootstrap();
        expect(transport.pending.length).assertEqual(i);
        transport.pending[i - 1].answer(history(`message-${i}`, `answer-${i}`));
        await boot;
        expect(store.canEvict()).assertTrue();
      }
      // Leaving the last page makes every finished store eligible for the cap.
      hub.releaseChatStore();
      const retained: string[] = [];
      for (let i = 1; i <= 6; i++) {
        if (hub.peekChatStore(`chat-${i}`) !== undefined) {
          retained.push(`chat-${i}`);
        }
      }
      expect(retained.join(',')).assertEqual('chat-3,chat-4,chat-5,chat-6');
      const ref = new ChatRef();
      ref.chatId = 'chat-7';
      ref.sessionId = 'session-7';
      ref.userId = 'user-1';
      const store = hub.chatStoreFor(ref);
      const boot = store.bootstrap();
      transport.pending[6].answer(history('message-7', 'answer-7'));
      await boot;
      hub.releaseChatStore();
      expect(hub.peekChatStore('chat-3') === undefined).assertTrue();
      expect(hub.peekChatStore('chat-4') !== undefined).assertTrue();
      hub.reset();
    });
  });
}
