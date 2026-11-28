import { chatStoreSuite } from './ets/test/ChatStore.test';
import { failureSuite } from './ets/test/Failure.test';
import { globalPollerSuite } from './ets/test/GlobalPoller.test';
import { markdownSuite } from './ets/test/Markdown.test';
import { runControllerSuite } from './ets/test/RunController.test';
import { streamPerfSuite } from './ets/test/StreamPerf.test';
import { streamReducerSuite } from './ets/test/StreamReducer.test';

export default function suite(): void {
  chatStoreSuite();
  failureSuite();
  globalPollerSuite();
  markdownSuite();
  runControllerSuite();
  streamPerfSuite();
  streamReducerSuite();
}
