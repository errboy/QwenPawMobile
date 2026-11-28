import { describe, expect, it } from '@ohos/hypium';
import { SseFrame } from '../../../main/ets/model/Dtos';
import { PartTemplates } from '../../../main/ets/model/Parts';
import { StreamReducer } from '../../../main/ets/stream/StreamReducer';
import { ContentType, RunStatus, SseObject } from '../../../main/ets/core/Wire';

function textFrame(msgId: string, index: number, text: string, delta: boolean): SseFrame {
  const frame = new SseFrame();
  frame.object = SseObject.CONTENT;
  frame.msg_id = msgId;
  frame.type = ContentType.TEXT;
  frame.index = index;
  frame.text = text;
  frame.delta = delta;
  return frame;
}

export function streamReducerSuite(): void {
  describe('StreamReducer', () => {
    it('appends deltas and joins blocks by index', 0, () => {
      const reducer = new StreamReducer(new PartTemplates());
      reducer.apply(textFrame('m1', 1, 'B', true));
      const facts = reducer.apply(textFrame('m1', 0, 'A', true));
      expect(facts.upserts.length).assertEqual(1);
      expect(facts.upserts[0].text).assertEqual('AB');
      expect(facts.upserts[0].streaming).assertTrue();
    });

    it('lets a complete block replace earlier deltas', 0, () => {
      const reducer = new StreamReducer(new PartTemplates());
      reducer.apply(textFrame('m1', 0, 'old', true));
      const facts = reducer.apply(textFrame('m1', 0, 'new', false));
      expect(facts.upserts[0].text).assertEqual('new');
    });

    it('rebuilds the join when a block before the tail changes', 0, () => {
      const reducer = new StreamReducer(new PartTemplates());
      reducer.apply(textFrame('m1', 4, 'E', true));
      reducer.apply(textFrame('m1', 0, 'A', true));
      reducer.apply(textFrame('m1', 2, 'C', true));
      reducer.apply(textFrame('m1', 1, 'B', true));
      reducer.apply(textFrame('m1', 3, 'D', true));
      expect(reducer.apply(textFrame('m1', 1, 'B', true)).upserts[0].text).assertEqual('ABBCDE');
      expect(reducer.apply(textFrame('m1', 1, 'X', false)).upserts[0].text).assertEqual('AXCDE');
    });

    it('drops malformed JSON without inventing a bubble', 0, () => {
      const reducer = new StreamReducer(new PartTemplates());
      const facts = reducer.feed('{broken');
      expect(facts.alive).assertFalse();
      expect(facts.upserts.length).assertEqual(0);
    });

    it('reports heartbeat and terminal status separately', 0, () => {
      const reducer = new StreamReducer(new PartTemplates());
      const heartbeat = new SseFrame();
      heartbeat.type = 'heartbeat';
      expect(reducer.apply(heartbeat).heartbeat).assertTrue();

      const done = new SseFrame();
      done.object = SseObject.RESPONSE;
      done.status = RunStatus.COMPLETED;
      const facts = reducer.apply(done);
      expect(facts.runStatus).assertEqual(RunStatus.COMPLETED);
      expect(facts.upserts.length).assertEqual(0);
    });
  });
}
