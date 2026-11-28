/**
 * A deliberately small Markdown parser for agent output.
 *
 * The desktop console renders full GFM through react-markdown, while the phone
 * rendered every bubble as raw text, so '**bold**' arrived on screen with its
 * asterisks. This covers the handful of constructs an agent actually emits:
 * fenced code, headings, bullet and numbered lists, quotes, rules, tables, and
 * inline bold / italic / strike / code / link.
 *
 * Anything outside that subset stays literal text. That is the point: an unusual
 * document degrades to exactly what the bubble used to show, never to garbage.
 *
 * Two known limits, both deliberate. A link keeps its label and drops its target,
 * because a Span cannot be tapped on its own. And '_italic_' is only read at word
 * boundaries, so snake_case identifiers survive intact.
 */

/** Block kinds. Strings, like every other tag in this app. */
export class MdKind {
  static readonly para: string = 'para';
  static readonly head: string = 'head';
  static readonly code: string = 'code';
  static readonly list: string = 'list';
  static readonly quote: string = 'quote';
  static readonly rule: string = 'rule';
  static readonly table: string = 'table';
}

/** How a table column places its cells, read off the delimiter row. */
export class MdAlign {
  static readonly center: string = 'c';
  static readonly right: string = 'r';
}

/** One run of same-styled text inside a block. */
export class MdRun {
  text: string = '';
  bold: boolean = false;
  italic: boolean = false;
  strike: boolean = false;
  link: boolean = false;
  code: boolean = false;
  /** The stream caret is decoration, not something to read aloud. */
  caret: boolean = false;
}

/** One table cell. Its column's alignment is carried per cell so the view
 *  never has to reach back into the block by index while rendering a row. */
export class MdCell {
  runs: MdRun[] = [];
  align: string = '';
}

export class MdRow {
  cells: MdCell[] = [];
  head: boolean = false;
}

export class MdBlock {
  kind: string = MdKind.para;
  runs: MdRun[] = [];
  /** Code body, kept per line so a long paste wraps where the reader stops. */
  lines: string[] = [];
  /** Table rows, header first. Empty for every other kind. */
  rows: MdRow[] = [];
  /** Bullet or number drawn in front of a list item. */
  marker: string = '';
  /** Heading level, 1 to 6. */
  depth: number = 0;
  /** List nesting, 0 to 2. Source indents deeper than that share level 2. */
  indent: number = 0;
  /** Task list state: 0 not a task, 1 open, 2 done. Drawn as a box, never a glyph. */
  task: number = 0;
  /** Columns in the delimiter row; the view compares this to the bucket's grid limit. */
  columns: number = 0;
}

/**
 * Content identities for ArkUI ForEach. Length-only keys let a streamed 'aa' →
 * 'bb', a new emphasis span or a changed table alignment reuse the old subtree.
 * Length-prefixed atoms keep these signatures unambiguous without JSON encoding.
 */
export class MdKey {
  private static atom(text: string): string {
    return `${text.length}:${text}`;
  }

  private static runs(items: MdRun[]): string {
    let out = '';
    for (const run of items) {
      out += MdKey.run(run);
    }
    return out;
  }

  static run(run: MdRun): string {
    const flags = (run.bold ? 1 : 0) | (run.italic ? 2 : 0) | (run.strike ? 4 : 0)
      | (run.link ? 8 : 0) | (run.code ? 16 : 0) | (run.caret ? 32 : 0);
    return `r${MdKey.atom(run.text)}${flags}`;
  }

  static cell(cell: MdCell): string {
    return `c${MdKey.atom(cell.align)}${MdKey.runs(cell.runs)}`;
  }

  static row(row: MdRow): string {
    let out = row.head ? 'h' : 'b';
    for (const cell of row.cells) {
      out += MdKey.cell(cell);
    }
    return out;
  }

