// Signing in to an MCP server on its own web page (OAuth, as the MCP specification has it), for the servers of this device
// (mcp-servers.cjs) and, on the Mac, for the ones a member of a room has to itself (the Mac app’s member-mcp.mjs).
// The engine's MCP client only knows fixed headers: patches/mcp-client.diff has it ask `dsh.pallas.mcpTransport` for each
// connection's fetch, which puts the server's access token on the request, gets a new one when the server refuses it, and
// otherwise notes that the person has to sign in. Tokens stay in the engine's credential store (on the iPhone the
// keychain), one record per server; nothing here writes them anywhere else.
'use strict';
const { createHash, randomBytes } = require('node:crypto');
const loopbacks = require('./loopback.cjs');

// Loaded when a server first asks for a sign-in: this file is there from the engine's first moment.
const sdk = () => import('@modelcontextprotocol/client');

/** The device's own servers, as an owner. The first build was the Mac's, and sign-ins are kept under this word. */
const DEVICE = 'mac';
/** Carries which server a member's connection is for to the hook, which takes it off again: it never goes out. */
const MARK = 'x-pallas-server';
const CALLBACK = '/mcp/callback';
const EARLY_MS = 30000, STORE_WAIT_MS = 5000, REVOKE_MS = 5000;
const fail = code => Object.assign(new Error(code), { code });
/** One record per owner and server name; the store takes lower-case letters and digits only. */
const serverKey = (owner, name) => 's' + createHash('sha256').update(owner + '\0' + name).digest('hex').slice(0, 40);
const mine = headers => Object.keys(headers || {}).some(name => name.toLowerCase() === 'authorization');
const stamped = tokens => ({ ...tokens, until: Number.isFinite(tokens.expires_in) ? Date.now() + tokens.expires_in * 1000 : 0 });
/** Only a page of the web, or of this device itself (a server being tried out), is opened for a sign-in. */
const opens = url => url.protocol === 'https:' || url.protocol === 'http:' && ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname);

/**
 * `open(url, {owner, name})` shows a page in the person's browser and `shut({owner, name})` says that nobody waits for it
 * any more; `changed()` says that some server's sign-in stands otherwise now. `finish`: see loopback.cjs.
 */
