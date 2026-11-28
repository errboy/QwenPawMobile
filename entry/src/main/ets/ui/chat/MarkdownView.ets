/**
 * Markdown blocks rendered as one chat bubble body.
 *
 * Parsing is memoised on the source string plus the streaming flag. A streaming
 * reply rewrites the whole text on every frame, and without the cache a long answer
 * would re-tokenise itself hundreds of times per message; with it, only the block
 * that grew is rebuilt, because the ForEach key carries that block's own length.
 * The flag is part of the key because the caret is baked into the cached blocks: a
 * run that ends without changing the text has to drop it.
 *
 * The bubble's own background, padding and border stay in Bubble: this component
 * only ever sizes to its content, so a short reply is still a short bubble.
 */
import { Bp } from '../../core/Breakpoint';
import { Copy } from '../../l10n/Copy';
import { AppColor, AppFont, AppLine, AppRadius, AppSize, AppSpace, AppType } from '../../theme/Theme';
import { MdAlign, MdBlock, MdCell, MdKey, MdKind, MdRow, MdRun, Markdown } from './Markdown';

/** One 'header: value' line inside a stacked table card. */
class MdPair {
  index: number = 0;
  label: string = '';
  cell: MdCell = new MdCell();
}

@Component
export struct MarkdownView {
  @Prop src: string = '';
  @Prop streaming: boolean = false;
  @StorageProp(Bp.KEY) wBp: string = Bp.sm;
  bodySize: Resource = AppType.message;
  tint: Resource = AppColor.text;
  private blocks: MdBlock[] = [];
  private parsedSrc: string = '\u0000';
  private parsedLive: boolean = false;

  private model(): MdBlock[] {
    if (this.parsedSrc !== this.src || this.parsedLive !== this.streaming) {
      this.parsedSrc = this.src;
      this.parsedLive = this.streaming;
      this.blocks = Markdown.parse(this.src);
      if (this.streaming) {
        this.addCaret();
      }
    }
    return this.blocks;
  }

  private addCaret(): void {
    if (this.blocks.length === 0) {
      return;
    }
    const last: MdBlock = this.blocks[this.blocks.length - 1];
    if (last.kind === MdKind.code) {
      const at: number = last.lines.length - 1;
      last.lines[at] = at < 0 ? '▍' : `${last.lines[at]} ▍`;
      return;
    }
    if (last.kind === MdKind.table) {
      // A table under construction still has cells to land the caret in; the last
      // row's last cell is where the next token will turn up.
      const rows: MdRow[] = last.rows;
      if (rows.length > 0) {
        const cells: MdCell[] = rows[rows.length - 1].cells;
        if (cells.length > 0) {
          cells[cells.length - 1].runs.push(MarkdownView.caret());
        }
      }
      return;
    }
    last.runs.push(MarkdownView.caret());
  }

  private static caret(): MdRun {
    const run = new MdRun();
    run.text = ' ▍';
    run.caret = true;
    return run;
  }

  private static runText(runs: MdRun[]): string {
    let s: string = '';
    for (let i = 0; i < runs.length; i++) {
      s += runs[i].text;
    }
    return s;
  }

  /** In a stacked table the header row becomes per-record labels, so it draws no card. */
  private static bodyRows(block: MdBlock): MdRow[] {
    return block.rows.length > 1 ? block.rows.slice(1) : [];
  }

  /**
   * The lines under a stacked card's title: every column but the first, each paired
   * with the header cell of the same index. Indexes always line up because both rows
   * are cut to the delimiter row's column count.
   */
  private static pairsOf(head: MdRow, row: MdRow): MdPair[] {
    const out: MdPair[] = [];
    for (let i = 1; i < row.cells.length; i++) {
      const pair = new MdPair();
      pair.index = i;
      pair.label = i < head.cells.length ? MarkdownView.runText(head.cells[i].runs) : '';
      pair.cell = row.cells[i];
      out.push(pair);
    }
    return out;
  }

  /**
   * Columns at or under this draw as a grid; past it the table goes stacked.
   * Measured on a 1224px phone: the bubble is 82% of the panel, its content is
   * 870px, and equal-weight columns leave (870 / n - 24) / 44 hanzi per cell. At
   * five that is three characters, and '主会话' already wraps inside its own box,
   * so five columns is not a narrow table any more than a folded map is a picture.
   * At 240vp the same arithmetic costs a column: four left '消息数' one hanzi per
   * line, three tall, which is the squeeze this asks the bucket about.
   */
  private gridCols(): number {
    return this.wBp === Bp.xs ? 3 : 4;
  }

