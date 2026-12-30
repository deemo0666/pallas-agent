// The conversation keeps a file receipt. Only a fresh user message on a compatible route gets
// a video part, after the provider has been authorized (patches/ios-video-input.diff).
const { randomUUID } = require('node:crypto');
const fs = require('node:fs/promises');
const P = require('./prompts/video-input.cjs');

// A 12 MiB export becomes 16 MiB of base64, with further copies during JSON serialization.
// Share this budget across movies. The original file has no such limit.
const MAX_BYTES = 12 * 1024 * 1024;
const HOOK = Symbol.for('dsh.ios.videoInput');

// pi-ai may concatenate adjacent text blocks. Insert each clip beside its own file handle,
// preserving the order of images, other attachments and the user's words.
function insert(payload, clips) {
  for (const clip of clips) {
    for (let i = payload.messages.length - 1; i >= 0; i--) {
      const message = payload.messages[i];
      if (message.role === 'assistant' || message.role === 'tool') break;
      if (message.role !== 'user') continue;
      const parts = typeof message.content === 'string' ? [{ type: 'text', text: message.content }] : message.content;
      const at = parts.findIndex(p => p.type === 'text' && p.text.includes(clip.handle));
      if (at < 0) continue;
      const text = parts[at].text;
      const end = text.lastIndexOf(clip.handle) + clip.handle.length;
      const added = [{ type: 'text', text: text.slice(0, end) + (clip.url ? P.included : P.unavailable) }];
      if (clip.url) added.push({ type: 'video_url', video_url: { url: clip.url } });
      if (end < text.length) added.push({ type: 'text', text: text.slice(end) });
      message.content = [...parts.slice(0, at), ...added, ...parts.slice(at + 1)];
      break;
    }
  }
  return payload;
}

exports.install = function install(send) {
  const waiting = new Map();
  const files = new WeakMap();

  // Only the attachment service can resolve a file. Never infer a path from the model's text.
  // Bind the exact projected block so simultaneous conversations cannot borrow each other's clips.
  function capture(original, projected) {
    for (let i = original.length - 1; i >= 0; i--) {
      const message = original[i];
      if (message.role === 'assistant' || message.role === 'tool') break;
      if (message.role !== 'user' || message.source?.kind !== 'user' || !message.source.rpcId) continue;
      message.content.forEach((part, index) => {
        if (part.type === 'file' && /\.(mp4|mov|m4v)$/i.test(part.attachment.name)) {
          files.set(projected[i].content[index], part.attachment);
        }
      });
    }
  }

  // The app checks the endpoint's advertised modalities, then remuxes or transcodes with
  // AVFoundation. Only file paths cross the pipe, and the app owns temporary-file cleanup.
  async function movie(model, path, maxBytes, signal) {
    const id = randomUUID();
    let timer;
    const abort = () => waiting.get(id)?.(null);
    try {
      signal.throwIfAborted();
      const reply = await new Promise(resolve => {
        waiting.set(id, resolve);
        timer = setTimeout(abort, 120000);
        signal.addEventListener('abort', abort, { once: true });
        send({ videoRequest: id, baseURL: model.baseUrl, model: model.id, path, maxBytes });
      });
      signal.throwIfAborted();
      if (!reply || reply.status === 'unavailable') return null;
      if (!reply.path) return undefined; // Text/image-only model: unchanged file behavior.
      const { size } = await fs.stat(reply.path);
      if (size <= 0 || size > maxBytes) return null;
      const bytes = await fs.readFile(reply.path, { signal });
      return bytes.length === size ? bytes : null;
    } finally {
      clearTimeout(timer);
      waiting.delete(id);
      signal.removeEventListener('abort', abort);
      send({ videoDone: id });
    }
  }

  async function prepare(options, model, resolveAttachments, signal) {
    if (model.api !== 'openai-completions' || !model.baseUrl || !/^third-party(?:-|$)/.test(options.provider) || options.purpose) return;
    const pending = new Map();
    const start = options.messages.findLastIndex(m => m.role === 'assistant' || m.role === 'tool') + 1;
    for (const message of options.messages.slice(start)) {
      for (const part of message.content) {
        const ref = files.get(part);
        if (ref) pending.set(part.text, ref);
      }
    }
    if (!pending.size) return;
    const attachments = resolveAttachments?.();
    const clips = [];
    let remaining = MAX_BYTES;
    for (const [handle, ref] of pending) {
      let bytes;
      try {
        const path = attachments?.fileHostPath(ref);
        if (path) {
          const budget = Math.floor(remaining / (pending.size - clips.length));
          bytes = await movie(model, path, budget, signal);
          if (bytes === undefined) return;
        }
      } catch {
        signal.throwIfAborted();
      }
      if (bytes) remaining -= bytes.length;
      clips.push({ handle, url: bytes && 'data:video/mp4;base64,' + bytes.toString('base64') });
    }
    return { onPayload: payload => insert(payload, clips), hasVideo: remaining < MAX_BYTES };
  }

  globalThis[HOOK] = { capture, prepare };
  return reply => waiting.get(reply?.videoReply)?.(reply);
};
