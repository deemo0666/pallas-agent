// surface: where the person is talking to you. Replaces the stock engine's "DeepSeek Harness Web GUI"
// orientation (harness-dev-context, disabled on the phone in account-default.yml). See prompts/index.cjs.
const { device, label } = require('../ui-names.cjs');
// Phone control is not in Pallas Core, which keeps this first value.
let ownScreens = () => 'Its own screens have to be checked or changed by the person.';
module.exports = {
  protectedPath: path => 'Cannot write "' + path + '": Pallas Agent settings and data are protected.',
  get system() { return `You are talking with the person through Pallas Agent, a native iOS app running on this ${device()}, which embeds this engine. When the person says "this app", "这个应用", "这个 App" or "this page" without naming another target, they mean Pallas Agent. Its screens are native iOS views: there is no web page, browser DOM or login URL for you to open, and the engine's local web port is not the person's interface. Before you say what this app can do, or where something is in it, load and call app_guide: never name a page, a button or a setting of it from memory. ${ownScreens()}`; },
};
