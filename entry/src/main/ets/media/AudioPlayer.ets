/**
 * Plays one voice note or audio message at a time.
 *
 * AVPlayer's only accepted local form is `fd://<fd>`: a bare sandbox path, a
 * file:// URI and a content:// URI are all refused, so the cached file is opened
 * for the length of the take and closed the moment playback ends. A direct
 * http(s) URL goes to the player itself, which fetches without our header.
 *
 * The player is a state machine that reports its own transitions. Assigning the
 * url only reaches 'initialized' asynchronously and prepare() is legal in no
 * other state, so every step after the url is taken from the state callback —
 * calling prepare() inline races it and fails with 'unsupport prepare operation'.
 */
import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Failure } from '../core/Failure';
import { Log } from '../core/Log';

export class AudioPlayer {
  private player: media.AVPlayer | undefined = undefined;
  private file: fs.File | undefined = undefined;
  /** Which bubble is holding the speaker; '' when nothing is playing. */
  private key: string = '';
  /** handed back so the bubble that started the take can drop its playing mark. */
  private onEnd: (key: string) => void = (): void => {};
  /** why a take never became sound, for the notice the page shows. */
  private onFail: (message: string) => void = (): void => {};
  /** Invalidates pending creation and callbacks from every ended take. */
  private generation: number = 0;

  current(): string {
    return this.key;
  }

  /** Settles once the take is running; every later failure reports through onFail. */
  async play(key: string, source: string, onEnd: (key: string) => void,
    onFail: (message: string) => void): Promise<void> {
    // Replacing a live take has to notify its own bubble, not just the new one.
    const generation = this.generation + 1;
    this.end();
    if (generation !== this.generation) {
      // The previous onEnd callback may have started another take synchronously.
      return;
    }
    this.key = key;
    this.onEnd = onEnd;
    this.onFail = onFail;
    let file: fs.File | undefined = undefined;
    let url = source;
    let player: media.AVPlayer | undefined = undefined;
    let installed = false;
    try {
      if (source.startsWith('/')) {
        file = fs.openSync(source, fs.OpenMode.READ_ONLY);
        url = `fd://${file.fd}`;
      }
      const created = await media.createAVPlayer();
      player = created;
      if (generation !== this.generation) {
        // A newer take or stop() won while the native player was being created.
        if (file !== undefined) {
          AudioPlayer.close(file);
        }
        await AudioPlayer.release(created);
        return;
      }
      this.file = file;
      this.player = created;
      installed = true;
      // Both handlers go in before the resource: a failure inside the handshake has
      // no other route to us, and a stuck 'prepared' would leave the bubble marked.
      created.on('stateChange', (state: media.AVPlayerState): void => {
        this.onState(state, generation, created);
      });
      created.on('error', (err: BusinessError): void => {
        this.fail(generation, created, AudioPlayer.reason(err));
      });
      created.url = url;
    } catch (e) {
      const message = AudioPlayer.reason(e as BusinessError);
      if (!installed) {
        if (file !== undefined) {
          AudioPlayer.close(file);
        }
        if (player !== undefined) {
          await AudioPlayer.release(player);
        }
        if (this.isCurrent(generation, player)) {
          this.fail(generation, player, message);
        }
        return;
      }
      this.fail(generation, player, message);
    }
  }

  /** Silence now: the second tap on a playing bubble, and every teardown path. */
  stop(): void {
    this.end();
  }

  private onState(state: string, generation: number, player: media.AVPlayer): void {
    if (!this.isCurrent(generation, player)) {
      return;
    }
    if (state === 'initialized') {
      player.prepare().catch((e: Object): void => {
        this.fail(generation, player, AudioPlayer.reason(e as BusinessError));
      });
      return;
    }
    if (state === 'prepared') {
      player.play().catch((e: Object): void => {
        this.fail(generation, player, AudioPlayer.reason(e as BusinessError));
      });
      return;
    }
    if (state === 'completed') {
      this.end();
    }
  }

  /**
   * A take that will not make sound: tell the caller while the session is still
   * theirs, then tear it down. end() clears the callbacks, so the report goes out
   * first and the bubble still loses its mark through the same call.
   */
  private fail(generation: number, player: media.AVPlayer | undefined, message: string): void {
    if (!this.isCurrent(generation, player)) {
      return;
    }
    Log.warn(`audio failed: ${message}`);
    this.report(message);
    if (this.isCurrent(generation, player)) {
      this.end();
    }
  }

  private isCurrent(generation: number, player: media.AVPlayer | undefined): boolean {
    return generation === this.generation && this.player === player;
  }

  private report(message: string): void {
    const onFail = this.onFail;
    this.onFail = (): void => {};
    onFail(message);
  }

  /**
   * One shot: the session is cleared before anything is torn down, so a state
   * event that arrives while the player is closing cannot fire the callback twice.
   */
  private end(): void {
    this.generation += 1;
    const key = this.key;
    const onEnd = this.onEnd;
    this.key = '';
    this.onEnd = (): void => {};
    this.onFail = (): void => {};
    const player = this.player;
    this.player = undefined;
    if (player !== undefined) {
      try {
        player.off('stateChange');
        player.off('error');
        player.stop().then(async (): Promise<void> => {
          await AudioPlayer.release(player);
        }).catch((): void => {
          // A player that died on its own has nothing left to stop.
        });
      } catch (e) {
        // Releasing is the only remedy for a player that refuses the commands.
        AudioPlayer.release(player).catch((): void => {});
      }
    }
    const file = this.file;
    this.file = undefined;
    if (file !== undefined) {
      AudioPlayer.close(file);
    }
    if (key.length > 0) {
      onEnd(key);
    }
  }

  private static reason(err: BusinessError): string {
    const message = err.message;
    return message === undefined || message.length === 0 ? `${err.code}` : `${err.code} ${message}`;
  }

  private static close(file: fs.File): void {
    try {
      fs.closeSync(file);
    } catch (e) {
      // The fd dies with the process at worst.
    }
  }

  private static async release(player: media.AVPlayer): Promise<void> {
    try {
      await player.release();
    } catch (e) {
      // Nothing to reclaim on a player already in the released state.
    }
  }
}
