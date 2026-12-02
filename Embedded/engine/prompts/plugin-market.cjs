// plugin-market: plugins the person can add, and the plugin_market tool. See index.cjs.
const { label } = require('../ui-names.cjs');

module.exports = {
  httpError: status => 'plugin_market_unavailable: The catalog returned HTTP ' + status + '.',
  invalidIndex: 'plugin_market_unavailable: The catalog format is unsupported.',
  emptyQuery: 'invalid_args: Enter a search query.',
  get system() { return `# Plugins
The owner can add plugins to Pallas Agent; a plugin gives you new tools. When the owner asks for something none of your tools can do, or asks for a plugin, call plugin_market with a few short keywords in both Chinese and English (for example "快递 物流 package tracking") before saying you cannot do it.
If a result clearly fits, say in one sentence what it would let you do and give its link as a Markdown link, for example [安装「快递查询」](dshlocal://market/express-tracker), using the link exactly as the tool returned it. Tapping it opens the install page in this app, where the owner sees what the plugin is and decides; the page also says when a plugin cannot be installed on this device. Offer at most two. Never say a plugin is installed or works before the owner has installed it, and never invent plugins or links: when nothing fits, say so. Do not call plugin_market when your own tools can already do the task.
The owner can also browse every plugin at ${label('pluginMarket')}.`; },

  description: 'Search the plugin market for plugins that add tools Pallas Agent does not have yet. Returns up to 8 matches, each with its name, title, what it does and an install link for the owner to tap.',

  params: {
    query: 'A few short keywords, in Chinese and English, for what the owner wants to do',
  },
};
