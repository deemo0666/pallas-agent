// Older paired hosts carry native failures inside the value envelope. Keep the wire formats
// interoperable while delivering failures through the tool's rejected-promise path.
exports.finish = function finish(callback, reply) {
  if (!callback) return;
  if (typeof reply.error === 'string' && reply.error) return callback(new Error(reply.error));
  const value = String(reply.value ?? '');
  let envelope;
  try { envelope = JSON.parse(value); } catch { /* Successful plain text is also supported. */ }
  if (envelope?.ok === false && typeof envelope.error?.code === 'string' && typeof envelope.error.message === 'string') {
    return callback(new Error(envelope.error.code + ': ' + envelope.error.message));
  }
  callback(null, value);
};
