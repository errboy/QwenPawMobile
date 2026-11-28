import { describe, expect, it } from '@ohos/hypium';
import { ApprovalApi } from '../../../main/ets/api/ApprovalApi';
import { ChatApi } from '../../../main/ets/api/ChatApi';
import { ApiClient } from '../../../main/ets/net/ApiClient';
import { RequestSpec, ResponseShape, StreamHandle, StreamSink, Transport } from '../../../main/ets/net/Transport';
import { ApprovalInfo, ChatSpec } from '../../../main/ets/model/Dtos';
import { ChatStatus } from '../../../main/ets/core/Wire';
import { GlobalPoller, PollSnapshot, PollTarget } from '../../../main/ets/polling/GlobalPoller';

class Deferred<T> {
  readonly promise: Promise<T>;
  private solve: (value: T) => void = (_value: T): void => {};

  constructor() {
    this.promise = new Promise<T>((resolve: (value: T) => void): void => {
      this.solve = resolve;
    });
  }

  answer(value: T): void {
    this.solve(value);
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
  calls: number = 0;
  response: Promise<ChatSpec[]> = Promise.resolve([]);

  constructor(client: ApiClient) {
    super(client);
  }

  override list(): Promise<ChatSpec[]> {
    this.calls += 1;
    return this.response;
  }
}

class FakeApprovalApi extends ApprovalApi {
  calls: number = 0;
  response: Promise<ApprovalInfo[]> = Promise.resolve([]);

  constructor(client: ApiClient) {
    super(client);
  }

  override list(): Promise<ApprovalInfo[]> {
    this.calls += 1;
    return this.response;
  }
}

class PollTargetCounter implements PollTarget {
  calls: number = 0;
  last: PollSnapshot = new PollSnapshot();

  onPoll(snapshot: PollSnapshot): void {
    this.calls += 1;
    this.last = snapshot;
  }
}

function chat(id: string, name: string): ChatSpec {
  const spec = new ChatSpec();
  spec.id = id;
  spec.name = name;
  return spec;
}

function approval(id: string): ApprovalInfo {
  const info = new ApprovalInfo();
  info.request_id = id;
  info.session_id = 'session-1';
  info.root_session_id = 'session-1';
  info.tool_name = 'shell';
  return info;
}

async function settle(): Promise<void> {
  for (let i = 0; i < 8; i++) {
    await Promise.resolve();
  }
}

class PollerFixture {
  readonly poller: GlobalPoller;
  readonly chats: FakeChatApi;
  readonly approvals: FakeApprovalApi;
  readonly target: PollTargetCounter;

