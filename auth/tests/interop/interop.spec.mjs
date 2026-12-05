// The packed auth library against a real IdP (dex) in a real browser.
// Every verdict comes from outside the package: dex's SQLite store, the
// browser cookie jar, and the CDP virtual authenticator's credential list.
import { test, expect } from '@playwright/test';
import { DatabaseSync } from 'node:sqlite';

const APP = process.env.INTEROP_APP;
const EXPIRED_APP = process.env.INTEROP_EXPIRED_APP;
const DEX_DB = process.env.INTEROP_DEX_DB;
const EXPIRED_DEX_DB = process.env.INTEROP_EXPIRED_DEX_DB;
const PASSWORD = process.env.INTEROP_PASSWORD;
const USER_ID = '08a8684b-db88-4b73-90a9-3cd1661f5466';

// dex's subject is the base64url protobuf {1: user ID, 2: connector ID}.
const SUBJECT = Buffer.concat([
  Buffer.from([0x0a, USER_ID.length]), Buffer.from(USER_ID),
  Buffer.from([0x12, 'local'.length]), Buffer.from('local'),
]).toString('base64url');

function dex(path, sql, ...args) {
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    return db.prepare(sql).all(...args);
  } finally {
    db.close();
  }
}

function dexSessions(path, agent) {
  return dex(path, 'select id, user_id from auth_session where user_agent = ?', agent);
}

function unredeemed(path, code) {
  return dex(path, 'select id from auth_code where id = ?', code).length === 1;
}

// One context per case, tagged so dex's auth_session rows are attributable.
async function open(browser, testInfo) {
  const agent = `auth-interop ${testInfo.title}`;
  const context = await browser.newContext({ userAgent: agent, ignoreHTTPSErrors: false });
  const page = await context.newPage();
  return { agent, context, page };
}

async function jar(context, name) {
  return (await context.cookies()).find((c) => c.name === name);
}

// Starts sign-in at the app and submits dex's password form. Returns the
// authorize request's parameters and the callback URL dex redirected to.
async function signIn(page, app, { tamper } = {}) {
  // The app's login redirect is the navigation itself, so a route sees it; the
  // later hops through dex are redirects, which routes never see. A tamper
  // rewrites state on the way to dex, and dex returns that state to the callback.
  let authorize;
  const isLogin = (url) => url.href.startsWith(`${app}/auth/login?`);
  await page.route(isLogin, async (route) => {
    const reply = await route.fetch({ maxRedirects: 0 });
    const url = new URL(reply.headers().location);
    authorize = new URLSearchParams(url.searchParams);
    if (!tamper) return route.fulfill({ response: reply });
    url.searchParams.set('state', tamper(url.searchParams.get('state')));
    return route.fulfill({ response: reply, headers: { ...reply.headers(), location: url.toString() } });
  });
  await page.goto(`${app}/auth/login?next=/`);
  await page.fill('input[name=login]', 'ada@example.test');
  await page.fill('input[name=password]', PASSWORD);
  const [response] = await Promise.all([
    page.waitForResponse((r) => r.url().startsWith(`${app}/auth/callback?`)),
    page.click('button[type=submit]'),
  ]);
  await page.unroute(isLogin);
  return { authorize, callback: new URL(response.url()), response };
}

async function session(page) {
  return page.evaluate(async () => {
    const r = await fetch('/auth/session');
    return { status: r.status, body: await r.json() };
  });
}

async function logout(page) {
  await page.evaluate(() => {
    const form = document.createElement('form');
    form.method = 'POST';
    form.action = '/auth/logout';
    document.body.append(form);
    form.submit();
  });
}

