import { describe, expect, it } from '@ohos/hypium';
import { SseFrame } from '../../../main/ets/model/Dtos';
import { PartTemplates } from '../../../main/ets/model/Parts';
import { StreamReducer } from '../../../main/ets/stream/StreamReducer';
import { ContentType, SseObject } from '../../../main/ets/core/Wire';

function textFrame(index: number, text: string): SseFrame {
  const frame = new SseFrame();
  frame.object = SseObject.CONTENT;
  frame.msg_id = 'bench';
  frame.type = ContentType.TEXT;
  frame.index = index;
  frame.text = text;
  frame.delta = true;
  return frame;
}

/** Host-side Local Test timing, not a device or UI frame-rate measurement. */
export function streamPerfSuite(): void {
  describe('StreamReducer local benchmark', () => {
    it('records sequential and interleaved block update costs', 0, (): void => {
      const sequential = new StreamReducer(new PartTemplates());
      const started = Date.now();
      let length = 0;
      for (let i = 0; i < 2000; i++) {
        length = sequential.apply(textFrame(0, 'x')).upserts[0].text.length;
      }
      const sequentialMs = Date.now() - started;
      expect(length).assertEqual(2000);

      const interleaved = new StreamReducer(new PartTemplates());
      const mixedStart = Date.now();
      for (let i = 0; i < 1000; i++) {
        interleaved.apply(textFrame(i % 32, 'y'));
      }
      const interleavedMs = Date.now() - mixedStart;
      console.info(`PERF stream_sequential frames=2000 ms=${sequentialMs}`);
      console.info(`PERF stream_interleaved frames=1000 blocks=32 ms=${interleavedMs}`);
      expect(interleaved.apply(textFrame(0, 'z')).upserts[0].text.length).assertEqual(1001);
    });
  });
}