  constructor() {
    const client = new ApiClient(new NoTransport());
    this.chats = new FakeChatApi(client);
    this.approvals = new FakeApprovalApi(client);
    this.poller = new GlobalPoller(this.chats, this.approvals);
    this.target = new PollTargetCounter();
    this.poller.register(this.target);
  }
}

function fixture(): PollerFixture {
  return new PollerFixture();
}

export function globalPollerSuite(): void {
  describe('GlobalPoller lifecycle', () => {
    it('publishes only changed snapshots', 0, async (): Promise<void> => {
      const f = fixture();
      const poller = f.poller;
      const chats = f.chats;
      const target = f.target;
      const spec = chat('chat-1', 'first');
      chats.response = Promise.resolve([spec]);
      poller.start();
      poller.poke();
      await settle();
      expect(chats.calls).assertEqual(1);
      expect(target.calls).assertEqual(1);
      expect(target.last.chats.length).assertEqual(1);

      poller.poke();
      await settle();
      expect(chats.calls).assertEqual(2);
      expect(target.calls).assertEqual(1);

      spec.name = 'second';
      poller.poke();
      await settle();
      expect(chats.calls).assertEqual(3);
      expect(target.calls).assertEqual(2);
      expect(target.last.chats[0].name).assertEqual('second');
      poller.stop();
    });

    it('stops in the background and refreshes on resume', 0, async (): Promise<void> => {
      const f = fixture();
      const poller = f.poller;
      const chats = f.chats;
      chats.response = Promise.resolve([chat('chat-1', 'same')]);
      poller.start();
      poller.poke();
      await settle();
      expect(chats.calls).assertEqual(1);

      poller.stop();
      poller.poke();
      await settle();
      expect(chats.calls).assertEqual(1);

      poller.resume();
      await settle();
      expect(chats.calls).assertEqual(2);
      poller.stop();
    });

    it('coalesces refreshes requested during a tick', 0, async (): Promise<void> => {
      const f = fixture();
      const poller = f.poller;
      const chats = f.chats;
      const target = f.target;
      const first = new Deferred<ChatSpec[]>();
      const second = new Deferred<ChatSpec[]>();
      chats.response = first.promise;
      poller.start();
      poller.poke();
      poller.poke();
      poller.poke();
      expect(chats.calls).assertEqual(1);

      first.answer([chat('chat-1', 'first')]);
      chats.response = second.promise;
      await settle();
      expect(chats.calls).assertEqual(2);
      expect(target.calls).assertEqual(1);

      second.answer([chat('chat-2', 'second')]);
      await settle();
      expect(chats.calls).assertEqual(2);
      expect(target.calls).assertEqual(2);
      expect(target.last.chats[0].id).assertEqual('chat-2');
      poller.stop();
    });
  });

  describe('GlobalPoller snapshot replay', () => {
    it('replays current approvals and running chats to a late target', 0, async (): Promise<void> => {
      const f = fixture();
      const running = chat('chat-running', 'background');
      running.status = ChatStatus.RUNNING;
      const pending = approval('approval-1');
      f.chats.response = Promise.resolve([running]);
      f.approvals.response = Promise.resolve([pending]);
      const late = new PollTargetCounter();
      f.poller.start();
      try {
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(1);
        expect(f.target.calls).assertEqual(1);
        expect(late.calls).assertEqual(0);

        f.poller.register(late);
        expect(late.calls).assertEqual(1);
        expect(late.last === f.poller.snapshot()).assertTrue();
        expect(late.last.chats.length).assertEqual(1);
        expect(late.last.chats[0].id).assertEqual('chat-running');
        expect(late.last.chats[0].status).assertEqual(ChatStatus.RUNNING);
        expect(late.last.approvals.length).assertEqual(1);
        expect(late.last.approvals[0].request_id).assertEqual('approval-1');
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(1);
      } finally {
        f.poller.stop();
      }
    });

    it('does not replay twice when the same target registers again', 0, async (): Promise<void> => {
      const f = fixture();
      f.chats.response = Promise.resolve([chat('chat-1', 'first')]);
      f.approvals.response = Promise.resolve([approval('approval-1')]);
      const late = new PollTargetCounter();
      f.poller.start();
      try {
        f.poller.poke();
        await settle();
        expect(f.target.calls).assertEqual(1);

        f.poller.register(late);
        f.poller.register(late);
        expect(late.calls).assertEqual(1);
        expect(late.last === f.poller.snapshot()).assertTrue();
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(1);

        f.chats.response = Promise.resolve([chat('chat-2', 'changed')]);
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(2);
        expect(f.approvals.calls).assertEqual(2);
        expect(f.target.calls).assertEqual(2);
        expect(late.calls).assertEqual(2);
        expect(late.last.chats[0].id).assertEqual('chat-2');
      } finally {
        f.poller.stop();
      }
    });

    it('republishes an identical snapshot after reset', 0, async (): Promise<void> => {
      const f = fixture();
      const spec = chat('chat-1', 'same');
      const pending = approval('approval-1');
      f.chats.response = Promise.resolve([spec]);
      f.approvals.response = Promise.resolve([pending]);
      f.poller.start();
      try {
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(1);
        expect(f.target.calls).assertEqual(1);
        const first = f.target.last;

        f.poller.reset();
        expect(f.target.calls).assertEqual(1);
        expect(f.poller.snapshot().chats.length).assertEqual(0);
        expect(f.poller.snapshot().approvals.length).assertEqual(0);

        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(2);
        expect(f.approvals.calls).assertEqual(2);
        expect(f.target.calls).assertEqual(2);
        expect(f.target.last === first).assertFalse();
        expect(f.target.last === f.poller.snapshot()).assertTrue();
        expect(JSON.stringify(f.target.last)).assertEqual(JSON.stringify(first));
      } finally {
        f.poller.stop();
      }
    });
  });

  describe('GlobalPoller reset races', () => {
    it('drops an old account chat response that finishes after reset', 0, async (): Promise<void> => {
      const f = fixture();
      const oldChats = new Deferred<ChatSpec[]>();
      f.chats.response = oldChats.promise;
      f.approvals.response = Promise.resolve([approval('old-approval')]);
      const late = new PollTargetCounter();
      f.poller.start();
      try {
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(0);
        expect(f.target.calls).assertEqual(0);

        f.poller.reset();
        oldChats.answer([chat('old-chat', 'old')]);
        await settle();
        expect(f.target.calls).assertEqual(0);
        expect(f.poller.snapshot().chats.length).assertEqual(0);
        expect(f.poller.snapshot().approvals.length).assertEqual(0);
        f.poller.register(late);
        expect(late.calls).assertEqual(0);

        f.chats.response = Promise.resolve([chat('new-chat', 'new')]);
        f.approvals.response = Promise.resolve([approval('new-approval')]);
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(2);
        expect(f.approvals.calls).assertEqual(2);
        expect(f.target.calls).assertEqual(1);
        expect(late.calls).assertEqual(1);
        expect(f.target.last.chats[0].id).assertEqual('new-chat');
        expect(f.target.last.approvals[0].request_id).assertEqual('new-approval');
        expect(late.last === f.poller.snapshot()).assertTrue();
      } finally {
        f.poller.stop();
        oldChats.answer([]);
      }
    });

    it('keeps the new request running when the old finally runs', 0, async (): Promise<void> => {
      const f = fixture();
      const oldApprovals = new Deferred<ApprovalInfo[]>();
      const newChats = new Deferred<ChatSpec[]>();
      f.chats.response = Promise.resolve([chat('old-chat', 'old')]);
      f.approvals.response = oldApprovals.promise;
      f.poller.start();
      try {
        f.poller.poke();
        await settle();
        expect(f.chats.calls).assertEqual(1);
        expect(f.approvals.calls).assertEqual(1);
        expect(f.target.calls).assertEqual(0);

        f.poller.reset();
        f.chats.response = newChats.promise;
        f.approvals.response = Promise.resolve([approval('new-approval')]);
        f.poller.poke();
        expect(f.chats.calls).assertEqual(2);
        expect(f.approvals.calls).assertEqual(1);

        oldApprovals.answer([approval('old-approval')]);
        await settle();
        expect(f.target.calls).assertEqual(0);
        expect(f.poller.snapshot().approvals.length).assertEqual(0);

        // A poke during the new request must only queue a follow-up, not start a third read.
        f.poller.poke();
        expect(f.chats.calls).assertEqual(2);
        expect(f.approvals.calls).assertEqual(1);
        expect(f.target.calls).assertEqual(0);

        f.chats.response = Promise.resolve([chat('new-chat', 'new')]);
        newChats.answer([chat('new-chat', 'new')]);
        await settle();
        expect(f.chats.calls).assertEqual(3);
        expect(f.approvals.calls).assertEqual(3);
        expect(f.target.calls).assertEqual(1);
        expect(f.target.last === f.poller.snapshot()).assertTrue();
        expect(f.target.last.chats.length).assertEqual(1);
        expect(f.target.last.chats[0].id).assertEqual('new-chat');
        expect(f.target.last.approvals.length).assertEqual(1);
        expect(f.target.last.approvals[0].request_id).assertEqual('new-approval');
      } finally {
        f.poller.stop();
        oldApprovals.answer([]);
        newChats.answer([]);
      }
    });
  });
}
