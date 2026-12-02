// Names of the app's pages as the person sees them, in the interface language, so prompts that
// send the person somewhere use the exact label on screen. The app passes them as JSON in its
// launch arguments (a language change takes a relaunch anyway); English is the fallback.
const names = {
  remoteHost: 'My Devices',
  authorizedFolders: 'Authorized Folders',
  pluginMarket: 'Library → Capabilities → Plugins → Plugin Market',
  importPlugin: 'Library → Capabilities → Plugins → Add Plugin',
  phoneControl: 'Settings → Phone Control',
  // Not a page: the conversation title menu's item that stops the reply under way.
  stopReplying: 'Stop Replying',
  // Not a page: what the device is called (iPhone, iPad), for prompts that say where they run.
  device: 'iPhone',
};

let assistantName = 'Pallas';
exports.assistantName = () => assistantName;
exports.setAssistantName = value => {
  if (typeof value === 'string') assistantName = value.trim() || 'Pallas';
};

exports.set = function set(json) {
  try {
    const given = JSON.parse(json || '{}');
    exports.setAssistantName(given.assistantName);
    for (const key of Object.keys(names)) {
      if (typeof given[key] === 'string' && given[key].trim()) names[key] = given[key].trim();
    }
  } catch {}
};

/** The on-screen label for `key`, quoted for a prompt. */
exports.label = key => '"' + names[key] + '"';

/** The feature a page is for, by the last part of its label ("Phone Control" of "Settings → Phone Control"), unquoted. */
exports.feature = key => names[key].split(' → ').pop();

/** What this device is called ("iPhone", "iPad"), unquoted. */
exports.device = () => names.device;