test('code and PKCE sign-in sets a host-only session cookie and spends the code', async ({ browser }, testInfo) => {
  const { agent, context, page } = await open(browser, testInfo);
  const { authorize, callback, response } = await signIn(page, APP);
  expect(authorize.get('response_type')).toBe('code');
  expect(authorize.get('code_challenge_method')).toBe('S256');
  expect(authorize.get('code_challenge')).toMatch(/^[A-Za-z0-9_-]{43}$/);
  expect(authorize.get('state')).toBe(callback.searchParams.get('state'));
  expect(response.status()).toBe(302);
  await page.waitForURL(`${APP}/`);

  // dex enforces PKCE, so a spent code means it accepted the verifier.
  expect(unredeemed(DEX_DB, callback.searchParams.get('code'))).toBe(false);
  expect(dexSessions(DEX_DB, agent)).toEqual([expect.objectContaining({ user_id: USER_ID })]);

  const cookie = await jar(context, '__Host-session');
  expect(cookie).toMatchObject({ domain: 'localhost', path: '/', secure: true, httpOnly: true, sameSite: 'Lax' });
  const ttl = cookie.expires - Date.now() / 1000;
  expect(ttl).toBeGreaterThan(50);
  expect(ttl).toBeLessThanOrEqual(61);
  expect(await jar(context, '__Secure-preauth')).toBeUndefined();
  expect(await session(page)).toMatchObject({ status: 200, body: { subject: SUBJECT } });
  await context.close();
});

test('a tampered state is refused and leaves the code unredeemed', async ({ browser }, testInfo) => {
  const { agent, context, page } = await open(browser, testInfo);
  const flip = (s) => (s[0] === 'A' ? 'B' : 'A') + s.slice(1);
  const { authorize, callback, response } = await signIn(page, APP, { tamper: flip });
  // authorize holds the state the app issued; the callback carries the forgery.
  expect(callback.searchParams.get('state')).toBe(flip(authorize.get('state')));
  expect(response.status()).toBeGreaterThanOrEqual(400);
  expect(unredeemed(DEX_DB, callback.searchParams.get('code'))).toBe(true);
  expect(await jar(context, '__Host-session')).toBeUndefined();
  expect(dexSessions(DEX_DB, agent)).toHaveLength(1);
  await page.goto(`${APP}/`);
  expect((await session(page)).status).toBe(401);
  await context.close();
});

test('an expired ID token is refused after dex issues it', async ({ browser }, testInfo) => {
  const { context, page } = await open(browser, testInfo);
  const { callback, response } = await signIn(page, EXPIRED_APP);
  expect(response.status()).toBeGreaterThanOrEqual(400);
  // dex spent the code, so it did issue tokens; their exp is an hour past.
  expect(unredeemed(EXPIRED_DEX_DB, callback.searchParams.get('code'))).toBe(false);
  expect(await jar(context, '__Host-session')).toBeUndefined();
  await page.goto(`${EXPIRED_APP}/`);
  expect((await session(page)).status).toBe(401);
  await context.close();
});

test('a session read after renew_after slides the cookie expiry', async ({ browser }, testInfo) => {
  const { context, page } = await open(browser, testInfo);
  await signIn(page, APP);
  await page.waitForURL(`${APP}/`);
  const before = await jar(context, '__Host-session');
  const first = await session(page);
  await page.waitForTimeout(3000);
  const second = await session(page);
  const after = await jar(context, '__Host-session');
  expect(after.value).toBe(before.value);
  expect(after.expires - before.expires).toBeGreaterThan(2);
  expect(second.body.expires_at_ms - first.body.expires_at_ms).toBeGreaterThan(2000);
  await context.close();
});

