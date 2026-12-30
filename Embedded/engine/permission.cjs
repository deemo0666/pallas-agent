// The conversation's permission, as the engine's tools and the app's own confirmations read it
// (App/PermissionCenter.swift):
//   'skip'  跳过权限: the preset danger-full-access, whose approval policy is "never";
//   'ask'   every other preset (询问权限 read-only, 自动接受编辑 workspace-write).
// Every request the engine sends the app for a native tool carries it as `permission`, so the app decides with the
// same preset the engine's own approvals follow.
//
// A conversation that skips:
//   - gets the prompt in prompts/permission.cjs (no questions, sign-ins and codes handled on the phone);
//   - has the engine's own approvals (a sandbox escalation) granted without a question (`approvesUnasked`, read by
//     patches/ios-no-approval-rejects.diff): nothing is turned down for want of a yes;
//   - may have the phone type a saved sign-in; the password itself stays on the phone.
// Paying, ordering and deleting still ask until the person turns on 自动允许 › 付款、删除和登录授权 (`confirmMoney` false, from the app).
//
// 自动允许 (设置 › 权限) holds for every conversation and room, whatever its preset: 运行命令 is answered here (`autoCommands`),
// before the question leaves the engine, so a conversation nobody has open is covered too. 付款、删除和登录授权 (`autoSerious`)
// is answered in the app, where those steps are asked; here the model is told. Command approvals affect only tools already available to the caller.
// An outside member's tool scope is enforced separately by shared-chat.cjs.
//
// 设置 › 权限 has one choice for every conversation here (`onePreset`, on from the first time the person picks there): the preset for new
// conversations, which the others follow at once when they are in memory and otherwise as they are loaded. Those another device's tasks
// or rooms run in (`heldSessions`) keep what 其他设备在本机 capped them to.
//
// A 子任务 (a subagent the conversation started, and the subagents it starts) is part of the conversation that
// started it, and follows that one's preset. Its own log pins the approval policy "never" whatever the parent's
// (dsh-subagent), so that pin says nothing about it.
//
// 全自动 was a second switch beside the preset until 2026-12-21, kept by the app per conversation. The app hands over
// what was on (`skipMove`, `skipMoveMain` for the main conversation): each counts as skipping at once, gets the preset
// when its agent is in memory, and is reported back (`skipMoved`) so the app forgets it.
const P = require('./prompts/permission.cjs');

const HOOK = Symbol.for('dsh.ios.lanTool');
const ID = /^[A-Za-z0-9._:-]{1,128}$/;
const SKIP = 'danger-full-access';
let confirmMoney = true;
let autoCommands = false;
/** undefined for someone who never turned it on: they are told nothing about it. */
let autoSerious;
const COMMANDS = new Set(['bash', 'pwsh', 'python']);
let onePreset = false;
let held = new Set();
let peerPresets = new Map();
let ownerRooms = new Set();
let moving = new Set();
let movingMain = false;
let send = () => {};
let service = () => undefined;

function mainThread() {
  return undefined;
}
const isMainSegment = id => { try { return mainThread()?.segments().has(id) === true; } catch { return false; } };
const isMoving = id => moving.has(id) || (movingMain && isMainSegment(id));

/** A 子任务's parent, by its session ID: from the session header, remembered for sessions no longer in memory. */
const parents = new Map();
function parentOf(session) {
  const header = session?.header;
  if (header?.origin !== 'subagent' || typeof header.parentSession !== 'string') return undefined;
  parents.set(session.id, header.parentSession);
  return header.parentSession;
}
/** Whether [session] is a 子任务 (a subagent's session). */
const isSubagent = session => parentOf(session) !== undefined;

/** [session] and the conversations above it, nearest first, each with its session when it is in memory. */
function lineage(session) {
  if (typeof session?.id !== 'string') return [];
  const chain = [{ id: session.id, session }];
  for (let id = parentOf(session); id && !chain.some(link => link.id === id);) {
    let live;
    try { live = service('agents')?.get?.(id)?.session; } catch {}
    chain.push({ id, session: live });
    id = live ? parentOf(live) : parents.get(id);
  }
  return chain;
}

/** What [session]'s own log says: whether its preset skips. */
function skipsItself(session) {
  let skips = false;
  for (const event of session?.snapshotEvents?.() ?? []) {
    // A 子任务's pin (`source: 'delegation'`) is left out; its parent's 跳过权限 comes with it as the preset
    // (dsh-subagent captureDelegatedPolicyOverrides), and a fork's seed carries the parent's own events.
    if (event?.type === 'approval/policy' && typeof event.data?.policy === 'string' && event.data.source !== 'delegation') skips = event.data.policy === 'never';
    else if (event?.type === 'permission/preset' && typeof event.data?.preset === 'string') skips = event.data.preset === SKIP;
  }
  return skips;
}

function permissionOf(session) {
  const chain = lineage(session);
  if (chain.some(link => isMoving(link.id))) return 'skip';
  // The conversation at the top decides, as it stands now; when it is not in memory, what the 子任务 was started with.
  return skipsItself(chain.at(-1)?.session ?? session) ? 'skip' : 'ask';
}

/** An outside member can use only phone gestures admitted by the native device. */
const outside = agent => globalThis[Symbol.for('dsh.pallas.sharedChat')]?.(agent) === 'outside';
/** Whether 自动允许 › 运行命令 answers [request], one the engine is about to ask the person. */
function runsUnasked(request) {
  return autoCommands && COMMANDS.has(request?.toolName) && !outside(request.agent);
}

