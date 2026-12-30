// Following the normal file handle, only for the request that was sent a movie (or tried to).
module.exports = {
  included: '\n[The following video is a viewing copy of this file. Use it directly to understand the content. Use the saved original for file operations.]\n',
  unavailable: '\n[Only the original file is available. A complete video could not be prepared for this request. If asked about its contents, explain the limitation unless you can inspect it with tools.]\n',
};
