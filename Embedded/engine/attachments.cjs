// A file the person attaches is stored under the engine home, which only this process can read: Linux sees
// the workspace and nothing else, so bash and Python could not open a .docx sent with ＋ (a model on an iPhone
// spent four minutes and 48 tool calls getting round that, 2026-12-09). The path the model is given for an
// attachment (patches/ios-attachments-in-workspace.diff asks here) is a hard link in the workspace instead:
// read opens it as before, and Linux opens the same path (guest/service links the phone's workspace path).
// The store keeps its files read-only (0400), so neither side can change the original through the link.
const fs = require('node:fs');
const path = require('node:path');

// <engine home>/attachments/v1/files/<aa>/<sha256>/<name>, as dsh-attachment-local stores a file.
const STORED = /\/attachments\/v\d+\/files\/[0-9a-f]{2}\/([0-9a-f]{64})\/([^/]+)$/;

exports.install = function install(workspace) {
  const folder = path.join(workspace, '.attachments');

  // A link the store no longer shares (the conversation was deleted) holds the only name left: free it.
  function prune() {
    let entries;
    try { entries = fs.readdirSync(folder); } catch { return; }
    for (const entry of entries) {
      const directory = path.join(folder, entry);
      try {
        for (const name of fs.readdirSync(directory)) {
          const file = path.join(directory, name);
          if (fs.lstatSync(file).nlink <= 1) fs.unlinkSync(file);
        }
        fs.rmdirSync(directory);
      } catch { /* still in use, or not ours to tidy */ }
    }
  }

  function place(stored, target) {
    fs.mkdirSync(path.dirname(target), { recursive: true });
    try {
      fs.linkSync(stored, target);
    } catch {
      // Another volume: a read-only copy, which prune() removes at the next start and the next request makes again.
      fs.copyFileSync(stored, target);
      fs.chmodSync(target, 0o400);
    }
  }

  globalThis[Symbol.for('dsh.ios.attachmentPath')] = stored => {
    const match = typeof stored === 'string' && STORED.exec(stored);
    if (!match) return undefined;
    const target = path.join(folder, match[1].slice(0, 16), match[2]);
    try {
      const original = fs.statSync(stored);
      let current;
      try { current = fs.lstatSync(target); } catch {}
      const same = current && (current.ino === original.ino || (current.nlink === 1 && current.size === original.size));
      if (!same) {
        if (current) fs.unlinkSync(target);
        // Before placing: a copy made on another volume has one link too.
        prune();
        place(stored, target);
      }
      return target;
    } catch {
      return undefined;
    }
  };

  prune();
};
