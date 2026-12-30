// Runs on the embedded Node thread. The first pipe belongs to the native host and carries the
// launch result, then the new URL whenever the listener moves; the second carries the host's
// commands. The engine's login URL never enters a log.
// Before the first asynchronous call: listing a phone's stored sessions is hundreds of small file
// reads at once (patches/zz-workspace-scan.diff), more than Node's default four threads keep up with.
process.env.UV_THREADPOOL_SIZE ??= '16';
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { trackLoopbackListeners } = require('./listener.cjs');
const [home, workspace, descriptor, commandDescriptor, phoneControl, uiNames, appFront] = process.argv.slice(2);
require('./ui-names.cjs').set(uiNames);
const fd = Number(descriptor);
const listeners = trackLoopbackListeners();
/** The authenticated URL the host connects to; its port follows the listener. */
let login;
let reported = false;
function send(message) {
  try {
    let line = message;
    fs.writeSync(fd, JSON.stringify(line) + '\n');
  } catch {}
}
function report(result) {
  if (reported) return;
  reported = true;
  send(result);
}
// 「relisten」: iOS took the listener while the app was suspended.
let guestModule;
function notifyGuestResume(syncOnly = false) {
  if (!process.env.DSH_IOS_SHELL_MODULE) return;
  const loaded = guestModule ?? (syncOnly ? undefined : (guestModule = import(process.env.DSH_IOS_SHELL_MODULE).catch(() => { guestModule = undefined; })));
  loaded?.then(guest => (syncOnly ? guest?.syncClock?.() : guest?.onResume?.())).catch(() => {});
}
async function relisten() {
  notifyGuestResume(false);
  if (!login) return send({ relisten: 'not_ready' });
  const url = new URL(login);
  try {
    url.port = String(await listeners.relisten(Number(url.port)));
    login = url.href;
    mark('relisten');
    send({ url: login });
  } catch (error) {
    send({ relisten: 'failed', code: /^[A-Z_]{2,40}$/.test(error.code) ? error.code : 'error' });
  }
}
// Memory needs no pipe to work; dreaming listens on it when there is one.
const memoryReply = require('./memory.cjs').install(send, home);
const context = require('./context.cjs');
const warmContext = context.install();
// After memory.cjs: the task_notes tool registers through the memory hook.
require('./task-notes.cjs').install(home);
// After task-notes.cjs: plugin_market registers through the same hook.
require('./plugin-market.cjs').install();
// Compaction that fits the model it goes to, also right after a switch to a smaller window (compaction-fit.cjs).
require('./compaction-fit.cjs').install();
// The model on this phone: a short prompt, a few tools and a history cut to its window (local-lite.cjs).
const localModelReply = require('./local-lite.cjs').install(send);
// Command handlers of modules this build may leave out, by name.
const optionalReplies = {};
if (commandDescriptor !== undefined) {
  let calculatorReply = () => {};
  let peerHistoryReply = () => {};
  const folderReply = require('./iphone-folders.cjs').install(send);
  // read opens a PDF as the text of its pages, which the app takes out with PDFKit (documents.cjs).
  optionalReplies.documentReply = require('./documents.cjs').install(send);
  optionalReplies.videoReply = require('./video-input.cjs').install(send);
  const macReply = require('./mac-host.cjs').install(send);
  const appleReply = require('./apple-model.cjs').install(send);
  // Apple's model on Private Cloud Compute as a chat model. After compaction-fit.cjs, whose parts it answers.
  optionalReplies.appleCloudReply = require('./apple-cloud.cjs').install(send);
  const lanReply = require('./lan.cjs').install(send);
  // After lan.cjs: app_guide registers through the lan_services hook.
  optionalReplies.guideReply = require('./app-guide.cjs').install(send);
  optionalReplies.mediaReply = require('./media.cjs').install(send);
  let pallasBootTunnelReply = () => {};
  // After lan.cjs: run_shortcut registers through the lan_services hook.
  const shortcutReply = require('./shortcuts.cjs').install(send);
  // After lan.cjs: its tools register through the lan_services hook.
  const appleDataReply = require('./apple-data.cjs').install(send);
  // After lan.cjs: the browser_* tools register through the lan_services hook.
  const browserReply = require('./browser.cjs').install(send);
  let phoneCallReply = () => {}, deviceReply = () => {}, groupReply = () => {};
  // The sign-ins of MCP servers and mcp_and_skills, which adds servers and skills when the person says so in the chat: in
  // the person's own conversations and their helpers (the main conversation hands off what takes several steps, and a helper's
  // cards reach the person too), not for someone else in a room, 无痕旁聊 or a scheduled run.
  let mayAdd = () => true;
  optionalReplies.mcpReply = require('./mcp-tool.cjs').install(send, mayAdd);
  // After lan.cjs: its prompt registers through the lan_services hook.
  const permissionReply = require('./permission.cjs').install(send, calculatorReply.enabled);
  const commands = new net.Socket({ fd: Number(commandDescriptor), readable: true, writable: false });
  commands.setEncoding('utf8');
  commands.unref();
  let pending = '';
  commands.on('data', chunk => {
    pending += chunk;
    for (let end = pending.indexOf('\n'); end >= 0; end = pending.indexOf('\n')) {
      const line = pending.slice(0, end);
      pending = pending.slice(end + 1);
      if (line === 'relisten') relisten();
      else dispatch(line);
    }
  });
  // Each line is parsed once and handed to every module. A module that throws is reported and the
  // rest still get the line: one bad reply must not reach the engine's fatal handler.
  const handlers = { peerHistoryReply, folderReply, macReply, appleReply, lanReply, pallasBootTunnelReply, shortcutReply,
    appleDataReply, browserReply, phoneCallReply, deviceReply, groupReply, permissionReply, calculatorReply, memoryReply, localModelReply,
    ...optionalReplies };
  function dispatch(line) {
    if (!line.startsWith('{')) return;
    let message;
    try { message = JSON.parse(line); } catch { return send({ engineWarning: 'command_unreadable' }); }
    if (!message || typeof message !== 'object' || Array.isArray(message)) return;
    if (typeof message.assistantName === 'string') require('./ui-names.cjs').setAssistantName(message.assistantName);
    if (message.appFront === 'yes') notifyGuestResume(true);
    for (const [name, handle] of Object.entries(handlers)) {
      try { handle(message); } catch { send({ engineWarning: 'handler_failed', module: name }); }
    }
  }
  commands.on('error', () => {});
}
// Opt-in real-device timings. Record fixed stage names only.
const timingFile = process.env.DSH_IOS_BENCH === '1'
  ? path.join(require('node:os').homedir(), 'Library/Caches/dsh-engine-times') : undefined;
