import { describe, expect, it } from '@ohos/hypium';
import { ChatApi } from '../../../main/ets/api/ChatApi';
import { ApiClient } from '../../../main/ets/net/ApiClient';
import { RequestSpec, ResponseShape, StreamHandle, StreamSink, Transport } from '../../../main/ets/net/Transport';
import { SseHandler, SseSession } from '../../../main/ets/net/SseSession';
import { RequestPart } from '../../../main/ets/model/Dtos';
import { PartTemplates } from '../../../main/ets/model/Parts';
import { ContentType } from '../../../main/ets/core/Wire';
import { RunController, RunPhase, RunSink } from '../../../main/ets/stream/RunController';
import { StreamReducer, Upsert } from '../../../main/ets/stream/StreamReducer';

class Deferred<T> {
  readonly promise: Promise<T>;
  private solve: (value: T) => void = (_value: T): void => {};
  private reject: (reason: Object) => void = (_reason: Object): void => {};

  constructor() {
    this.promise = new Promise<T>((resolve: (value: T) => void, reject: (reason: Object) => void): void => {
      this.solve = resolve;
      this.reject = reject;
    });
  }

  answer(value: T): void {
    this.solve(value);
  }

  fail(message: string): void {
    this.reject(new Error(message));
  }
}

class PendingStop {
  readonly promise: Promise<void>;
  private solve: () => void = (): void => {};
  private reject: (reason: Object) => void = (_reason: Object): void => {};

  constructor() {
    this.promise = new Promise<void>((resolve: () => void, reject: (reason: Object) => void): void => {
      this.solve = resolve;
      this.reject = reject;
    });
  }

  answer(): void {
    this.solve();
  }

  fail(message: string): void {
    this.reject(new Error(message));
  }
}

class NoopStream implements StreamHandle {
  cancel(): void {}
}

class NoTransport implements Transport {
  send(_spec: RequestSpec): Promise<ResponseShape> {
    return Promise.reject(new Error('unexpected REST call'));
  }

  stream(_spec: RequestSpec, _sink: StreamSink): StreamHandle {
    return new NoopStream();
  }
}

class FakeChatApi extends ChatApi {
  readonly stops: PendingStop[] = [];
  readonly streamBodies: string[] = [];

  constructor(client: ApiClient) {
    super(client);
  }

  override stop(_chatId: string): Promise<void> {
    const pending = new PendingStop();
    this.stops.push(pending);
    return pending.promise;
  }

  override stream(bodyJson: string, _handler: SseHandler): SseSession {
    this.streamBodies.push(bodyJson);
    const session = new SseSession();
    // Tests drive close/failure directly; no live transport is left behind.
    session.cancel();
    return session;
  }
}

class FakeRunSink implements RunSink {
  readonly history: Deferred<boolean>[] = [];
  readonly phases: string[] = [];
  readonly queued: string[] = [];
  readonly unqueued: string[] = [];
  readonly finished: string[] = [];
  readonly stopFailures: string[] = [];
  readonly transportErrors: string[] = [];
  retired: number = 0;
  retrying: number = 0;
  gaveUp: number = 0;

  applyUpsert(_u: Upsert): void {}

  markQueued(key: string): void {
    this.queued.push(key);
  }

  markUnqueued(key: string): void {
    this.unqueued.push(key);
  }

  forgetBubble(_key: string): void {}

  onSendUndelivered(_key: string): void {}

  onRunFinished(status: string, _errorText: string): void {
    this.finished.push(status);
  }

  onRateLimited(_detail: string): void {}

  onTransportError(detail: string): void {
    this.transportErrors.push(detail);
  }

  onStopFailed(detail: string): void {
    this.stopFailures.push(detail);
  }

  onRetrying(_delaySeconds: number, _detail: string): void {
    this.retrying += 1;
  }

  retireRetrying(): void {
    this.retired += 1;
  }

  onGaveUp(): void {
    this.gaveUp += 1;
  }

  onPhase(phase: string): void {
    this.phases.push(phase);
  }

  resyncFromHistory(): Promise<boolean> {
    const pending = new Deferred<boolean>();
    this.history.push(pending);
    return pending.promise;
  }
}

class Fixture {
  readonly api: FakeChatApi;
  readonly sink: FakeRunSink;
  readonly controller: RunController;

  constructor() {
    const client = new ApiClient(new NoTransport());
    this.api = new FakeChatApi(client);
    this.sink = new FakeRunSink();
    this.controller = new RunController(this.api, this.sink, new StreamReducer(new PartTemplates()));
    this.controller.bind('chat-1', 'session-1', 'user-1');
  }
}

function fixture(): Fixture {
  return new Fixture();
}

function textPart(text: string): RequestPart {
  const part = new RequestPart();
  part.type = ContentType.TEXT;
  part.text = text;
  return part;
}

function enterBackoff(f: Fixture): void {
  f.controller.attach();
  f.controller.handleClosed(503, true);
}

async function settle(): Promise<void> {
  for (let i = 0; i < 8; i++) {
    await Promise.resolve();
  }
}

