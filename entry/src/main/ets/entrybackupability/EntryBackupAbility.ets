/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { Log } from '../core/Log';
import { Settings } from '../core/Prefs';
import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';

export default class EntryBackupAbility extends BackupExtensionAbility {
  async onBackup() {
    // Move any pre-upgrade credentials before the framework reads the sandbox.
    await Settings.prepareBackup(this.context);
    Log.info('Backup prepared; credentials excluded');
  }

  async onRestore(bundleVersion: BundleVersion) {
    // Older archives may carry credentials in the general preferences file.
    await Settings.discardRestoredCredentials(this.context);
    Log.info(`Restore finished, bundle version ${JSON.stringify(bundleVersion)}`);
  }
}