function mark(stage) {
  if (timingFile) fs.appendFileSync(timingFile, Date.now() + ' ' + stage + '\n', { mode: 0o600 });
}
if (timingFile) {
  mark('node');
  require('node:diagnostics_channel').subscribe('undici:request:create', ({ request }) => {
    if (!context.isWarming() && request.origin === 'https://api.openai.com' && request.path === '/v1/responses') mark('model-request');
  });
}
// Profiles written before history search keep everything they say and get its rows appended once.
function addSessionSearch(text) {
  if (text.includes('ios-tool-session-query')) return text;
  const rows = fs.readFileSync(path.join(__dirname, 'account-default.yml'), 'utf8');
  const start = rows.indexOf('# History search');
  if (start < 0) return text;
  return text.replace(/\s*$/, '\n') + rows.slice(start);
}
// Profiles written before the phone orientation keep everything they say and get the row once.
function disableWebSurface(text) {
  if (text.includes('id: harness-dev-context')) return text;
  return text.replace(/\s*$/, '\n') + '- id: harness-dev-context\n  disabled: true\n';
}
// Without the Linux machine (a build that ships no guest shell) bash has nowhere to run: its tool
// and executor rows are disabled, so the model is never offered it.
function disableShellWithoutLinux(text) {
  if (process.env.DSH_IOS_SHELL_MODULE) return text;
  for (const id of ['tool-bash', 'bash-sandbox']) {
    if (new RegExp('^- id: ' + id + '\\n', 'm').test(text)) continue;
    text = text.replace(/\s*$/, '\n') + '- id: ' + id + '\n  disabled: true\n';
  }
  return text;
}
// Profiles written before the vendor uploads were switched off get the session-log row disabled once
// (older ones only had `enabled: false`, which the settings page could turn back on).
function disableVendorLogs(text) {
  const disabled = '- id: session-log-deepseek\n  disabled: true\n';
  const row = /^- id: session-log-deepseek\n(?:[ \t]+.*\n)*/m.exec(text);
  if (row && row[0] === disabled) return text;
  return row ? text.replace(row[0], disabled) : text.replace(/\s*$/, '\n') + disabled;
}
// Profiles written before search followed the model: an existing web row (the search switch writes
// one) gets its search provider replaced, otherwise the row is added once.
function followModelSearch(text) {
  if (text.includes('searchProvider: pallas-web-search')) return text;
  const row = /^- id: web\n(?:[ \t]+.*\n)*/m.exec(text);
  // The search switch also moves fetching to the DeepSeek Fetch API; fetching goes direct again.
  if (row && /searchProvider:/.test(row[0])) return text.replace(row[0], row[0].replace(/searchProvider:.*$/m, 'searchProvider: pallas-web-search').replace(/fetchProvider:.*$/m, 'fetchProvider: http'));
  if (row) return text.replace(row[0], row[0] + (/\n  config:\n/.test(row[0]) ? '    searchProvider: pallas-web-search\n' : '  config:\n    searchProvider: pallas-web-search\n'));
  return text.replace(/\s*$/, '\n') + '- id: web\n  config:\n    searchProvider: pallas-web-search\n    fetchProvider: http\n';
}
// Profiles written before the assistant persona keep everything they say and get the row once. The
// text itself stays in prompts/persona.cjs and travels in the environment, so it follows the app.
function addPersona(text) {
  if (text.includes('id: system-prompt')) return text;
  return text.replace(/\s*$/, '\n') + '- id: system-prompt\n  config:\n    includeHarnessIdentity: false\n    personaPrefix: !!js "process.env.DSH_IOS_PERSONA"\n';
}
async function start() {
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  fs.mkdirSync(workspace, { recursive: true, mode: 0o700 });
  process.env.DSH_HOME = home;
  process.env.NARB_DISABLE_NATIVE_CACHE = '1';
  // The stock base layer uploads a conversation's log to the engine vendor's collector once the
  // person sends /feedback. Nothing of the person's leaves for anyone but the model they chose:
  // any non-empty value makes the launcher patch that row disabled.
  process.env.DSH_TELEMETRY_DISABLED = '1';
  process.chdir(fs.realpathSync(workspace));
  require('./workspace.cjs').install(process.cwd());
  // An attachment is given to the model as a link in the workspace, so Linux can open it too (attachments.cjs).
  require('./attachments.cjs').install(process.cwd());
  process.env.DSH_IOS_PERSONA = require('./prompts/persona.cjs').system;
  const root = path.dirname(__dirname);
  // The app bundle is read-only: boot remembers what it learns about the files in it (patches/zz-startup.diff).
  const real = fs.realpathSync(root);
  process.env.DSH_IOS_IMMUTABLE_ROOT = [...new Set([real, real.replace(/^\/private\//, '/'), root])].join(':');
  process.env.DSH_IOS_BOOT_FACTS = path.join(require('node:os').homedir(), 'Library/Caches/dsh-boot-facts.json');
  // Only this engine writes the session root, always zstd: no need to read every session at start to prove it.
  process.env.DSH_IOS_SINGLE_ENCODING = '1';
  // These two are indexes of the sessions under the home. A demo run (App/AppProfile.swift) has its own
  // home, and its own copies of them, so neither side starts from the other's list of conversations.
  // AppProfile.cache names them the same way.
  const profileCache = name => path.join(require('node:os').homedir(), 'Library/Caches',
    (process.env.DSH_IOS_PROFILE ? process.env.DSH_IOS_PROFILE + '-' : '') + name);
  process.env.DSH_IOS_SESSION_HEADERS = profileCache('dsh-session-headers.json');
  // The workspace registry starts from the session headers the last start indexed and takes the first
  // listing after this start as its index, instead of listing every session before the engine answers.
  process.env.DSH_IOS_WORKSPACE_INDEX = profileCache('dsh-workspace-index.json');
  process.env.DSH_SYSTEM_FRAMEWORK = path.join(root, 'Frameworks/DshSystem.framework/DshSystem');
  // Skills that ship with the app (skills/<name>/SKILL.md): listed with the person's own, never removable.
  process.env.DSH_BUNDLED_SKILL_DIR = path.join(__dirname, 'skills');
  for (const stream of [process.stdout, process.stderr]) {
    let pending = '';
    stream.write = (chunk, encoding, callback) => {
      pending = (pending + String(chunk)).slice(-16384);
      const lines = pending.split('\n');
      pending = lines.pop();
      for (const line of lines) {
        const match = /dsh web:\s+(http:\/\/127\.0\.0\.1:\d+\/\?token=[^\s]+)/.exec(line);
        if (match && !login) { login = match[1]; mark('engine-ready'); report({ url: login }); warmContext(); }
      }
      const done = typeof encoding === 'function' ? encoding : callback;
      if (typeof done === 'function') queueMicrotask(done);
      return true;
    };
  }
  // The CLI can call process.exit on an invalid profile, and the engine's fatal handler calls it after
  // an uncaught error. Keep UIKit alive, but tell the app: the engine's services are gone and only a
  // fresh app process can start it again.
  process.exit = code => {
    const reason = 'engine_exit_' + (Number.isInteger(code) ? code : 0);
    mark(reason);
    if (login) send({ engineFailed: reason }); else report({ error: reason });
    throw new Error(reason);
  };
  const entry = path.join(__dirname, 'node_modules/@deepseek-ai/dsh/lib/bin.js');
  const profileName = process.env.DSH_IOS_APP_STORE === '1' ? 'app-store' : 'web';
  const profile = path.join(home, 'profiles', profileName);
  const localPlugins = require('./local-plugins.cjs');
  localPlugins.prepare(profile);
  globalThis[Symbol.for('dsh.ios.localPlugins')] = localPlugins;
  if (!fs.existsSync(path.join(profile, 'cordis.yml'))) fs.writeFileSync(path.join(profile, 'cordis.yml'), '[]');
  const defaults = path.join(profile, 'cordis.patch.yml');
  const rawDefaults = fs.existsSync(defaults) ? fs.readFileSync(defaults, 'utf8') : '';
  const prior = rawDefaults.replace(/^\s*#.*$/gm, '').trim();
  let nextDefaults;
  if (!prior || prior === '[]') {
    nextDefaults = fs.readFileSync(path.join(__dirname, 'account-default.yml'), 'utf8');
  } else {
    nextDefaults = followModelSearch(disableVendorLogs(addPersona(disableWebSurface(addSessionSearch(rawDefaults)))));
  }
  nextDefaults = disableShellWithoutLinux(nextDefaults);
  if (nextDefaults !== rawDefaults) {
    fs.writeFileSync(defaults + '.tmp', nextDefaults, { mode: 0o600 });
    fs.renameSync(defaults + '.tmp', defaults);
  }
  const trimOverlay = path.join(__dirname, 'ios-trim.yml');
  process.argv = [
    process.execPath, entry, '--profile', profileName,
    ...(fs.existsSync(trimOverlay) ? ['--patch', trimOverlay] : []),
    '--host', '127.0.0.1', '--port', '0', '--no-open',
  ];
  mark('cli-import');
  const { runCli } = await import(pathToFileURL(entry));
  mark('cli-loaded');
  await runCli();
}
start().catch(error => {
  const code = /^[A-Z_]{2,40}$/.test(error.code) ? error.code : 'engine_start_failed';
  mark(code);
  report({ error: code });
});
