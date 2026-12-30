const { realpathSync } = require('node:fs');
const { dirname, isAbsolute, join, resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
// DSH session headers keep their original cwd. Map prior iOS or Apple-Silicon-Mac app container
// workspaces (or the Linux mount) at filesystem boundaries.
const oldRoot = /^(?:\/root\/workspace|(?:\/private)?\/var\/mobile\/Containers\/Data\/Application\/[0-9a-f-]{36}\/Documents\/workspace|\/Users\/[^/]+\/Library\/Containers\/[0-9a-f-]{36}\/Data\/Documents\/workspace)(?=\/|$)/i;

/** Resolves symlinks for existing paths or the deepest existing ancestor so symlinks cannot bypass path guards. */
function realOrAncestor(target) {
  let current = target;
  const tail = [];
  while (true) {
    try {
      const real = realpathSync(current);
      return tail.length ? join(real, ...tail.reverse()) : real;
    } catch {
      const parent = dirname(current);
      if (parent === current) return target;
      tail.push(current.slice(parent.length + (parent.endsWith('/') ? 0 : 1)));
      current = parent;
    }
  }
}

exports.install = function install(root) {
  process.env.DSH_IOS_SEARCH_MODULE = pathToFileURL(resolve(__dirname, 'search.mjs')).href;
  const map = (path, to) => typeof path === 'string' ? path.replace(oldRoot, () => to) : path;
  // The app container also holds native attachments and installed skills;
  // bundled skills live alongside the embedded engine in the app bundle.
  const container = dirname(dirname(root));
  const bundle = dirname(__dirname);
  const canonical = path => path.replace(/^\/private(?=\/var\/)/, '');
  const isWithin = (path, base) => path === base || path.startsWith(base + '/');
  // Folders the person authorized in Files (iCloud Drive included). The app holds their security
  // scope while it runs, so this process reads them directly; writes follow the sandbox mode.
  let folders = [];
  // The app's own state: engine home (settings, credentials, sessions), preferences, and internal tmp staging/monitor FIFOs.
  const own = canonical(realOrAncestor(resolve(container, 'Library')));
  const appTmp = canonical(realOrAncestor(resolve(container, 'tmp')));
  const docsRoot = canonical(realOrAncestor(dirname(root)));
  // The engine home: Library/Application Support/DSH, or a demo run's own (App/AppProfile.swift).
  const home = process.env.DSH_HOME || resolve(container, 'Library/Application Support/DSH');
  const attachmentsRoot = canonical(realOrAncestor(resolve(home, 'attachments')));
  const skillsRoot = canonical(realOrAncestor(resolve(home, 'skills')));
  let renewal;
  globalThis[Symbol.for('dsh.local.workspace')] = {
    setFolders(list) {
      folders = (Array.isArray(list) ? list : []).filter(path => typeof path === 'string' && isAbsolute(path)).map(canonical);
    },
    folders: () => folders.slice(),
    /** The app's own settings, credentials, staging tmp and renewal config take full access (跳过权限):
     *  below it a write there is denied, and the denial offers escalation (patches/ios-protect-app-data.diff). */
    guardWrite(path, mode) {
      if (typeof path !== 'string' || mode === 'danger-full-access') return;
      const target = canonical(realOrAncestor(resolve(map(path, root))));
      if (isWithin(target, own) || isWithin(target, appTmp) || target === renewal) {
        const error = new Error(require('./prompts/surface.cjs').protectedPath(path));
        error.code = 'FS_SANDBOX_DENIED';
        throw error;
      }
    },
    guestReadPath(path, cwd) {
      const absolute = resolve(map(cwd ?? root, '/root/workspace'), map(path, '/root/workspace'));
      const canon = canonical(absolute);
      // Native workspace, chat attachments, installed/bundled skills, and user-authorized folders stay host-readable.
      if (isWithin(absolute, '/root/workspace') ||
          [docsRoot, attachmentsRoot, skillsRoot, bundle, ...folders].some(base => isWithin(canon, canonical(base)))) return;
      // Everything else (including host Library/Preferences, machine.plist, sessions, tmp, and guest paths) routes to guest.
      return isAbsolute(path) ? path : map(cwd ?? root, '/root/workspace') + '/' + path;
    },
    physical: path => map(path, root),
    stable: path => map(path, '/root/workspace'),
  };
};
