import { describe, expect, it } from '@ohos/hypium';
import { MdBlock, MdCell, MdKey, MdKind, MdRow, MdRun, Markdown } from '../../../main/ets/ui/chat/Markdown';

export function markdownSuite(): void {
  describe('Markdown', () => {
    it('keeps a header-only table visible to the view', 0, () => {
      const blocks = Markdown.parse('| A | B | C | D |\n| --- | --- | --- | --- |');
      expect(blocks.length).assertEqual(1);
      expect(blocks[0].kind).assertEqual(MdKind.table);
      expect(blocks[0].columns).assertEqual(4);
      expect(blocks[0].rows.length).assertEqual(1);
    });

    it('reads table rows and delimiter column count', 0, () => {
      const blocks = Markdown.parse('| A | B |\n| --- | --- |\n| 1 | 2 |');
      expect(blocks[0].columns).assertEqual(2);
      expect(blocks[0].rows.length).assertEqual(2);
      expect(blocks[0].rows[0].head).assertTrue();
      expect(blocks[0].rows[1].cells[1].runs[0].text).assertEqual('2');
    });

    it('resets the list base after a line returns to the left', 0, () => {
      const blocks = Markdown.parse('    - parent\n  - top\n   - child');
      expect(blocks.length).assertEqual(3);
      expect(blocks[0].indent).assertEqual(0);
      expect(blocks[1].indent).assertEqual(0);
      expect(blocks[2].indent).assertEqual(1);
    });

    it('recognises task state without changing the text', 0, () => {
      const blocks = Markdown.parse('- [x] done\n- [ ] open');
      expect(blocks[0].task).assertEqual(2);
      expect(blocks[1].task).assertEqual(1);
      expect(blocks[0].runs[0].text).assertEqual('done');
    });

    it('keeps more than twelve columns as literal text', 0, () => {
      const twelve = `${'| H '.repeat(12)}\n${'| --- '.repeat(12)}`;
      const thirteen = `${'| H '.repeat(13)}\n${'| --- '.repeat(13)}`;
      expect(Markdown.parse(twelve)[0].kind).assertEqual(MdKind.table);
      expect(Markdown.parse(thirteen)[0].kind).assertEqual(MdKind.para);
    });

    it('keeps a long run of unclosed brackets literal', 0, () => {
      const source = '['.repeat(20000);
      const started = Date.now();
      const runs = Markdown.inline(source);
      const elapsed = Date.now() - started;
      expect(runs.length).assertEqual(1);
      expect(runs[0].text).assertEqual(source);
      console.info(`PERF markdown_unclosed_brackets chars=20000 ms=${elapsed}`);
    });

    it('carries link and emphasis flags through nested inline parsing', 0, () => {
      const runs = Markdown.inline('[**x**](u)');
      expect(runs.length).assertEqual(1);
      expect(runs[0].text).assertEqual('x');
      expect(runs[0].bold).assertTrue();
      expect(runs[0].link).assertTrue();
    });

    it('carries all inline flags through five nested layers', 0, () => {
      const runs = Markdown.inline('[~~**_`x`_**~~](u)');
      expect(runs.length).assertEqual(1);
      expect(runs[0].text).assertEqual('x');
      expect(runs[0].bold).assertTrue();
      expect(runs[0].italic).assertTrue();
      expect(runs[0].strike).assertTrue();
      expect(runs[0].link).assertTrue();
      expect(runs[0].code).assertTrue();
    });

    it('keeps deeply nested link-shaped input bounded and readable', 0, () => {
      const source = `${'['.repeat(40)}x${'](u)'.repeat(40)}`;
      const runs = Markdown.inline(source);
      expect(runs.length).assertEqual(2);
      expect(runs[0].text).assertEqual(`${'['.repeat(39)}x`);
      expect(runs[0].link).assertTrue();
      expect(runs[1].text).assertEqual('](u)'.repeat(39));
      expect(runs[1].link).assertFalse();
    });

    it('scans a shared missing link stop only once', 0, () => {
      const source = `${'['.repeat(20000)}x](`;
      const runs = Markdown.inline(source);
      expect(runs.length).assertEqual(1);
      expect(runs[0].text).assertEqual(source);
    });

    it('does not treat table text or an info string as a closing fence', 0, () => {
      const source = '````ts\n| A | B |\n| --- | --- |\n```\n````not-close\n````';
      const blocks = Markdown.parse(source);
      expect(blocks.length).assertEqual(1);
      expect(blocks[0].kind).assertEqual(MdKind.code);
      expect(blocks[0].lines.length).assertEqual(4);
      expect(Markdown.hasTable(source)).assertFalse();
      expect(Markdown.hasTable(source)).assertFalse();
    });

    it('still detects a real table after a fenced example', 0, () => {
      const source = '```\n| A | B |\n| --- | --- |\n```\n| C | D |\n| --- | --- |';
      expect(Markdown.hasTable(source)).assertTrue();
      expect(Markdown.parse(source)[1].kind).assertEqual(MdKind.table);
    });

    it('changes run and block keys when equal-length text changes', 0, () => {
      const a = new MdRun();
      const b = new MdRun();
      a.text = 'aa';
      b.text = 'bb';
      const first = new MdBlock();
      const second = new MdBlock();
      first.runs = [a];
      second.runs = [b];
      expect(MdKey.run(a) === MdKey.run(b)).assertFalse();
      expect(MdKey.block(first, 0, 'xs') === MdKey.block(second, 0, 'xs')).assertFalse();
    });

    it('includes every inline style and the caret in run keys', 0, () => {
      const keys: string[] = [];
      const flags: string[] = ['bold', 'italic', 'strike', 'link', 'code', 'caret'];
      for (const flag of flags) {
        const run = new MdRun();
        run.text = 'x';
        if (flag === 'bold') { run.bold = true; }
        if (flag === 'italic') { run.italic = true; }
        if (flag === 'strike') { run.strike = true; }
        if (flag === 'link') { run.link = true; }
        if (flag === 'code') { run.code = true; }
        if (flag === 'caret') { run.caret = true; }
        keys.push(MdKey.run(run));
      }
      expect(new Set(keys).size).assertEqual(flags.length);
    });

    it('changes a cell key when only alignment changes', 0, () => {
      const left = new MdCell();
      const right = new MdCell();
      left.align = '';
      right.align = 'r';
      expect(MdKey.cell(left) === MdKey.cell(right)).assertFalse();
    });

    it('changes row keys for same-length cell content and header state', 0, () => {
      const first = new MdRow();
      const second = new MdRow();
      const a = new MdRun();
      const b = new MdRun();
      a.text = 'aa';
      b.text = 'bb';
      const ca = new MdCell();
      const cb = new MdCell();
      ca.runs = [a];
      cb.runs = [b];
      first.cells = [ca];
      second.cells = [cb];
      expect(MdKey.row(first) === MdKey.row(second)).assertFalse();
      second.cells = [ca];
      second.head = true;
      expect(MdKey.row(first) === MdKey.row(second)).assertFalse();
    });
  });
}
