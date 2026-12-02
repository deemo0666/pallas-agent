// 全自动: the conversations the person switched to full auto in the app (App/FullAuto.swift).
// The app sends the full-auto session IDs. Saved sign-ins stay on the phone.
//
// A full-auto conversation:
//   - gets the prompt in prompts/full-auto.cjs (no questions, sign-ins and codes handled on the phone);
//   - has the approval policy "never" (mac-host.cjs approvalPolicy), so device and computer tasks run;
//   - sends `auto` with phone, call and Apple data requests, so the app asks nothing for them.
const P = require('./prompts/full-auto.cjs');

const HOOK = Symbol.for('dsh.ios.lanTool');
const ID = /^[A-Za-z0-9._:-]{1,128}$/;
let sessions = new Set();

function isOn(sessionID) { return typeof sessionID === 'string' && sessions.has(sessionID); }

/** Applies one line from the app; true when it was for this module. */
function receive(reply) {
  if (Array.isArray(reply?.fullAuto)) {
    sessions = new Set(reply.fullAuto.filter(id => typeof id === 'string' && ID.test(id)));
    return true;
  }
  return false;
}

function register(ctx, phoneOn = () => false) {
  // The phone-control plugin runs the lan_services hook with a bare ctx (section and tools.register
  // only) to borrow that tool; throwing here made it report "this Pallas lacks lan_services".
  ctx.systemPrompt.context?.({
    name: 'full-auto', order: 230, required: true, interpolate: false,
    text: ({ agent }) => isOn(agent?.session?.id) ? P.system(phoneOn()) : '',
  });
}

exports.isOn = isOn;
exports.receive = receive;
exports.register = register;
exports.reset = () => { sessions = new Set(); };
/** `phoneControl`: the app's phone control state at start ('on', 'off', 'unlinked', 'missing'); later lines update it. */
exports.install = function install(phoneControl) {
  let phoneOn = phoneControl === 'on';
  const previous = globalThis[HOOK];
  globalThis[HOOK] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    register(ctx, () => phoneOn);
  };
  return reply => {
    if (typeof reply?.phoneControl === 'string') phoneOn = reply.phoneControl === 'on';
    receive(reply);
  };
};
