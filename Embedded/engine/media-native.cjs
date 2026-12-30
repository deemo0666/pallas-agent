// Only the selected OpenAI API key route. A subscription, proxy or other session's key is never a fallback.
const { randomUUID } = require('node:crypto');
const P = require('./prompts/media.cjs');
const MODEL = 'gpt-6.3-astra';
const ROOT = 'https://api.openai.com/v1';
const RATE = 16000;

exports.keyFor = async function keyFor(ctx, agent) {
  const config = agent.session.requestHeader?.()?.config ?? agent.options;
  const provider = config?.provider;
  if (config?.model !== MODEL || !/^third-party(?:-[a-f0-9]{6})?$/.test(provider)) return;
  const ns = ctx.get('settings')?.describe({ redactSecrets: true })?.find(entry => entry.ns === 'llm-pi-ai');
  const profile = ns?.value?.providers?.[provider];
  const ref = 'THIRD_PARTY_API_KEY' + provider.slice('third-party'.length).replace('-', '_').toUpperCase();
  if (profile?.api !== 'openai-responses' || profile.baseURL?.replace(/\/$/, '') !== ROOT || profile.apiKeyEnv !== ref) return;
  const key = (await ctx.get('credentials')?.resolve(ref))?.value;
  if (typeof key === 'string' && key.startsWith('sk-')) return { key, provider };
};

function wav(pcm, start, end) {
  const part = pcm.subarray(Math.round(start * RATE) * 2, Math.round(end * RATE) * 2);
  if (part.length < 400) throw new Error(P.unreadable);
  const header = Buffer.alloc(44);
  header.write('RIFF'); header.writeUInt32LE(36 + part.length, 4); header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(1, 22);
  header.writeUInt32LE(RATE, 24); header.writeUInt32LE(RATE * 2, 28);
  header.writeUInt16LE(2, 32); header.writeUInt16LE(16, 34);
  header.write('data', 36); header.writeUInt32LE(part.length, 40);
  return 'data:audio/wav;base64,' + Buffer.concat([header, part]).toString('base64');
}

// The ID addresses only this call's excerpt. A request from the model cannot expand it or supply a path.
async function segment(call, clip, pcm, frames) {
  const { start_seconds: start, end_seconds: end, modalities } = call;
  if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end <= start ||
      end > clip.seconds + 0.0001 || !Array.isArray(modalities)) throw new Error(P.failedRead);
  const output = {};
  if (modalities.includes('audio') && pcm) output.audio = { start_seconds: start, audio_url: wav(pcm, start, end) };
  if (modalities.includes('frames')) {
    const { fps, crop } = call.frames || {};
    const size = call.frames?.size ?? { width: crop?.width ?? clip.width, height: crop?.height ?? clip.height };
    const count = Math.ceil((end - start) * fps - 1e-7);
    if (!Number.isFinite(fps) || fps <= 0 || fps > 120 || count < 1 || count > 48 ||
        ![size?.width, size?.height].every(x => Number.isInteger(x) && x > 0 && x <= 1920) ||
        size.width * size.height * count > 32e6) throw new Error(P.failedRead);
    if (crop && (![crop.x, crop.y, crop.width, crop.height].every(Number.isSafeInteger) ||
        crop.x < 0 || crop.y < 0 || crop.width < 1 || crop.height < 1 ||
        crop.x + crop.width > clip.width || crop.y + crop.height > clip.height)) throw new Error(P.failedRead);
    const part = await frames({ start: clip.start + start, seconds: end - start, frames: count, fps, size, crop });
    if (part.frames.length !== count) throw new Error(P.failedRead);
    output.frames = part.frames.map((f, i) => ({
      timestamp_seconds: start + i / fps, image_url: 'data:image/jpeg;base64,' + f.jpeg,
    }));
  }
  if (!output.audio && !output.frames) throw new Error(P.failedRead);
  return output;
}

// Stateless client-side video reads. Never upload the original file or keep a remote file ID.
// The only durable tool result is the text and a few image references, never this private request history.
exports.analyze = async function analyze(auth, clip, question, frames, signal) {
  const video = clip.width > 0, id = randomUUID();
  const pcm = clip.pcm && Buffer.from(clip.pcm, 'base64');
  if (!video && !pcm) throw new Error(P.unreadable);
  const content = [video ? { type: 'input_video_reference', execution: 'client', video_id: id } :
    { type: 'input_audio', audio_url: wav(pcm, 0, clip.seconds) },
    { type: 'input_text', text: P.native(clip.start, clip.seconds, question) }];
  const input = [{ role: 'user', content }];
  const body = { model: MODEL, store: false, input, include: ['reasoning.encrypted_content'],
    ...(video && { tools: [{ type: 'video_read', execution: 'client' }] }) };
  const coverage = new Set(video ? [] : ['audio']);
  const endpoint = ROOT + '/responses';
  await globalThis.pallasAuthorizeModel?.(endpoint, auth.provider);
  let remaining = 12 * 1024 * 1024, reads = 0;
  for (let round = 0; round < 6; round++) {
    signal.throwIfAborted();
    const reply = await fetch(endpoint, { method: 'POST', redirect: 'error', signal,
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + auth.key }, body: JSON.stringify(body) });
    if (!reply.ok) { await reply.body?.cancel(); throw new Error(P.failedRead); }
    const { output, status } = await reply.json();
    if (status !== 'completed' || !Array.isArray(output)) throw new Error(P.failedRead);
    const calls = output.filter(item => ['video_metadata_call', 'video_read_call'].includes(item.type));
    if (!calls.length) {
      const text = output.filter(item => item.type === 'message').flatMap(item => item.content || [])
        .filter(part => part.type === 'output_text').map(part => part.text).join('\n').trim();
      if (!text || !coverage.size) throw new Error(P.failedRead);
      return { text: text.slice(0, 8000), coverage: [...coverage] };
    }
    input.push(...output);
    for (const call of calls) {
      if (!video || call.video_id !== id || call.execution !== 'client' || !call.call_id || ++reads > 12) throw new Error(P.failedRead);
      const result = { type: call.type + '_output', call_id: call.call_id, execution: 'client' };
      if (call.type === 'video_metadata_call') {
        result.output = { duration_seconds: clip.seconds, width: clip.width, height: clip.height,
          source_fps: clip.fps, has_audio: !!pcm };
      } else {
        result.status = 'completed';
        try {
          const chunk = await segment(call, clip, pcm, frames);
          const bytes = (chunk.audio?.audio_url.length || 0) + (chunk.frames || []).reduce((n, f) => n + f.image_url.length, 0);
          if (bytes > remaining) throw new Error(P.failedRead);
          remaining -= bytes;
          if (chunk.audio) coverage.add('audio');
          if (chunk.frames) coverage.add('frames');
          result.output = chunk;
        } catch { signal.throwIfAborted(); result.output = P.failedRead; }
      }
      input.push(result);
    }
  }
  throw new Error(P.failedRead);
};
