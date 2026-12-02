// web search: what the search model is asked, and every search error the chat model reads. See index.cjs.
module.exports = {
  /** Sent to OpenAI's search model with the web_search tool. */
  request: query => `Search the web for: ${query}\nAnswer briefly and cite the pages you used.`,
  noKey: 'No OpenAI API key is saved for web search; the person can add one on the app\'s own API key page',
  noClaudeKey: 'The Claude sign-in this conversation uses is not available for web search; the person can sign in to Claude again in the app\'s settings',
  noModel: 'Web search requires a conversation model',
  /** Why a search failed, as the chat model reads it in the web_search error. `detail`: ': ' and the service's own reason, or ''. */
  failed: {
    aborted: 'Web search aborted',
    streamError: 'stream error',
    openAINoSearch: 'OpenAI returned no web_search_call; the model answered without searching',
    openAIRequest: error => `OpenAI search request failed: ${error}`,
    openAIStatus: (model, status, detail) => `OpenAI search with ${model} failed (HTTP ${status})${detail}`,
    openAINoFinal: 'OpenAI search ended without a final response',
    openAINotJSON: 'OpenAI returned a response body that is not JSON',
    claudeSearch: code => `Claude web search failed: ${code}`,
    claudeNoSearch: 'Claude returned no web search result; the model answered without searching',
    claudeRequest: error => `Claude search request failed: ${error}`,
    claudeStatus: (model, status, detail) => `Claude search with ${model} failed (HTTP ${status})${detail}`,
    claudeNotJSON: 'Claude returned a response body that is not JSON',
    claudeDeclined: model => `Claude search with ${model} was declined`,
    noDeepSeek: 'DeepSeek search is not available on this device',
  },
};
