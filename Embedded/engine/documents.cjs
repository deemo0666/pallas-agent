// A PDF the read tool opens reads as the text of its pages (patches/ios-read-pdf.diff asks here). The phone's
// Linux has no PDF tools and the engine's Office converter cannot run without JIT, so the app extracts the text
// layer with PDFKit (EmbeddedEngine.swift, documentRequest). Only the path and the pages cross the pipe.
const fs = require('node:fs');
const { randomUUID } = require('node:crypto');
const P = require('./prompts/documents.cjs');

// A PDF's header may follow a little junk, within its first 1024 bytes; a file named .pdf may have that.
// Any other file must start with the header, so a text file that mentions %PDF- still reads as text.
function isPdf(path) {
  let descriptor;
  try {
    descriptor = fs.openSync(path, 'r');
    const head = Buffer.alloc(1024);
    const length = fs.readSync(descriptor, head, 0, head.length, 0);
    const at = head.subarray(0, length).indexOf('%PDF-');
    return at === 0 || (at > 0 && /\.pdf$/i.test(path));
  } catch {
    return false;
  } finally {
    if (descriptor !== undefined) fs.closeSync(descriptor);
  }
}

exports.install = function install(send) {
  const pending = new Map();
  // Paging through one long PDF reads it again for every window: the last few texts are kept.
  const recent = new Map();

  function request(path, signal) {
    const id = randomUUID();
    signal?.throwIfAborted();
    return new Promise((resolve, reject) => {
      const abort = () => finish(signal.reason ?? new Error('aborted'));
      const timer = setTimeout(() => finish(new Error(P.timedOut)), 120000);
      function finish(error, pages) {
        if (!pending.delete(id)) return;
        clearTimeout(timer);
        signal?.removeEventListener('abort', abort);
        if (error) reject(error); else resolve(pages);
      }
      pending.set(id, finish);
      signal?.addEventListener('abort', abort, { once: true });
      try { send({ documentRequest: id, path }); }
      catch (error) { finish(error); }
    });
  }

  globalThis[Symbol.for('dsh.ios.documentText')] = async (path, signal) => {
    if (!isPdf(path)) return undefined;
    const { size, mtimeMs } = fs.statSync(path);
    const key = `${path}\0${size}\0${mtimeMs}`;
    if (recent.has(key)) return recent.get(key);
    const pages = await request(path, signal);
    const text = pages.length === 1 ? pages[0].trim()
      : pages.map((page, index) => P.page(index + 1, pages.length) + '\n' + page.trim()).join('\n\n');
    recent.set(key, text);
    if (recent.size > 4) recent.delete(recent.keys().next().value);
    return text;
  };

  globalThis[Symbol.for('dsh.ios.documentTool')] = ctx => {
    ctx.systemPrompt.section({
      name: 'tool:read-pdf',
      order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
      text: ({ scope }) => (ctx.tools.get('read', scope) ? P.system : ''),
    });
  };

  return reply => {
    if (!reply || typeof reply !== 'object' || typeof reply.documentReply !== 'string') return;
    const finish = pending.get(reply.documentReply);
    if (!finish) return;
    if (typeof reply.error === 'string') finish(new Error(reply.error));
    else if (Array.isArray(reply.pages) && reply.pages.every(page => typeof page === 'string')) finish(null, reply.pages);
    else finish(new Error(P.unreadable));
  };
};