function createMcpLogin({ open, shut = () => {}, changed, finish, loopback = loopbacks.loopback }) {
  let store;
  const ready = Promise.withResolvers();
  const needed = new Map(), renewing = new Map(), flows = new Map(), unsaved = new Map();
  const attach = credentials => { store = credentials; ready.resolve(); };
  const record = async key => (await import('@deepseek-ai/dsh-credentials')).credentialKey('pallas-mcp', key);
  async function read(key) {
    if (unsaved.has(key)) return unsaved.get(key);
    // A server set up long ago connects as the engine starts, which may be before the store is there.
    if (!store) await Promise.race([ready.promise, new Promise(resolve => setTimeout(resolve, STORE_WAIT_MS).unref())]);
    return (await store?.readRecord(await record(key)))?.payload;
  }
  /** `renewed`: for a server that is still there; one removed in the meantime stays forgotten. */
  async function write(key, payload, renewed) {
    const kept = JSON.parse(JSON.stringify(payload));
    // A service that gives a new refresh token takes the old one back: one that could not be stored is used all the same.
    unsaved.set(key, kept);
    await store.modifyRecord(await record(key), async before => renewed && !before ? undefined : { kind: 'grant', payload: kept });
    if (unsaved.get(key) === kept) unsaved.delete(key);
  }
  async function need(key, response) {
    needed.set(key, response ? (await sdk()).extractWWWAuthenticateParams(response) : needed.get(key) ?? {});
    changed();
  }

  /** A new access token, asked for once however many requests wait for it; null when there is none to be had now. */
  function renew(key, refused) {
    let turn = renewing.get(key);
    if (!turn) renewing.set(key, turn = (async () => {
      const { OAuthError, OAuthErrorCode, refreshAuthorization } = await sdk(), grant = await read(key), had = grant?.tokens;
      // Another request already had it renewed.
      if (had?.access_token && had.access_token !== refused) return had.access_token;
      if (!had?.refresh_token) return null;
      let tokens;
      try {
        tokens = await refreshAuthorization(grant.discovery.authorizationServerUrl, { metadata: grant.discovery.authorizationServerMetadata,
          clientInformation: grant.client, refreshToken: had.refresh_token, ...(grant.resource && { resource: grant.resource }) });
      } catch (error) {
        // Only a server that says the grant is over ends it. One that cannot be reached is asked again later.
        const gone = [OAuthErrorCode.InvalidGrant, OAuthErrorCode.InvalidClient, OAuthErrorCode.UnauthorizedClient];
        if (error instanceof OAuthError && gone.includes(error.code)) await write(key, { ...grant, tokens: null }, true).catch(() => {});
        return null;
      }
      await write(key, { ...grant, tokens: stamped({ ...had, ...tokens }) }, true).catch(() => {});
      return tokens.access_token;
    })().finally(() => renewing.delete(key)));
    return turn;
  }
  function authorized(key) {
    return async (input, init = {}) => {
      // A token goes to the server it was given for, also when a server of the same name has another address by now.
      const kept = async () => { const grant = await read(key); return grant?.origin === new URL(input).origin ? grant.tokens : undefined; };
      const send = token => {
        const headers = new Headers(init.headers);
        if (token) headers.set('Authorization', 'Bearer ' + token);
        return fetch(input, { ...init, headers });
      };
      const tokens = await kept();
      let token = tokens?.access_token, renewed;
      if (token && tokens.until && tokens.until - Date.now() < EARLY_MS) token = await renew(key, token) ?? token;
      let response = await send(token);
      if (response.status === 401 && token && (renewed = await renew(key, token))) { await response.body?.cancel(); response = await send(renewed); }
      // A server that could not be reached for a new token is no reason to sign in again.
      if (response.status === 401 && (renewed || !(await kept())?.refresh_token)) await need(key, response);
      else if (response.ok && needed.delete(key)) changed();
      return response;
    };
  }
  /** What the MCP client connects a web server with (patches/mcp-client.diff). */
  function transport(config) {
    const { [MARK]: marked, ...headers } = config.headers || {};
    // A server the person gave a key to is asked with that key alone.
    return { requestInit: { headers }, ...(!mine(headers) && { fetch: authorized(marked || serverKey(DEVICE, config.serverName)) }) };
  }

  /** The person signs in on the server's own page. Resolves once the tokens are kept. */
  async function signIn(owner, name, url) {
    const key = serverKey(owner, name), who = { owner, name };
    flows.get(key)?.cancel();
    const { auth } = await sdk();
    const back = await loopback(CALLBACK, { finish }), flow = { cancel: back.cancel, reopen: back.reopen };
    flows.set(key, flow); changed();
    const state = randomBytes(24).toString('base64url'), redirect = `http://127.0.0.1:${back.port}${CALLBACK}`;
    const held = {}, hint = needed.get(key) || {};
    const provider = {
      redirectUrl: redirect, state: () => state,
      clientMetadata: { client_name: 'Pallas', redirect_uris: [redirect], response_types: ['code'], token_endpoint_auth_method: 'none' },
      // The page comes back to a port of this sign-in, so each one registers for itself.
      clientInformation: () => held.client, saveClientInformation: client => { held.client = client; },
      tokens: () => undefined, saveTokens: tokens => { held.tokens = stamped(tokens); },
      codeVerifier: () => held.verifier, saveCodeVerifier: verifier => { held.verifier = verifier; },
      discoveryState: () => held.discovery, saveDiscoveryState: discovery => { held.discovery = discovery; },
      saveResourceUrl: resource => { held.resource = String(resource); },
      redirectToAuthorization: async page => { if (!opens(page)) throw fail('mcp-login-unsupported'); await open(page.href, who); },
    };
    const where = { serverUrl: url, ...(hint.scope && { scope: hint.scope }), ...(hint.resourceMetadataUrl && { resourceMetadataUrl: hint.resourceMetadataUrl }) };
    try {
      const answered = back.answer(state);
      try { await auth(provider, where); }
      // The server takes no new apps by itself, or says nothing about where to sign in.
      catch (error) { throw error.code === 'mcp-login-unsupported' || !held.client ? fail('mcp-login-unsupported') : error; }
      const answer = await answered;
      if (!answer.get('code')) throw fail('mcp-login-refused');
      await auth(provider, { ...where, authorizationCode: answer.get('code'), ...(answer.has('iss') && { iss: answer.get('iss') }) });
      await write(key, { origin: new URL(url).origin, client: held.client, discovery: held.discovery, resource: held.resource || null, tokens: held.tokens });
      needed.delete(key);
    } catch (error) {
      throw error.timedOut ? fail('mcp-login-timeout') : error.cancelled ? fail('mcp-login-cancelled') : String(error.code).startsWith('mcp-login-') ? error : fail('mcp-login-failed');
    } finally {
      back.close();
      // One that took its place has the page now.
      if (flows.get(key) === flow) { flows.delete(key); shut(who); }
      changed();
    }
  }
  /** Drops the tokens, here and, where it offers that, at the server. */
  async function forget(owner, name) {
    const key = serverKey(owner, name);
    flows.get(key)?.cancel(); needed.delete(key);
    const grant = await read(key);
    if (!grant) return;
    unsaved.delete(key);
    await store.deleteRecord(await record(key));
    const revoke = grant.discovery?.authorizationServerMetadata?.revocation_endpoint, token = grant.tokens?.refresh_token || grant.tokens?.access_token;
    if (revoke && token && opens(new URL(revoke))) {
      await fetch(revoke, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, signal: AbortSignal.timeout(REVOKE_MS),
        body: new URLSearchParams({ token, client_id: grant.client?.client_id || '' }) }).catch(() => {});
    }
  }
  return { attach, transport, signIn, forget, cancel: (owner, name) => flows.get(serverKey(owner, name))?.cancel(),
    /** The app is in front again: whatever waits for a page listens anew (loopback.cjs). */
    reopen: () => Promise.allSettled([...flows.values()].map(flow => flow.reopen())),
    /** 'waiting': its page is open in the browser; 'needed': the server wants the person to sign in; 'done': they have. */
    async state(owner, name) { const key = serverKey(owner, name); return flows.has(key) ? 'waiting' : needed.has(key) ? 'needed' : (await read(key))?.tokens ? 'done' : ''; },
    needed: (owner, name) => needed.has(serverKey(owner, name)) };
}
module.exports = { DEVICE, MARK, createMcpLogin, serverKey };
