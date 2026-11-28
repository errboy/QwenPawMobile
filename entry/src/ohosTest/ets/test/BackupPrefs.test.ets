import { describe, expect, it } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { Prefs, Settings } from '../../../main/ets/core/Prefs';

const STORE_NAME: string = 'qwenpaw_store';
const SECRET_STORE_NAME: string = 'qwenpaw_secrets';
const TOKEN_KEY: string = 'auth_token';
const PASSWORD_KEY: string = 'auth_password';
const SIGNED_IN_KEY: string = 'signed_in';
const SERVER_KEY: string = 'server_url';

export function backupPrefsSuite(): void {
  describe('BackupPrefs', () => {
    it('moves legacy credentials before backup and drops them after restore', 0, async () => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const ability = await delegator.getCurrentTopAbility();
      const ctx = ability.context as common.Context;
      const legacy = await preferences.getPreferences(ctx, STORE_NAME);
      const secrets = await preferences.getPreferences(ctx, SECRET_STORE_NAME);
      await secrets.delete(TOKEN_KEY);
      await secrets.delete(PASSWORD_KEY);
      await secrets.delete(SIGNED_IN_KEY);
      await secrets.flush();
      await legacy.put(TOKEN_KEY, 'legacy-token');
      await legacy.put(PASSWORD_KEY, 'legacy-password');
      await legacy.put(SIGNED_IN_KEY, '1');
      await legacy.put(SERVER_KEY, 'http://backup.invalid');
      await legacy.flush();

      await Settings.prepareBackup(ctx);

      expect(await Settings.token(ctx)).assertEqual('legacy-token');
      expect(await Settings.password(ctx)).assertEqual('legacy-password');
      expect(await Settings.signedIn(ctx)).assertTrue();
      expect(await legacy.get(TOKEN_KEY, '')).assertEqual('');
      expect(await legacy.get(PASSWORD_KEY, '')).assertEqual('');
      expect(await legacy.get(SIGNED_IN_KEY, '')).assertEqual('');
      expect(await Prefs.read(ctx, SERVER_KEY, '')).assertEqual('http://backup.invalid');

      await legacy.put(TOKEN_KEY, 'restored-token');
      await legacy.put(PASSWORD_KEY, 'restored-password');
      await legacy.put(SIGNED_IN_KEY, '1');
      await legacy.flush();
      await Settings.discardRestoredCredentials(ctx);

      expect(await legacy.get(TOKEN_KEY, '')).assertEqual('');
      expect(await legacy.get(PASSWORD_KEY, '')).assertEqual('');
      expect(await legacy.get(SIGNED_IN_KEY, '')).assertEqual('');
      expect(await Prefs.read(ctx, SERVER_KEY, '')).assertEqual('http://backup.invalid');
    });
  });
}