  static block(block: MdBlock, index: number, bp: string): string {
    let out = `${index}:${block.kind}:${block.depth}:${block.marker}:${block.indent}:`
      + `${block.task}:${block.columns}:${MdKey.atom(bp)}`;
    out += MdKey.runs(block.runs);
    for (const line of block.lines) {
      out += `l${MdKey.atom(line)}`;
    }
    for (const row of block.rows) {
      out += `w${MdKey.row(row)}`;
    }
    return out;
  }
}

/** List marker plus how much of the line it consumed. */
class MarkerInfo {
  found: boolean = false;
  text: string = '';
  cut: number = 0;
  indent: number = 0;
  task: number = 0;
}

/** A table plus how many source lines it consumed, so the parser can skip them. */
class TableHit {
  block: MdBlock = new MdBlock();
  taken: number = 0;
}

export class Markdown {
  /**
   * GFM backslash escapes only ASCII punctuation. Escaping anything (the old
   * behaviour) ate the separator of every Windows path the desktop puts in
   * tool output and in its own attachment notices: `C:\Users\x` rendered as
   * `C:Usersx`. The desktop's react-markdown keeps `\U`, so this is parity.
   */
  private static readonly ESCAPABLE: string = '!"#$%&\'()*+,-./:;<=>?@[\\]^_`{|}~';
  /** Malformed nested links stay literal instead of recursing without a bound. */
  private static readonly MAX_INLINE_DEPTH: number = 32;

  private static isEscapable(c: string): boolean {
    return c.length === 1 && Markdown.ESCAPABLE.indexOf(c) >= 0;
  }

