import { describe, expect, it } from '@ohos/hypium';
import { Failure, FailureKind } from '../../../main/ets/core/Failure';

export function failureSuite(): void {
  describe('Failure', () => {
    it('maps HTTP status and keeps server detail', 0, () => {
      const failure = Failure.http(401, '{"detail":"请重新登录"}', '/chats');
      expect(failure.kind).assertEqual(FailureKind.Unauthorized);
      expect(failure.httpStatus).assertEqual(401);
      expect(failure.detail).assertEqual('请重新登录');
    });

    it('ignores non-JSON error pages', 0, () => {
      const failure = Failure.http(502, '<html>Bad Gateway</html>', '/chats');
      expect(failure.kind).assertEqual(FailureKind.Server);
      expect(failure.detail).assertEqual('');
    });

    it('keeps an existing Failure unchanged', 0, () => {
      const failure = Failure.timeout('读取超时');
      expect(Failure.from(failure)).assertEqual(failure);
      expect(failure.isTransient()).assertTrue();
    });

    it('does not retry a server verdict', 0, () => {
      expect(Failure.http(409, '{}', '/chats').isTransient()).assertFalse();
      expect(Failure.offline(2300028, '连不上').isTransient()).assertTrue();
    });
  });
}
