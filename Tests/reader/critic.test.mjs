// CriticMarkup reader regressions, using the same scripts as the reading view.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const web = path.join(path.dirname(fileURLToPath(import.meta.url)), '../../Resources/web');
const stub = () => new Proxy(function () {}, {
  get: (t, k) => k === Symbol.toPrimitive ? () => 0 : k === 'length' ? 0 : stub(),
  apply: () => stub(), construct: () => stub(),
});
const listeners = {};
const posted = [];
const baseDocument = stub();
const document = new Proxy(function () {}, {
  get: (t, k) => k === 'addEventListener' ? (name, fn) => { (listeners[name] ||= []).push(fn); } : baseDocument[k],
  apply: () => stub(),
});
const window = {
  innerHeight: 800, innerWidth: 1000, scrollY: 0,
  addEventListener() {}, scrollTo() {},
  webkit: { messageHandlers: { onyx: { postMessage: m => posted.push(m) } } },
};
const ctx = vm.createContext({
  window, document, console, setTimeout, clearTimeout, requestAnimationFrame: f => setTimeout(f, 0),
  getComputedStyle: () => stub(), NodeFilter: { SHOW_COMMENT: 128 },
  ResizeObserver: class { observe() {} }, MutationObserver: class { observe() {} },
});
ctx.self = ctx.globalThis = ctx;
Object.assign(window, { document });
for (const f of ['marked.js', 'marked-footnote.js', 'katex/katex.min.js', 'math.js', 'typeset.js', 'reader.js']) {
  vm.runInContext(fs.readFileSync(path.join(web, f), 'utf8'), ctx, { filename: f });
  if (f !== 'reader.js') {
    Object.assign(ctx, window);
    for (const k of ['marked', 'markedFootnote', 'katex', 'OnyxMath']) if (ctx[k]) window[k] = ctx[k];
  }
}

const render = md => window.Onyx._html(md).replace(/<!--L\d+:\d+-->/g, '');
const clean = out => out.replace(/<span class="critic-actions".*?<\/span>/g, '');
const html = md => clean(render(md));
const t = String.fromCharCode(96);

function actions(out) {
  return [...out.matchAll(/<button type="button" class="critic-accept" data-id="(\d+)" data-occ="(\d+)">/g)].map(m => {
    posted.length = 0;
    const button = { dataset: { id: m[1], occ: m[2] } };
    const event = {
      target: { closest: selector => selector === 'button.critic-accept' ? button : null },
      preventDefault() {},
    };
    for (const fn of listeners.click || []) fn(event);
    const message = posted.find(p => p.type === 'critic');
    assert.ok(message, 'Accept sends the source proposal');
    return { raw: message.raw, occ: message.occ };
  });
}

test('CriticMarkup spans multiple links, inline code and parentheses', () => {
  const content = 'Pages [One (' + t + 'example.com/one' + t + ')](https://example.com/one), [Two](https://example.com/A_(b)) (lists ' + t + 'mail@example.com' + t + '); ';
  const raw = '{++' + content + '++}';
  const out = render('- **Accounts:** ' + raw + '[Following](https://example.org)');
  assert.match(clean(out), /<span class="critic critic-add"><ins>Pages <a class="external-link" href="https:\/\/example.com\/one">One \(<code>example.com\/one<\/code>\)<\/a>, <a class="external-link" href="https:\/\/example.com\/A_\(b\)">Two<\/a> \(lists <code>mail@example.com<\/code>\); <\/ins><\/span><a class="external-link" href="https:\/\/example.org">Following<\/a>/);
  assert.deepEqual(actions(out), [{ raw, occ: 0 }]);
});