/** Host-side state tests with fake sinks and controllable promises, not network tests. */
export function runControllerSuite(): void {
  describe('RunController async generations', () => {
    it('does not drain a queued send from a superseded BACKOFF history reply', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        expect(f.controller.phase()).assertEqual(RunPhase.BACKOFF);
        f.controller.requestStop();
        f.api.stops[0].answer();
        await settle();
        expect(f.sink.history.length).assertEqual(1);

        const retired = f.sink.retired;
        f.controller.submit('queued', [textPart('next')]);
        expect(f.controller.queuedCount()).assertEqual(1);
        expect(f.api.stops.length).assertEqual(2);

        f.sink.history[0].answer(false);
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.BACKOFF);
        expect(f.controller.queuedCount()).assertEqual(1);
        expect(f.api.streamBodies.length).assertEqual(1);
        expect(f.sink.unqueued.length).assertEqual(0);
        expect(f.sink.retired).assertEqual(retired);

        // Only the stop/read started after the queued submit may release it.
        f.api.stops[1].answer();
        await settle();
        expect(f.sink.history.length).assertEqual(2);
        f.sink.history[1].answer(false);
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.STREAMING);
        expect(f.controller.queuedCount()).assertEqual(0);
        expect(f.api.streamBodies.length).assertEqual(2);
        expect(f.sink.unqueued.length).assertEqual(1);
        expect(f.sink.unqueued[0]).assertEqual('queued');
        expect(f.api.streamBodies[1].includes('"text":"next"')).assertTrue();
        expect(f.api.streamBodies[1].includes('"reconnect"')).assertFalse();
      } finally {
        f.controller.dispose();
      }
    });

    it('does nothing when an old resync resolves after dispose', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.api.stops[0].answer();
        await settle();
        expect(f.sink.history.length).assertEqual(1);

        f.controller.dispose();
        const retired = f.sink.retired;
        const retrying = f.sink.retrying;
        const phaseCalls = f.sink.phases.length;
        const streams = f.api.streamBodies.length;
        f.sink.history[0].answer(false);
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.IDLE);
        expect(f.controller.queuedCount()).assertEqual(0);
        expect(f.api.streamBodies.length).assertEqual(streams);
        expect(f.sink.history.length).assertEqual(1);
        expect(f.sink.unqueued.length).assertEqual(0);
        expect(f.sink.finished.length).assertEqual(0);
        expect(f.sink.retired).assertEqual(retired);
        expect(f.sink.retrying).assertEqual(retrying);
        expect(f.sink.phases.length).assertEqual(phaseCalls);
      } finally {
        f.controller.dispose();
      }
    });

    it('does not schedule a reconnect from a superseded resync rejection', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.api.stops[0].answer();
        await settle();
        const retrying = f.sink.retrying;

        f.controller.submit('queued', [textPart('next')]);
        f.sink.history[0].fail('stale history failure');
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.BACKOFF);
        expect(f.controller.queuedCount()).assertEqual(1);
        expect(f.api.streamBodies.length).assertEqual(1);
        expect(f.sink.retrying).assertEqual(retrying);
      } finally {
        f.controller.dispose();
      }
    });

    it('ignores both outcomes of stop requests superseded by a queued submit', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.controller.requestStop();
        f.controller.submit('queued', [textPart('next')]);
        expect(f.api.stops.length).assertEqual(3);

        f.api.stops[0].answer();
        f.api.stops[1].fail('stale stop failure');
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.BACKOFF);
        expect(f.controller.queuedCount()).assertEqual(1);
        expect(f.sink.history.length).assertEqual(0);
        expect(f.sink.stopFailures.length).assertEqual(0);
        expect(f.api.streamBodies.length).assertEqual(1);
      } finally {
        f.controller.dispose();
      }
    });

    it('does not resync or report a stop error after dispose', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.controller.requestStop();
        f.controller.dispose();

        f.api.stops[0].answer();
        f.api.stops[1].fail('late stop failure');
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.IDLE);
        expect(f.sink.history.length).assertEqual(0);
        expect(f.sink.stopFailures.length).assertEqual(0);
        expect(f.api.streamBodies.length).assertEqual(1);
      } finally {
        f.controller.dispose();
      }
    });

    it('invalidates old stop replies when a new stream attaches', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.controller.requestStop();
        f.controller.attach();
        expect(f.api.streamBodies.length).assertEqual(2);

        f.api.stops[0].answer();
        f.api.stops[1].fail('old attach stop failure');
        await settle();
        expect(f.controller.phase()).assertEqual(RunPhase.STREAMING);
        expect(f.sink.history.length).assertEqual(0);
        expect(f.sink.stopFailures.length).assertEqual(0);
        expect(f.api.streamBodies.length).assertEqual(2);
      } finally {
        f.controller.dispose();
      }
    });

    it('invalidates an in-flight resync when the chat identity changes', 0, async (): Promise<void> => {
      const f = fixture();
      try {
        enterBackoff(f);
        f.controller.requestStop();
        f.api.stops[0].answer();
        await settle();
        expect(f.sink.history.length).assertEqual(1);

        f.controller.bind('chat-2', 'session-2', 'user-2');
        f.sink.history[0].answer(true);
        await settle();
        expect(f.controller.chatId).assertEqual('chat-2');
        expect(f.controller.phase()).assertEqual(RunPhase.BACKOFF);
        expect(f.api.streamBodies.length).assertEqual(1);
        expect(f.sink.history.length).assertEqual(1);
      } finally {
        f.controller.dispose();
      }
    });
  });
}
