// compaction: what a summary request reads when the conversation is too long for one request to the model and is
// summarised in parts (compaction-fit.cjs). The summary instruction itself is the engine's own
// (@deepseek-ai/dsh-compaction-basic), which already treats a <compacted-summary> block as the summary so far.
// See index.cjs.
module.exports = {
  /** The summary of the parts already summarised, ahead of the next part's messages. */
  earlier: summary => `Summary of the earlier part of this conversation, written in an earlier pass because the whole conversation does not fit in one request:\n<compacted-summary>\n${summary}\n</compacted-summary>`,
  /** Where the middle of a message too long for one request was left out. */
  cut: chars => `[… ${chars} characters left out here: the message is too long for one summary request …]`,
  /** An image left out of a message too large for one request. */
  image: '[an image was here, left out: the message is too large for one summary request]',
  /** Older messages left out because summarising all of them would take too many requests. */
  dropped: count => `[${count} older messages are left out here: there were too many to summarise.]`,
};