test('malformed CriticMarkup stays literal and does not swallow later proposals', () => {
  const bad = '{~~old~>new++}';
  const out = html(bad + ' and {~~before~>after~~} {++added++}');
  assert.match(out, /\{~~old~&gt;new\+\+\}/);
  assert.match(out, /<del>before<\/del><ins>after<\/ins>/);
  assert.match(out, /<ins>added<\/ins>/);
  assert.equal((out.match(/class="critic /g) || []).length, 2);
});

test('CriticMarkup renders across paragraphs, lists, quotes and headings', () => {
  const cases = [
    ['{++first\n\nsecond++}', ['first', 'second']],
    ['- {++first\n- second++}', ['first', 'second']],
    ['> {++first\n>\n> second++}', ['first', 'second']],
    ['{++# Heading\n\nbody++}', ['Heading', 'body']],
    ['{++\n- first\n- second\n++}', ['first', 'second']],
    ['{++first\r\n\r\nsecond++}', ['first', 'second']],
  ];
  for (const [raw, parts] of cases) {
    const out = render(raw);
    for (const part of parts) assert.ok(clean(out).includes('<ins>' + part + '</ins>'), raw + '\n' + out);
    assert.doesNotMatch(out, /\{\+\+|\+\+\}/);
    assert.deepEqual(actions(out), [{ raw: raw.replace(/^(?:- |> )/, ''), occ: 0 }], raw);
  }
  const sub = html('{~~old\n\nparagraph~>new\n\nparagraph~~}');
  assert.equal((sub.match(/<del>/g) || []).length, 2);
  assert.equal((sub.match(/<ins>/g) || []).length, 2);
  assert.match(html('{++# Heading\n\nbody++}'), /<h1><span class="critic critic-add"><ins>Heading<\/ins><\/span><\/h1>/);
});

test('CriticMarkup overlapping other inline formatting renders balanced fragments', () => {
  assert.equal(html('**bold {++added** more++}').trim(),
    '<p><strong>bold <span class="critic critic-add"><ins>added</ins></span></strong><span class="critic critic-add"><ins> more</ins></span></p>');
  assert.match(html('==before {==highlight==} after=='),
    /<mark>before <span class="critic critic-mark"><mark class="critic-hl">highlight<\/mark><\/span> after<\/mark>/);
  assert.match(html('[[Note|{++alias++}]]'),
    /<a class="internal-link"[^>]*><span class="critic critic-add"><ins>alias<\/ins><\/span><\/a>/);
  assert.match(html('[a {++b](https://example.com) c++}'),
    /<a class="external-link" href="https:\/\/example.com">a <span class="critic critic-add"><ins>b<\/ins><\/span><\/a>/);
});

test('nested and adjacent CriticMarkup and attached comments', () => {
  const nested = html('{++outer {++inner++} end++}{--removed--}');
  assert.match(nested, /<ins>outer <span class="critic critic-add"><ins>inner<\/ins><\/span> end<\/ins>/);
  assert.match(nested, /<del>removed<\/del>/);
  assert.doesNotMatch(nested, /\{\+\+|\+\+\}/);

  const raw = '{++first\n\n{--second--}++}{>>comment<<}';
  const out = render(raw + '{==third==}');
  assert.match(clean(out), /<del>second<\/del>/);
  assert.match(clean(out), /<span class="critic-note">comment<\/span>/);
  assert.deepEqual(actions(out).map(a => a.raw), [raw, '{--second--}', '{==third==}']);
});

test('reader actions preserve original source after Markdown and math preprocessing', () => {
  const cases = [
    ['{++cost $x$ here++}', '{++cost $x$ here++}'],
    ['{~~$x$~>$$y$$~~}', '{~~$x$~>$$y$$~~}'],
    ['> {++first\n> second++}', '{++first\n> second++}'],
    ['- {++first\n  second++}', '{++first\n  second++}'],
    ['{++first\r\nsecond++}', '{++first\r\nsecond++}'],
    ['| a | b |\n|---|---|\n| {++x \\| y++} | z |', '{++x \\| y++}'],
  ];
  for (const [md, raw] of cases) {
    const out = render(md);
    assert.deepEqual(actions(out).map(a => a.raw), [raw], md + '\n' + out);
    assert.doesNotMatch(out, /ONYXMATH/);
  }
  const duplicate = '{++same++}';
  assert.deepEqual(actions(render(duplicate + ' ' + duplicate)), [
    { raw: duplicate, occ: 0 }, { raw: duplicate, occ: 1 },
  ]);
});

test('CriticMarkup remains literal inside code, titles and escaped syntax', () => {
  const fence = t.repeat(3);
  const out = html(fence + '\n{++fenced++}\n' + fence + '\n\n    {++indented++}\n\n' + t + '{--inline--}' + t + '\n\n\\{++escaped++}');
  assert.match(out, /<pre><code[^>]*>\{\+\+indented\+\+\}/);
  assert.match(out, /<code[^>]*>\{\+\+fenced\+\+\}<\/code>/);
  assert.match(out, /<code>\{--inline--\}<\/code>/);
  assert.match(out, /<p>\{\+\+escaped\+\+\}<\/p>/);
  assert.doesNotMatch(out, /class="critic /);

  const title = html('[link](https://example.com "title {++literal++}")');
  assert.match(title, /title="title \{\+\+literal\+\+\}"/);

  const content = '{++before ' + t + '++} {--literal--}' + t + ' after++}';
  assert.match(html(content), /<code>\+\+\} \{--literal--\}<\/code> after<\/ins>/);

  const mixed = render('    {++literal duplicate++}\n\n{++literal duplicate++}');
  assert.match(mixed, /<pre><code[^>]*>\{\+\+literal duplicate\+\+\}/);
  assert.deepEqual(actions(mixed), [{ raw: '{++literal duplicate++}', occ: 0 }]);
});

test('CriticMarkup fallback also works in embedded fragments', () => {
  const out = window.Onyx.fragment('{--first\n\nsecond--}', { preview: true });
  assert.match(out, /<p><span class="critic critic-del"><del>first<\/del><\/span><\/p>/);
  assert.match(out, /<p><span class="critic critic-del"><del>second<\/del><\/span><\/p>/);
  assert.doesNotMatch(out, /critic-accept/);
});
