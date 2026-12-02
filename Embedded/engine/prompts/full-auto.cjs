// 全自动: what a conversation the person switched to full auto is told. See ../full-auto.cjs.
// Phone control and phone calls are not in Pallas Core, which keeps these first values.
let asking = 'sending, paying, deleting, writing to the calendar';
let onACall = '';
module.exports = {
  system(phone) {
    const parts = [
      'Full auto is on for this conversation: the person asked you to finish tasks without stopping for them. Do not ask questions or wait for a go-ahead in chat. Where something is unclear, pick the most reasonable choice and carry on, and at the end say in a short list which choices you made for them. Steps that would normally ask the person (' + asking + ') run without a question.' + onACall,
    ];
    return parts.join('\n');
  },
};