/** Gives [agent]'s conversation the one preset the person chose for all of them. One under way (`live`) is told of it, as `/permission` does. */
function follow(agent, live = false) {
  const session = agent?.session;
  if (typeof session?.id !== 'string' || isSubagent(session)) return;
  const peer = held.has(session.id);
  if (peer ? !peerPresets.has(session.id) : !onePreset) return;
  const presets = service('permissionPresets');
  try {
    let preset = peer ? peerPresets.get(session.id) : presets.defaultPreset;
    if (peer && ownerRooms.has(session.id)) {
      const choice = presets.defaultPreset;
      if (choice === 'read-only') preset = choice;
      else if (choice !== SKIP && preset === SKIP) preset = 'workspace-write';
    }
    const approval = service('approval');
    if (presets.current(session) === preset) return;
    if (live && presets.apply && approval?.setPolicy) presets.apply(session, preset, policy => approval.setPolicy(agent, policy));
    else presets.set(session, preset);
  } catch {}
}

/** Gives a conversation that was 全自动 the preset, once its agent is in memory. */
function move(agent) {
  const session = agent?.session;
  if (typeof session?.id !== 'string') return;
  let main = false;
  try { main = movingMain && mainThread()?.load().current === session.id; } catch {}
  if (!main && !moving.has(session.id)) return;
  try { service('permissionPresets').set(session, SKIP); } catch { return; }
  moving.delete(session.id);
  if (main) movingMain = false;
  send({ skipMoved: session.id, ...(main ? { main: true } : {}) });
}

/** Applies one line from the app; true when it was for this module. */
function receive(reply) {
  if (typeof reply?.confirmMoney !== 'boolean') return false;
  confirmMoney = reply.confirmMoney;
  autoCommands = reply.autoCommands === true;
  autoSerious = typeof reply.autoSerious === 'boolean' ? reply.autoSerious : undefined;
  const ids = list => new Set((Array.isArray(list) ? list : []).filter(id => typeof id === 'string' && ID.test(id)));
  onePreset = reply.onePreset === true;
  held = ids(reply.heldSessions);
  ownerRooms = ids(reply.ownerRooms);
  peerPresets = new Map(Object.entries(reply.peerPresets ?? {}).filter(([id, value]) =>
    held.has(id) && ['read-only', 'workspace-write', SKIP].includes(value)));
  // What was 全自动 gives way to a choice made since.
  moving = onePreset ? new Set() : ids(reply.skipMove);
  movingMain = !onePreset && reply.skipMoveMain === true;
  if (onePreset || peerPresets.size || moving.size || movingMain) for (const agent of service('agents')?.list?.() ?? []) { move(agent); follow(agent, true); }
  return true;
}

globalThis[Symbol.for('dsh.ios.approvesUnasked')] = (session, policy) =>
  isSubagent(session) ? permissionOf(session) === 'skip' : policy === 'never' || isMoving(session?.id);

/** Where the conversations in memory are found. Without it (as on the Mac until 2026-12-25) a 子任务 goes by what it was started with, and
 *  its record leaves out what the person changed since the last turn: one started right after 跳过权限 was turned off still skipped. */
function attach(ctx) {
  if (typeof ctx.get === 'function') service = name => { try { return ctx.get(name); } catch { return undefined; } };
}

function register(ctx, phoneOn = () => false) {
  attach(ctx);
  ctx.on?.('agent/created', ({ agent }) => { move(agent); follow(agent); });
  // First in line: the app's own answerers come after it, and get what it leaves.
  ctx.on?.('approval/request', (request, next) => runsUnasked(request) ? 'allowed-once' : next(), { prepend: true });
  // The phone-control plugin runs the lan_services hook with a bare ctx (section and tools.register
  // only) to borrow that tool; throwing here made it report "this Pallas lacks lan_services".
  ctx.systemPrompt.context?.({
    name: 'skip-permission', order: 230, required: true, interpolate: false,
    text: ({ agent }) => permissionOf(agent?.session) === 'skip' ? P.skip(confirmMoney, phoneOn()) : '',
  });
  ctx.systemPrompt.context?.({
    name: 'auto-allow', order: 231, required: true, interpolate: false,
    text: ({ agent }) => autoSerious === undefined || permissionOf(agent?.session) === 'skip' || outside(agent) ? '' : autoSerious ? P.serious : P.seriousOff,
  });
}

exports.permissionOf = permissionOf;
// Local setup plugins without a conversation follow the host's saved preset.
exports.devicePermission = () => onePreset && service('permissionPresets')?.defaultPreset === SKIP ? 'skip' : 'ask';
exports.attach = attach;
exports.isSubagent = isSubagent;
exports.lineage = lineage;
exports.receive = receive;
exports.register = register;
exports.runsUnasked = runsUnasked;
/** Whether every conversation has the one preset, so that none hands its own on. */
exports.onePreset = () => onePreset;
exports.reset = () => { confirmMoney = true; autoCommands = false; autoSerious = undefined; onePreset = false; held = new Set(); peerPresets = new Map(); ownerRooms = new Set(); moving = new Set(); movingMain = false; send = () => {}; service = () => undefined; parents.clear(); };
/** Read the same live decision as tool admission, including after a timeout or revocation. */
exports.install = function install(report, phoneOn) {
  send = report;
  const previous = globalThis[HOOK];
  globalThis[HOOK] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    register(ctx, phoneOn);
  };
  return receive;
};