test('logout ends the session in the app and at dex', async ({ browser }, testInfo) => {
  const { agent, context, page } = await open(browser, testInfo);
  await signIn(page, APP);
  await page.waitForURL(`${APP}/`);
  const held = await jar(context, '__Host-session');
  expect(dexSessions(DEX_DB, agent)).toHaveLength(1);
  expect(await jar(context, 'dex_session')).toBeDefined();

  // dex asks for confirmation unless the app sends a matching id_token_hint;
  // the browser must land back at the app without that page.
  await logout(page);
  await page.waitForURL(`${APP}/signed-out`, { timeout: 10_000 });
  expect(await jar(context, '__Host-session')).toBeUndefined();
  expect(await jar(context, 'dex_session')).toBeUndefined();
  expect(dexSessions(DEX_DB, agent)).toHaveLength(0);

  // The old cookie value is revoked in the app, not only dropped by the browser.
  await context.addCookies([{ name: held.name, value: held.value, url: `${APP}/`, secure: true, httpOnly: true, sameSite: 'Lax' }]);
  expect((await session(page)).status).toBe(401);
  // And dex asks for the password again rather than signing straight back in.
  await page.goto(`${APP}/auth/login?next=/`);
  await expect(page.locator('input[name=password]')).toBeVisible();
  await context.close();
});

test('a registered passkey signs in and advances its sign count', async ({ browser }, testInfo) => {
  const { context, page } = await open(browser, testInfo);
  await signIn(page, APP);
  await page.waitForURL(`${APP}/`);
  const cdp = await context.newCDPSession(page);
  await cdp.send('WebAuthn.enable');
  const { authenticatorId } = await cdp.send('WebAuthn.addVirtualAuthenticator', {
    options: {
      protocol: 'ctap2', transport: 'internal', hasResidentKey: true,
      hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true,
    },
  });
  const credentials = async () => (await cdp.send('WebAuthn.getCredentials', { authenticatorId })).credentials;

  const registered = await page.evaluate(async () => {
    const b64u = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    const dec = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
    const begin = await fetch('/auth/passkey/register/begin', { method: 'POST' });
    const ch = await begin.json();
    const cred = await navigator.credentials.create({ publicKey: {
      challenge: dec(ch.challenge), rp: { id: 'localhost', name: 'auth interop' },
      user: { id: dec(ch.user), name: 'ada', displayName: 'Ada' },
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }], attestation: 'none',
      authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
    } });
    const body = new URLSearchParams({ state: ch.state, id: b64u(cred.rawId),
      client: b64u(cred.response.clientDataJSON), attestation: b64u(cred.response.attestationObject) });
    const finish = await fetch('/auth/passkey/register/finish', { method: 'POST', body });
    return { status: finish.status, id: b64u(cred.rawId) };
  });
  expect(registered.status).toBe(204);
  const [made] = await credentials();
  expect(await credentials()).toHaveLength(1);
  expect(made).toMatchObject({ rpId: 'localhost', isResidentCredential: true });
  expect(Buffer.from(made.credentialId, 'base64').toString('base64url')).toBe(registered.id);
  expect(Buffer.from(made.userHandle, 'base64').toString()).toBe(SUBJECT);

  await logout(page);
  await page.waitForURL(`${APP}/signed-out`);
  expect(await jar(context, '__Host-session')).toBeUndefined();

  const asserted = await page.evaluate(async () => {
    const b64u = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    const dec = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
    const begin = await fetch('/auth/passkey/assert/begin', { method: 'POST' });
    const ch = await begin.json();
    const cred = await navigator.credentials.get({ publicKey: {
      challenge: dec(ch.challenge), rpId: 'localhost', userVerification: 'required' } });
    const body = new URLSearchParams({ state: ch.state, id: b64u(cred.rawId),
      client: b64u(cred.response.clientDataJSON), authenticator: b64u(cred.response.authenticatorData),
      signature: b64u(cred.response.signature), user: b64u(cred.response.userHandle) });
    const finish = await fetch('/auth/passkey/assert/finish', { method: 'POST', body });
    return { status: finish.status };
  });
  expect(asserted.status).toBe(200);
  const [used] = await credentials();
  expect(used.signCount).toBeGreaterThan(made.signCount);
  expect(await jar(context, '__Host-session')).toMatchObject({ secure: true, httpOnly: true, path: '/' });
  expect(await session(page)).toMatchObject({ status: 200, body: { subject: SUBJECT } });
  await context.close();
});
