// Where a sign-in on a web page comes back to: a page on 127.0.0.1, on a port only this app has, that takes one answer
// with the state the app made. Also on the iPhone: MCP servers take localhost or https as the way back and no address of
// an app, so the answer comes here first, and `finish` (the app's own address) then closes the sign-in sheet.
'use strict';
const http = require('node:http');

const WAIT_MS = 10 * 60 * 1000;
const page = text => `<!doctype html><meta charset="utf-8"><title>Pallas</title><body style="font:16px -apple-system,sans-serif;text-align:center;padding-top:20vh">${text}</body>`;
const DONE = page('登录完成，可以回到 Pallas 了。<br>You can return to Pallas now.');
const FAILED = page('登录没有完成，请回到 Pallas 再试一次。<br>Sign-in didn’t finish. Go back to Pallas and try again.');

/**
 * Listens on a free port. Resolves to {port, answer(state), reopen(), cancel(), close()}: `answer` waits for the browser
 * to bring `state` to `path` and resolves to what else it brought (URLSearchParams); it rejects with `timedOut` or
 * `cancelled`. `reopen` listens again on the same port: iOS takes a suspended app's sockets away, and the person may
 * have been in another app for a code. `finish`: where the browser is sent then, instead of a page saying it is over.
 */
async function loopback(path, { finish } = {}) {
  let expected = '', settle, over = false;
  const answered = new Promise((resolve, reject) => { settle = { resolve, reject }; });
  answered.catch(() => {});
  const server = http.createServer((request, response) => {
    let query = null;
    try {
      const url = new URL(request.url, 'http://127.0.0.1'), states = url.searchParams.getAll('state');
      if (request.method === 'GET' && url.pathname === path && expected && states.length === 1 && states[0] === expected) query = url.searchParams;
    } catch { /* not an address: refused below */ }
    const headers = { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer', Connection: 'close' };
    if (!query) return response.writeHead(400, { ...headers, 'Content-Length': 0 }).end();
    if (finish) response.writeHead(302, { ...headers, Location: finish, 'Content-Length': 0 }).end();
    else response.writeHead(200, { ...headers, 'Content-Type': 'text/html; charset=utf-8' }).end(query.has('error') ? FAILED : DONE);
    settle.resolve(query);
  });
  const listen = port => new Promise((resolve, reject) => {
    const failed = error => { server.off('listening', ready); reject(error); }, ready = () => { server.off('error', failed); resolve(); };
    server.once('error', failed); server.once('listening', ready); server.listen(port, '127.0.0.1');
  });
  await listen(0);
  const port = server.address().port;
  server.on('error', () => {});
  const timer = setTimeout(() => settle.reject(Object.assign(new Error('timeout'), { timedOut: true })), WAIT_MS);
  timer.unref();
  return {
    port,
    answer: state => { expected = state; return answered; },
    async reopen() {
      if (over) return;
      if (server.listening) server.close();
      await listen(port);
      if (over) server.close();
    },
    cancel: () => settle.reject(Object.assign(new Error('cancelled'), { cancelled: true })),
    close: () => { over = true; clearTimeout(timer); server.close(); }
  };
}
module.exports = { loopback };
