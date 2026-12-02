// The conversation's permission, as the app's own confirmations read it (App/PermissionCenter.swift):
//   'full-auto'  全自动 (full-auto.cjs);
//   'skip'       跳过权限: the approval policy is "never" (preset danger-full-access);
//   'ask'        every other preset (询问权限 read-only, 自动接受编辑 workspace-write).
// Every request the engine sends the app for a native tool carries it as `permission`, so the app
// decides with the same preset the engine's own approvals follow.
const { approvalPolicy } = require('./mac-host.cjs');

function permissionOf(session) {
  if (require('./full-auto.cjs').isOn(session?.id)) return 'full-auto';
  return approvalPolicy(session) === 'never' ? 'skip' : 'ask';
}

exports.permissionOf = permissionOf;