  /**
   * Three steps, not six. 16fp is the only real step above 15fp body text on this
   * ladder (20 is the next one after that), so '##' and '###' share it: on a phone
   * a heading that is only bold is indistinguishable from a bold lead-in sentence,
   * which is what an agent writes constantly. '####' and deeper stay body-bold and
   * keep their own block spacing.
   */
  private headSize(block: MdBlock): Resource {
    if (block.depth === 1) {
      return AppType.title;
    }
    return block.depth <= 3 ? AppType.subtitle : this.bodySize;
  }

  @Builder
  runs(items: MdRun[], size: Resource, forceBold: boolean) {
    Text() {
      ForEach(items, (run: MdRun) => {
        if (run.caret) {
          Span(run.text)
            .fontSize(size)
            .accessibilityLevel('no')
        } else if (run.code) {
          Span(run.text)
            .fontFamily(AppFont.mono)
            .fontSize(size)
            .fontColor(AppColor.accent_text)
        } else if (run.link) {
          // The underline is what marks a link, so it can share the code span's
          // colour: that one clears 4.5:1 on every bubble, the brand tone did not.
          Span(run.text)
            .fontSize(size)
            .fontColor(AppColor.accent_text)
            .decoration({ type: TextDecorationType.Underline, color: AppColor.accent_text })
        } else {
          Span(run.text)
            .fontSize(size)
            .fontWeight(run.bold || forceBold ? FontWeight.Bold : FontWeight.Normal)
            .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
            .decoration({
              type: run.strike ? TextDecorationType.LineThrough : TextDecorationType.None,
              color: this.tint
            })
        }
      }, (run: MdRun, index: number) => `${index}:${MdKey.run(run)}`)
    }
    .fontSize(size)
    .fontColor(this.tint)
  }

  @Builder
  codeBlock(block: MdBlock) {
    Text(block.lines.join('\n'))
      .fontSize(AppType.secondary)
      .fontFamily(AppFont.mono)
      .fontColor(this.tint)
      .backgroundColor(AppColor.surface_sunken)
      .border({ width: AppLine.thin, color: AppColor.border_subtle })
      .borderRadius(AppRadius.control)
      .padding(AppSpace.sm)
      .copyOption(CopyOptions.LocalDevice)
      .accessibilityDescription(Copy.a11y_code_block)
  }

  /**
   * A task list's box, drawn rather than typed. The glyphs for a checkbox (U+2610
   * and friends) are the same block this device rendered '⏳' as a tofu box in, so
   * a character here would be a coin flip; a border and a fill are not. Colours
   * match the only other checkbox in the app, in the cleanup list.
   */
  @Builder
  taskBox(done: boolean) {
    Column()
      .width(AppSize.task_box)
      .height(AppSize.task_box)
      .borderRadius(AppRadius.task)
      .border({ width: AppLine.emphasis, color: AppColor.border_strong })
      .backgroundColor(done ? AppColor.accent_action : Color.Transparent)
      .margin({ top: AppSpace.xxs })
      .accessibilityLevel('no')
  }

  private static numbered(marker: string): boolean {
    return /^\d/.test(marker);
  }

