// Takes comments and indentation out of the JavaScript in an app's DSHEngine and leaves its literals in ASCII.
// V8 keeps the text of every module it has loaded, and keeps it in two bytes a character as soon as one
// of them is outside Latin-1: a single Chinese comment or curly quote doubles a file. embed.sh runs
// this last, on the app's own copy, because it still applies patches there and copies Embedded/engine in.
//
// Tokens and line breaks stay, so a file parses to the same program and a stack trace names the same line.
// A minifier would save little more, and rewrites enough to change what Node finds a CommonJS file to export.
//
//   node Embedded/strip_engine.mjs <DSHEngine>
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { availableParallelism } from 'node:os';
import { join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMainThread, parentPort, Worker, workerData } from 'node:worker_threads';

const beyondAscii = /[^\x00-\x7f]/;
const escaped = unit => '\\u' + unit.charCodeAt(0).toString(16).padStart(4, '0');
/** A literal's text in ASCII. A character already behind a backslash takes that backslash over. */
const inAscii = text => text.replace(/\\([^])|[^\x00-\x7f]/g, (all, after) =>
  after === undefined ? escaped(all) : beyondAscii.test(after) ? escaped(after) : all);

export function strip(text, acorn) {
  const options = { ecmaVersion: 'latest', allowHashBang: true, allowReturnOutsideFunction: true,
    allowAwaitOutsideFunction: true, allowImportExportEverywhere: true };
  let tokens, tagged;
  const read = sourceType => {
    tokens = [];
    tagged = new Set();
    // What a tagged template hands its function includes the text as written: String.raw`…`.
    class Parser extends acorn.Parser {
      parseTemplate(tag) {
        const node = super.parseTemplate(tag);
        if (tag?.isTagged) for (const part of node.quasis) tagged.add(part.start);
        return node;
      }
    }
    Parser.parse(text, { ...options, sourceType, onToken: tokens });
  };
  try { read('module'); } catch { read('script'); }
  const start = /^#!.*/.exec(text)?.[0].length ?? 0;
  let out = text.slice(0, start), at = start;
  const between = end => {
    const gap = text.slice(at, end);
    // The notices of licenses that ask to stay with the code.
    const notices = /\/\*!|@license|@preserve/.test(gap) ? gap.replace(/[^\x00-\xff]/g, '?') : undefined;
    out += notices ?? ('\n'.repeat(gap.split(/\r\n|[\n\r\u2028\u2029]/).length - 1) || (gap && ' '));
  };
  // Names keep their characters: Node does not see an export whose name is escaped.
  const { eof, string, template, invalidTemplate, regexp } = acorn.tokTypes;
  const literals = new Set([string, template, invalidTemplate, regexp]);
  for (const token of tokens) {
    if (token.type === eof) break;
    between(token.start);
    const raw = text.slice(token.start, token.end);
    out += literals.has(token.type) && beyondAscii.test(raw) && !tagged.has(token.start) ? inAscii(raw) : raw;
    at = token.end;
  }
  between(text.length);
  return out;
}

const own = fileURLToPath(import.meta.url);
if (!isMainThread && workerData?.strip) {
  const { root, files } = workerData.strip;
  const acorn = createRequire(join(root, 'node_modules/x.js'))('acorn');
  const done = { before: 0, after: 0, left: [] };
  for (const path of files) {
    const text = readFileSync(path, 'utf8');
    let made = text;
    // What does not parse, Node could not load either: templates, JSX and the like.
    try { made = strip(text, acorn); } catch { done.left.push(relative(root, path)); }
    if (made !== text) writeFileSync(path, made);
    done.before += text.length;
    done.after += made.length;
  }
  parentPort.postMessage(done);
} else if (process.argv[1] && resolve(process.argv[1]) === own) {
  const root = resolve(process.argv[2]);
  // Skills are files the model reads and runs, not modules of the engine.
  const files = readdirSync(root, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && /\.[cm]?js$/.test(entry.name))
    .map(entry => join(entry.parentPath, entry.name))
    .filter(path => !/^(skills|prompts\/office-skills)\//.test(relative(root, path)));
  const count = Math.min(8, availableParallelism());
  const all = await Promise.all(Array.from({ length: count }, (_, n) => new Promise((done, failed) => {
    new Worker(own, { workerData: { strip: { root, files: files.filter((_, i) => i % count === n) } } })
      .once('message', done).once('error', failed);
  })));
  const sum = key => (all.reduce((total, part) => total + part[key], 0) / 2 ** 20).toFixed(1);
  console.log(`engine source: ${files.length} files, ${sum('before')} -> ${sum('after')} MB; not JavaScript: ${all.flatMap(part => part.left).join(', ') || 'none'}`);
}
