// app_guide: what this app can do and where it is in it, answered by the app (App/Prompts/AppGuidePrompts.swift). When to
// call it is in surface.cjs. See index.cjs.
module.exports = {
  description: 'What Pallas Agent itself can do on this device, where each thing is in the app (pages, buttons, settings, by the names on screen) and what is set up now. No parameters.',
  cancelled: 'cancelled: The request was cancelled.',
  timedOut: 'internal_error: The app did not answer. Say that you cannot look it up right now; do not guess where something is.',
};