  @Builder
  listBlock(block: MdBlock) {
    Row({ space: AppSpace.xs }) {
      if (block.task === 0) {
        Text(block.marker)
          .fontSize(this.bodySize)
          .fontColor(AppColor.text_tertiary)
          .accessibilityLevel(MarkdownView.numbered(block.marker) ? 'yes' : 'no')
      } else {
        this.taskBox(block.task === 2)
      }
      Column() {
        this.runs(block.runs, this.bodySize, false)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Top)
    .padding({ left: MarkdownView.indentPad(block.indent) })
    .accessibilityGroup(block.task !== 0)
    .accessibilityText(block.task === 0 ? '' : Copy.fill(
      block.task === 2 ? Copy.a11y_task_done : Copy.a11y_task_todo,
      MarkdownView.runText(block.runs)))
  }

  /** Two steps in, not three: past 16vp the line has no room left to wrap in. */
  private static indentPad(level: number): ResourceStr | number {
    if (level === 1) {
      return AppSpace.sm;
    }
    return level >= 2 ? AppSpace.lg : 0;
  }

  @Builder
  quoteBlock(block: MdBlock) {
    Column() {
      this.runs(block.runs, this.bodySize, false)
    }
    .alignItems(HorizontalAlign.Start)
    .border({ width: { left: AppLine.emphasis }, color: AppColor.border_strong })
    .padding({ left: AppSpace.sm })
  }

  private static alignOf(align: string): HorizontalAlign {
    if (align === MdAlign.center) {
      return HorizontalAlign.Center;
    }
    return align === MdAlign.right ? HorizontalAlign.End : HorizontalAlign.Start;
  }

  /**
   * Equal-weight columns inside a full-width grid, at the smaller font: a bubble
   * is two thirds of a phone, and at body size a two-word cell wraps every line.
   * Cells wrap rather than scroll, so a long cell makes its column taller, never
   * cut off. The desktop draws the same table wider; that is the screen, not us.
   */
  @Builder
  tableBlock(block: MdBlock) {
    Column() {
      ForEach(block.rows, (row: MdRow, ri: number) => {
        Row() {
          ForEach(row.cells, (cell: MdCell) => {
            Column() {
              this.runs(cell.runs, AppType.secondary, row.head)
            }
            .layoutWeight(1)
            .alignItems(MarkdownView.alignOf(cell.align))
            .padding({
              left: AppSpace.xs,
              right: AppSpace.xs,
              top: AppSpace.xxs,
              bottom: AppSpace.xxs
            })
          }, (cell: MdCell, ci: number) => `${ci}:${MdKey.cell(cell)}`)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .backgroundColor(row.head ? AppColor.surface_sunken : Color.Transparent)
        .border({
          width: { bottom: ri === block.rows.length - 1 ? 0 : AppLine.thin },
          color: AppColor.border_subtle
        })
      }, (row: MdRow, ri: number) => `${ri}:${MdKey.row(row)}`)
    }
    .width('100%')
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.control)
    .clip(true)
    .accessibilityDescription(Copy.fillNums(Copy.a11y_table_overview,
      [block.rows.length, block.columns]))
  }

  /**
   * One record to a card, for a table whose columns would each hold three characters
   * side by side. The first column is the card's title and the rest are label lines,
   * so every value gets the whole 870px instead of a slice of it. Nothing is dropped:
   * the same cells the desktop lays out in a grid, this reads top to bottom.
   */
  @Builder
  stackedTable(block: MdBlock) {
    Column() {
      ForEach(MarkdownView.bodyRows(block), (row: MdRow, ri: number) => {
        Column({ space: AppSpace.xxs }) {
          this.runs(row.cells[0].runs, this.bodySize, true)
          ForEach(MarkdownView.pairsOf(block.rows[0], row), (pair: MdPair) => {
            Row({ space: AppSpace.xs }) {
              Text(pair.label)
                .fontSize(AppType.secondary)
                .fontColor(AppColor.text_tertiary)
              Column() {
                this.runs(pair.cell.runs, AppType.secondary, false)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .alignItems(VerticalAlign.Top)
            .width('100%')
          }, (pair: MdPair) => `${pair.index}:${MdKey.cell(pair.cell)}`)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding({
          left: AppSpace.sm,
          right: AppSpace.sm,
          top: AppSpace.xs,
          bottom: AppSpace.xs
        })
        .border({
          width: { bottom: ri === block.rows.length - 2 ? 0 : AppLine.thin },
          color: AppColor.border_subtle
        })
      }, (row: MdRow, ri: number) => `${ri}:${MdKey.row(row)}`)
    }
    .width('100%')
    .border({ width: AppLine.thin, color: AppColor.border_subtle })
    .borderRadius(AppRadius.control)
    .clip(true)
    .accessibilityDescription(Copy.fillNums(Copy.a11y_table_overview,
      [block.rows.length, block.columns]))
  }

  build() {
    Column({ space: AppSpace.xs }) {
      ForEach(this.model(), (block: MdBlock) => {
        if (block.kind === MdKind.code) {
          this.codeBlock(block)
        } else if (block.kind === MdKind.rule) {
          Divider()
            .color(AppColor.border_strong)
            .accessibilityLevel('no')

        } else if (block.kind === MdKind.head) {
          Column() {
            this.runs(block.runs, this.headSize(block), true)
          }
          .alignItems(HorizontalAlign.Start)
          .accessibilityLevel('header')
        } else if (block.kind === MdKind.list) {
          this.listBlock(block)
        } else if (block.kind === MdKind.quote) {
          this.quoteBlock(block)
        } else if (block.kind === MdKind.table) {
          // A stream recognises a table as soon as its delimiter lands. Until the
          // first data row arrives, draw the header as a grid: stacked mode uses
          // that row only as labels and would otherwise show an empty bordered box.
          if (block.columns > this.gridCols() && block.rows.length > 1) {
            this.stackedTable(block)
          } else {
            this.tableBlock(block)
          }
        } else {
          Column() {
            this.runs(block.runs, this.bodySize, false)
          }
          .alignItems(HorizontalAlign.Start)
        }
      }, (block: MdBlock, index: number) => MdKey.block(block, index, this.wBp))
    }
    .alignItems(HorizontalAlign.Start)
  }
}
