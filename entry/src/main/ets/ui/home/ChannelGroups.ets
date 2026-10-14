/**
 * Channel grouping for the window list.
 *
 * A phone screen shows four or five chats at a time, but one agent can have
 * dozens across console, WeChat and Feishu. Grouping by channel and collapsing
 * what is not running is what keeps the list scannable; running chats sort first
 * because they are the ones that might need an answer.
 *
 * One snapshot splits into three sections: the live band at the top, the channel
 * groups, and archived windows at the bottom. A window is listed in exactly one of
 * them, so a count beside a header always describes the rows under that header.
 */
import { ChatSpec } from '../../model/Dtos';
import { ChatStatus } from '../../core/Wire';
import { Copy } from '../../l10n/Copy';

export class ChannelGroup {
  key: string = '';
  icon: string = '';
  label: string = '';

  constructor(key: string, icon: string, label: string) {
    this.key = key;
    this.icon = icon;
    this.label = label;
  }
}

/**
 * The list as the home page renders it, in one pass over the snapshot.
 *
 * Built by `ChannelGroups.sections()` and rebuilt on every poll, so the page mirrors
 * one object instead of re-filtering the same list four times for four counts.
 */
export class WindowSections {
  /** Runs working in a window the phone is not reading: the band at the top. */
  band: ChatSpec[] = [];
  /** Windows put away on the PC or here, in their own collapsed section. */
  archived: ChatSpec[] = [];
  /** Keyed by `ChannelGroup.key`; every archived, banded and foreground row is out. */
  groups: Map<string, ChatSpec[]> = new Map();
  /** Runs per channel, counted before the band took their rows: the header chip. */
  running: Map<string, number> = new Map();
  /** Rows the channel groups hold when they are expanded. */
  groupRows: number = 0;

  of(group: ChannelGroup): ChatSpec[] {
    const rows = this.groups.get(group.key);
    return rows === undefined ? [] : rows;
  }

  /** The running count of one channel, whether or not the band has taken its rows. */
  runningIn(group: ChannelGroup): number {
    const n = this.running.get(group.key);
    return n === undefined ? 0 : n;
  }

  /**
   * How many windows the compact view is holding back: the two sections collapsing
   * hides, so the hint can never count a row that is on screen. The live band stays
   * visible in compact mode on purpose - it is the one place a background run is
   * still reachable when everything else is folded away.
   */
  collapsed(): number {
    return this.groupRows + this.archived.length;
  }
}

export class ChannelGroups {
  static readonly CONSOLE: ChannelGroup = new ChannelGroup('console', '💻', Copy.home_group_console);
  static readonly WECHAT: ChannelGroup = new ChannelGroup('wechat', '💬', Copy.home_group_wechat);
  static readonly FEISHU: ChannelGroup = new ChannelGroup('feishu', '📮', Copy.home_group_feishu);
  static readonly OTHER: ChannelGroup = new ChannelGroup('other', '🔌', Copy.home_group_other);

  static all(): ChannelGroup[] {
    return [ChannelGroups.CONSOLE, ChannelGroups.WECHAT, ChannelGroups.FEISHU, ChannelGroups.OTHER];
  }

  static of(channel: string): ChannelGroup {
    if (channel === 'wechat') {
      return ChannelGroups.WECHAT;
    }
    if (channel === 'feishu') {
      return ChannelGroups.FEISHU;
    }
    if (channel === 'console') {
      return ChannelGroups.CONSOLE;
    }
    return ChannelGroups.OTHER;
  }

  /**
   * Pinned first, then whatever is working, then most recently touched.
   *
   * The pinned rule is the PC console's own: pinning lifts a window inside its
   * group rather than out of it, so a WeChat window the user pinned still sits with
   * the other WeChat windows, at the head of them.
   */
  static compare(a: ChatSpec, b: ChatSpec): number {
    if (a.pinned !== b.pinned) {
      return a.pinned ? -1 : 1;
    }
    const aRunning = a.status === ChatStatus.RUNNING;
    const bRunning = b.status === ChatStatus.RUNNING;
    if (aRunning !== bRunning) {
      return aRunning ? -1 : 1;
    }
    return b.updated_at.localeCompare(a.updated_at);
  }

  /**
   * Split one snapshot into the three sections. `excludeId` is the foreground
   * window: it has its own card above every section, so it is left out of all three
   * rather than counted twice.
   */
  static sections(chats: ChatSpec[], excludeId: string): WindowSections {
    const out = new WindowSections();
    const buckets: Map<string, ChatSpec[]> = new Map();
    for (const c of chats) {
      if (c.id === excludeId) {
        continue;
      }
      const key = ChannelGroups.of(c.channel).key;
      if (c.archived) {
        out.archived.push(c);
        continue;
      }
      // The chip counts a channel's runs whether or not the band has taken the row,
      // so a folded group still says how many are working inside it.
      if (c.status === ChatStatus.RUNNING) {
        const seen = out.running.get(key);
        out.running.set(key, (seen === undefined ? 0 : seen) + 1);
        out.band.push(c);
        continue;
      }
      const rows = buckets.get(key);
      if (rows === undefined) {
        buckets.set(key, [c]);
      } else {
        rows.push(c);
      }
    }
    out.archived.sort(ChannelGroups.compare);
    out.band.sort(ChannelGroups.compare);
    buckets.forEach((rows: ChatSpec[], key: string): void => {
      rows.sort(ChannelGroups.compare);
      out.groupRows += rows.length;
      out.groups.set(key, rows);
    });
    return out;
  }
}
