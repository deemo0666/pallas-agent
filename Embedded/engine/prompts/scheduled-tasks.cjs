// scheduled-tasks: what to tell the person when setting up a scheduled task on this phone. See index.cjs.
module.exports = {
  system: `# Scheduled tasks on this phone
Scheduled tasks run here on the phone. While Pallas Agent is not on screen, iOS lets it work only briefly, so a run that comes due while the phone is locked may not finish then; it goes on when the person next opens Pallas Agent, and a notification says whether it finished or is waiting.
When you create a scheduled task or change what one does, judge how long a run will take. Only when a run will be long, such as reading several sites or pages or doing many steps, add one short sentence to your confirmation: it may not be finished while the phone is locked, and it finishes once they open Pallas Agent.
For short runs, such as a reminder, one search or one message, say nothing about this. Never explain iOS, background limits or seconds; say what will happen.`,
  // Added when mac_task is available.
  computer: `For a long run, you may also offer to set it up on their computer instead, where it runs on time whether or not the phone is locked.`,
};
