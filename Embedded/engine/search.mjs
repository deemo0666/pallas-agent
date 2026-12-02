import { resolve } from 'node:path';

let binding;
function nativeSearch() {
  if (!binding) {
    const module = { exports: {} };
    process.dlopen(module, process.env.DSH_SYSTEM_FRAMEWORK);
    binding = module.exports;
  }
  return binding;
}

/**
 * Searches in this process when the phone can read what is searched: the workspace, attachments,
 * skills and the app's own files. Returns nothing for a path only the Linux guest has.
 */
function searchHere({ argv, cwd, stdoutMaxBytes, stderrMaxBytes }, signal) {
  const { guestReadPath, physical } = globalThis[Symbol.for('dsh.local.workspace')];
  const split = argv.indexOf('--');
  const named = split < 0 ? '.' : argv[split + 1];
  if (typeof named !== 'string' || guestReadPath(named, cwd) !== undefined) return;
  // Sessions keep the paths of earlier installs; the search runs where the files are now and
  // prints paths the way the tool named them.
  const here = physical(cwd);
  const request = { argv, cwd: here, root: resolve(here, physical(named)) };
  const cancel = new Uint8Array(1);
  const stop = () => { cancel[0] = 1; };
  signal.addEventListener('abort', stop, { once: true });
  if (signal.aborted) stop();
  return nativeSearch().search(JSON.stringify(request), cancel).then(answer => {
    const { exitCode, stdout, stderr } = JSON.parse(answer);
    const stream = (text, limit) => {
      const bytes = Buffer.byteLength(text);
      return bytes > limit ? { text: '', nextOffset: bytes, lossy: true } : { text, nextOffset: bytes, lossy: false };
    };
    return { outcome: { exitCode, signal: null }, stdout: stream(stdout, stdoutMaxBytes), stderr: stream(stderr, stderrMaxBytes) };
  }).finally(() => signal.removeEventListener('abort', stop));
}

/**
 * Runs ripgrep for the glob and grep tools, shaped like the subprocess handle they read: in this
 * process for what the phone can read, in the Linux guest for the guest's own files.
 */
export function ripgrep(spec) {
  const none = { text: '', nextOffset: 0, lossy: false };
  let found = { stdout: none, stderr: none };
  const { signal, ...request } = spec;
  async function run() {
    let row = await searchHere(request, signal);
    if (!row) {
      if (process.env.DSH_IOS_SHELL_MODULE) {
        const shell = await import(process.env.DSH_IOS_SHELL_MODULE);
        row = await shell.searchGuest(request, signal);
      } else {
        row = { outcome: { exitCode: 2, signal: null }, stdout: none,
          stderr: { text: 'ENOENT', nextOffset: 6, lossy: false } };
      }
    }
    found = row;
    return row.outcome;
  }
  return {
    // The tools report an abort themselves once the outcome is in.
    done: run().catch(error => { if (signal.aborted) return { exitCode: null, signal: 'SIGTERM' }; throw error; }),
    collected: { stdout: { readFrom: () => found.stdout }, stderr: { readFrom: () => found.stderr } },
  };
}