  static parse(src: string): MdBlock[] {
    const out: MdBlock[] = [];
    const para: string[] = [];
    /** Indents of the list levels still open, so a sub-item can find its depth. */
    const levels: number[] = [];
    let code: string[] | undefined = undefined;
    let fenceSize: number = 0;
    const lines: string[] = src.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const raw: string = lines[i];
      const line: string = Markdown.rtrim(raw);
      if (code !== undefined) {
        if (Markdown.closesFence(line, fenceSize)) {
          out.push(Markdown.codeBlock(code));
          code = undefined;
          fenceSize = 0;
        } else {
          code.push(raw);
        }
        continue;
      }
      fenceSize = Markdown.fenceSize(line);
      if (fenceSize > 0) {
        Markdown.flushPara(out, para);
        levels.length = 0;
        code = [];
        continue;
      }
      if (line.length === 0) {
        // A blank line between two items keeps one list; one after a paragraph ends it.
        if (para.length > 0) {
          levels.length = 0;
        }
        Markdown.flushPara(out, para);
        continue;
      }
      const depth: number = Markdown.headingDepth(line);
      if (depth > 0) {
        Markdown.flushPara(out, para);
        levels.length = 0;
        const block = new MdBlock();
        block.kind = MdKind.head;
        block.depth = depth;
        block.runs = Markdown.inline(Markdown.trim(line.substring(depth)));
        out.push(block);
        continue;
      }
      if (Markdown.isRule(line)) {
        Markdown.flushPara(out, para);
        levels.length = 0;
        const block = new MdBlock();
        block.kind = MdKind.rule;
        out.push(block);
        continue;
      }
      const marker = Markdown.listOf(line);
      if (marker.found) {
        Markdown.flushPara(out, para);
        const block = new MdBlock();
        block.kind = MdKind.list;
        block.marker = marker.text;
        block.indent = Markdown.levelOf(levels, marker.indent);
        block.task = marker.task;
        block.runs = Markdown.inline(Markdown.trim(raw.substring(marker.cut)));
        out.push(block);
        continue;
      }
      if (Markdown.isQuote(line)) {
        Markdown.flushPara(out, para);
        levels.length = 0;
        const block = new MdBlock();
        block.kind = MdKind.quote;
        block.runs = Markdown.inline(Markdown.trim(line.substring(1)));
        out.push(block);
        continue;
      }
      const table = Markdown.tableAt(lines, i);
      if (table !== undefined) {
        Markdown.flushPara(out, para);
        levels.length = 0;
        out.push(table.block);
        i += table.taken - 1;
        continue;
      }
      para.push(line);
    }
    Markdown.flushPara(out, para);
    // A stream caught inside a fence still shows as code, not as stray backticks.
    if (code !== undefined) {
      out.push(Markdown.codeBlock(code));
    }
    return out;
  }

  static inline(src: string): MdRun[] {
    const out: MdRun[] = [];
    Markdown.scan(src, out, false, false, false, false, false, 0);
    return out;
  }

  private static scan(s: string, out: MdRun[], bold: boolean, italic: boolean,
    strike: boolean, link: boolean, code: boolean, depth: number): void {
    if (depth >= Markdown.MAX_INLINE_DEPTH) {
      Markdown.emit(out, s, bold, italic, strike, link, code);
      return;
    }
    let text: string = '';
    let i: number = 0;
    // All '[' before the next ']' share that close. Remember it so malformed
    // input such as '[' repeated ten thousand times scans the tail only once.
    let sharedClose: number = -1;
    let closeMissing: boolean = false;
    let sharedStop: number = -1;
    let stopMissing: boolean = false;
    while (i < s.length) {
      const c: string = s.charAt(i);
      if (c === '\\' && i + 1 < s.length && Markdown.isEscapable(s.charAt(i + 1))) {
        text += s.charAt(i + 1);
        i += 2;
        continue;
      }
      if (c === '`') {
        const end: number = s.indexOf('`', i + 1);
        if (end > i) {
          Markdown.emit(out, text, bold, italic, strike, link, code);
          Markdown.emit(out, s.substring(i + 1, end), bold, italic, strike, link, true);
          text = '';
          i = end + 1;
          continue;
        }
      }
      if (c === '~' && s.startsWith('~~', i)) {
        const end: number = s.indexOf('~~', i + 2);
        if (end > i + 1) {
          Markdown.emit(out, text, bold, italic, strike, link, code);
          text = '';
          Markdown.scan(s.substring(i + 2, end), out, bold, italic, true, link, code, depth + 1);
          i = end + 2;
          continue;
        }
      }
      if (c === '*' && s.startsWith('**', i)) {
        const end: number = s.indexOf('**', i + 2);
        if (end > i + 1) {
          Markdown.emit(out, text, bold, italic, strike, link, code);
          text = '';
          Markdown.scan(s.substring(i + 2, end), out, true, italic, strike, link, code, depth + 1);
          i = end + 2;
          continue;
        }
      }
      if (c === '*') {
        const end: number = s.indexOf('*', i + 1);
        if (end > i) {
          Markdown.emit(out, text, bold, italic, strike, link, code);
          text = '';
          Markdown.scan(s.substring(i + 1, end), out, bold, true, strike, link, code, depth + 1);
          i = end + 1;
          continue;
        }
      }
      if (c === '_' && Markdown.atEdge(s, i - 1)) {
        const end: number = s.indexOf('_', i + 1);
        if (end > i && Markdown.atEdge(s, end + 1)) {
          Markdown.emit(out, text, bold, italic, strike, link, code);
          text = '';
          Markdown.scan(s.substring(i + 1, end), out, bold, true, strike, link, code, depth + 1);
          i = end + 1;
          continue;
        }
      }
      if (c === '[' && !closeMissing) {
        if (sharedClose < i) {
          sharedClose = s.indexOf(']', i + 1);
          if (sharedClose < 0) {
            closeMissing = true;
          }
          sharedStop = -1;
          stopMissing = false;
        }
        const close: number = sharedClose;
        if (close > i && s.charAt(close + 1) === '(' && !stopMissing) {
          if (sharedStop < close) {
            sharedStop = s.indexOf(')', close + 2);
            if (sharedStop < 0) {
              stopMissing = true;
            }
          }
          const stop: number = sharedStop;
          if (stop > close) {
            Markdown.emit(out, text, bold, italic, strike, link, code);
            text = '';
            Markdown.scan(s.substring(i + 1, close), out, bold, italic, strike, true, code, depth + 1);
            i = stop + 1;
            sharedClose = -1;
            sharedStop = -1;
            stopMissing = false;
            continue;
          }
        }
      }
      text += c;
      i += 1;
    }
    Markdown.emit(out, text, bold, italic, strike, link, code);
  }

  private static emit(out: MdRun[], text: string, bold: boolean, italic: boolean,
    strike: boolean, link: boolean, code: boolean): void {
    if (text.length === 0) {
      return;
    }
    const run = new MdRun();
    run.text = text;
    run.bold = bold;
    run.italic = italic;
    run.strike = strike;
    run.link = link;
    run.code = code;
    out.push(run);
  }

  private static codeBlock(lines: string[]): MdBlock {
    const block = new MdBlock();
    block.kind = MdKind.code;
    block.lines = lines;
    return block;
  }

  private static flushPara(out: MdBlock[], para: string[]): void {
    if (para.length === 0) {
      return;
    }
    const block = new MdBlock();
    block.runs = Markdown.inline(para.join('\n'));
    out.push(block);
    para.length = 0;
  }

  /** Opening fences may carry a language; only the run of backticks matters. */
  private static fenceSize(line: string): number {
    const t: string = Markdown.ltrim(line);
    let n: number = 0;
    while (n < t.length && t.charAt(n) === '`') {
      n += 1;
    }
    return n >= 3 ? n : 0;
  }

  /** A closing fence is at least as long as its opener and has no info string. */
  private static closesFence(line: string, size: number): boolean {
    if (size <= 0) {
      return false;
    }
    const t: string = Markdown.ltrim(line);
    let n: number = 0;
    while (n < t.length && t.charAt(n) === '`') {
      n += 1;
    }
    return n >= size && Markdown.trim(t.substring(n)).length === 0;
  }

  private static isRule(line: string): boolean {
    const t: string = Markdown.trim(line);
    if (t.length < 3) {
      return false;
    }
    const c: string = t.charAt(0);
    if (c !== '-' && c !== '*' && c !== '_') {
      return false;
    }
    for (let i = 1; i < t.length; i++) {
      if (t.charAt(i) !== c) {
        return false;
      }
    }
    return true;
  }

  private static isQuote(line: string): boolean {
    return Markdown.ltrim(line).startsWith('>');
  }

  /**
   * Past this even the stacked card stops being a table and stays literal text.
   * A thirteen-field record is a data dump, and rendering it as thirteen label
   * lines hides that from the reader instead of fixing it. The desktop has the
   * same table on a wider canvas, so the difference is space, not rules.
   */
  private static readonly HARD_COLS: number = 12;
  /** Bubble width asks this on every render; keep only the most recent answer. */
  private static tableSrc: string | undefined = undefined;
  private static tableValue: boolean = false;

  /**
   * Whether this text holds a table, asked by a bubble before it lays itself out.
   * A grid can only divide a width it is given, and a bubble that sizes to its
   * content gives none, so the caller has to know to stop sizing to content.
   */
  static hasTable(src: string): boolean {
    if (Markdown.tableSrc === src) {
      return Markdown.tableValue;
    }
    const lines: string[] = src.split('\n');
    let fenceSize: number = 0;
    for (let i = 0; i + 1 < lines.length; i++) {
      const line: string = Markdown.rtrim(lines[i]);
      if (fenceSize > 0) {
        if (Markdown.closesFence(line, fenceSize)) {
          fenceSize = 0;
        }
        continue;
      }
      fenceSize = Markdown.fenceSize(line);
      if (fenceSize > 0) {
        continue;
      }
      if (Markdown.isRow(line) && Markdown.isDelimiter(lines[i + 1])) {
        Markdown.tableSrc = src;
        Markdown.tableValue = true;
        return true;
      }
    }
    Markdown.tableSrc = src;
    Markdown.tableValue = false;
    return false;
  }

  /**
   * A GFM table is a piped row over a delimiter row (`| --- | :-: |`) plus piped
   * rows below it. Requiring the delimiter is what keeps a sentence that merely
   * contains a '|' out of this branch, and requiring the leading '|' keeps a
   * 'a | b' prose fragment out too.
   */
  private static tableAt(lines: string[], at: number): TableHit | undefined {
    if (at + 1 >= lines.length) {
      return undefined;
    }
    const head: string[] | undefined = Markdown.rowCells(lines[at]);
    const marks: string[] | undefined = Markdown.delimiterCells(lines[at + 1]);
    if (head === undefined || marks === undefined) {
      return undefined;
    }
    const block = new MdBlock();
    block.kind = MdKind.table;
    block.columns = marks.length;
    block.rows = [Markdown.rowOf(head, marks, true)];
    let next: number = at + 2;
    while (next < lines.length && Markdown.isRow(lines[next])) {
      block.rows.push(Markdown.rowOf(Markdown.splitCells(lines[next]), marks, false));
      next += 1;
    }
    const hit = new TableHit();
    hit.block = block;
    hit.taken = next - at;
    return hit;
  }

  /** The column count comes from the delimiter row; extras drop, gaps stay empty. */
  private static rowOf(cells: string[], marks: string[], head: boolean): MdRow {
    const row = new MdRow();
    row.head = head;
    for (let i = 0; i < marks.length; i++) {
      const cell = new MdCell();
      cell.align = Markdown.alignOf(marks[i]);
      cell.runs = Markdown.inline(i < cells.length ? cells[i] : '');
      row.cells.push(cell);
    }
    return row;
  }

  private static rowCells(line: string): string[] | undefined {
    const t: string = Markdown.trim(line);
    if (!t.startsWith('|')) {
      return undefined;
    }
    const cells: string[] = Markdown.splitCells(t);
    return cells.length > 1 ? cells : undefined;
  }

  private static delimiterCells(line: string): string[] | undefined {
    const cells: string[] | undefined = Markdown.rowCells(line);
    if (cells === undefined || cells.length < 2 || cells.length > Markdown.HARD_COLS) {
      return undefined;
    }
    for (const cell of cells) {
      if (!Markdown.isDashCell(cell)) {
        return undefined;
      }
    }
    return cells;
  }

  private static isRow(line: string): boolean {
    return Markdown.rowCells(line) !== undefined;
  }

  private static isDelimiter(line: string): boolean {
    return Markdown.delimiterCells(line) !== undefined;
  }

  /** A delimiter cell is dashes with optional colons on either end. */
  private static isDashCell(cell: string): boolean {
    const t: string = Markdown.trim(cell);
    if (t.indexOf('-') < 0) {
      return false;
    }
    for (let i = 0; i < t.length; i++) {
      const c: string = t.charAt(i);
      if (c !== '-' && c !== ':') {
        return false;
      }
    }
    return true;
  }

  private static alignOf(mark: string): string {
    const t: string = Markdown.trim(mark);
    const left: boolean = t.startsWith(':');
    const right: boolean = t.endsWith(':');
    if (left && right) {
      return MdAlign.center;
    }
    return right ? MdAlign.right : '';
  }

  /** Split a piped line into trimmed cells. An escaped '|' stays inside its cell. */
  private static splitCells(line: string): string[] {
    const t: string = Markdown.trim(line);
    const body: string = t.endsWith('|') ? t.substring(0, t.length - 1) : t;
    const out: string[] = [];
    let cur: string = '';
    for (let i = 1; i < body.length; i++) {
      const c: string = body.charAt(i);
      if (c === '\\' && body.charAt(i + 1) === '|') {
        cur += '|';
        i += 1;
        continue;
      }
      if (c === '|') {
        out.push(Markdown.trim(cur));
        cur = '';
        continue;
      }
      cur += c;
    }
    out.push(Markdown.trim(cur));
    return out;
  }

  private static headingDepth(line: string): number {
    const t: string = Markdown.ltrim(line);
    let n: number = 0;
    while (n < t.length && t.charAt(n) === '#') {
      n += 1;
    }
    if (n === 0 || n > 6) {
      return 0;
    }
    return t.charAt(n) === ' ' ? n : 0;
  }

  /**
   * Which nesting level a list line sits at, read off the indents still open. The
   * first item of a list sets the base, so a list whose author indents every line
   * by four still starts at level 0 instead of hanging one step in from the margin.
   * Beyond that the step size does not matter: two spaces and four both mean one
   * level down, because what the reader needs is "this belongs to the line above".
   * Two levels is the most a 258vp bubble can pay for, so deeper folds into level 2.
   */
  private static levelOf(open: number[], indent: number): number {
    // A line left of the first item starts a new list. Keeping the old base would
    // make the next small indent look nested under an item that already ended.
    if (open.length === 0 || indent < open[0]) {
      open.length = 0;
      open.push(indent);
      return 0;
    }
    while (open.length > 1 && open[open.length - 1] > indent) {
      open.pop();
    }
    if (indent > open[open.length - 1]) {
      open.push(indent);
    }
    return open.length - 1 > 2 ? 2 : open.length - 1;
  }

  private static listOf(line: string): MarkerInfo {
    const info = new MarkerInfo();
    const t: string = Markdown.ltrim(line);
    if (t.length < 2) {
      return info;
    }
    info.indent = line.length - t.length;
    const c: string = t.charAt(0);
    if ((c === '-' || c === '*' || c === '+') && t.charAt(1) === ' ') {
      info.found = true;
      info.text = '•';
      info.cut = info.indent + 2;
      Markdown.taskOf(t, info);
      return info;
    }
    let i: number = 0;
    while (i < t.length && Markdown.digit(t.charAt(i))) {
      i += 1;
    }
    if (i > 0 && t.charAt(i) === '.' && t.charAt(i + 1) === ' ') {
      info.found = true;
      info.text = `${t.substring(0, i)}.`;
      info.cut = info.indent + i + 2;
    }
    return info;
  }

  /**
   * '- [ ]' and '- [x]': the brackets leave the text and the box takes the bullet's
   * place. It is drawn, not typed, because this device's font has no glyphs in that
   * range. '- [ ]text' with no space still works: the outer trim eats what follows.
   */
  private static taskOf(body: string, info: MarkerInfo): void {
    if (body.length < 5 || body.charAt(2) !== '[') {
      return;
    }
    const mark: string = body.charAt(3);
    if (body.charAt(4) !== ']' || (mark !== ' ' && mark !== 'x' && mark !== 'X')) {
      return;
    }
    info.task = mark === ' ' ? 1 : 2;
    info.cut += 3;
  }

  /** True for a position that opens or closes a word: edge, space or punctuation. */
  private static atEdge(s: string, at: number): boolean {
    if (at < 0 || at >= s.length) {
      return true;
    }
    const c: string = s.charAt(at);
    return c === ' ' || c === '\n' || c === '\t' || c === '(' || c === ')' ||
      c === '[' || c === ']' || c === '，' || c === '。' || c === '；' || c === '：';
  }

  private static digit(c: string): boolean {
    return c >= '0' && c <= '9';
  }

  private static trim(s: string): string {
    return Markdown.rtrim(Markdown.ltrim(s));
  }

  private static ltrim(s: string): string {
    let i: number = 0;
    while (i < s.length && Markdown.space(s.charAt(i))) {
      i += 1;
    }
    return s.substring(i);
  }

  private static rtrim(s: string): string {
    let i: number = s.length;
    while (i > 0 && Markdown.space(s.charAt(i - 1))) {
      i -= 1;
    }
    return s.substring(0, i);
  }

  private static space(c: string): boolean {
    return c === ' ' || c === '\t' || c === '\r';
  }
}
