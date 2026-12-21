# Auth

## Browser sessions and renewal

`auth.create(tx, t, registration, principal, ttl_ms, lifetime_ms)` stores a session that
expires `ttl_ms` after creation and returns it as an `auth.Session`. `lifetime_ms` is its
maximum lifetime, fixed at creation and at least `ttl_ms`: no renewal moves the expiry past
creation plus `lifetime_ms`. The returned `id` is the one `verify`, `verify_and_renew` and
`revoke` use for the registration's cookie, and renewal never changes it, so per-session data
such as a provider logout `sid` can be keyed on it.

`auth.renew(mut tx, t, proof, ttl_ms)` slides a verified session's expiry to
`min(now + ttl_ms, created + lifetime_ms)`. The expiry never moves earlier, and the
session keeps its id and cookie value. A revoked or expired session returns `Rejected`.

For cookie-bearing HTTP requests, `auth.verify_and_renew(mut tx, t, cookie, ttl_ms,
renew_after_ms)` verifies the session and writes a renewal only when the interval has
elapsed. It returns the session and a boolean indicating whether to refresh the cookie.
Pass zero for `renew_after_ms` to skip automatic renewal.

`verify`, the Runner adapter behind `auth.transact`, the session monitor and new scoped tokens
read the renewed expiry. A wire bound before the renewal keeps the expiry it bound with and
closes then; the client binds again to pick up the later expiry. Revoking the session still
closes that wire through the session monitor.

## Browser origin checks

Use `auth.browser_origin` for HTTPS. The constructor lowercases the ASCII scheme and
host, removes the default port, and preserves any other valid port. Use
`auth.browser_origin_loopback` for HTTP on `127.0.0.1`, `localhost`, or `[::1]`.
`auth.browser_origin_http_explicit` opts into a specific non-loopback HTTP preview
origin. Passkey relying parties require HTTPS.

`auth.origin_policy` trusts one origin. `auth.origin_policy_with` can also trust
explicit cross-origin peers. On unsafe cookie-bearing requests, `auth.check_csrf`
checks `Sec-Fetch-Site` and `Origin`, with an exact-origin fallback for browsers that
omit Fetch Metadata. Use `auth.check_stream_csrf` for SSE and WebSockets and
`auth.check_login_csrf` for unauthenticated or self-posting auth forms (which require a
trusted `Origin` header and refuse missing `Origin`, `Origin: null` and cross-origin posts).
`auth.validate_return_to`
checks the destination against a relative-path or explicit origin policy.

## OIDC at the HTTP edge

Configure a static `auth.oidc_client.ProviderSpec` or obtain one with
`auth.oidc_client.discover_provider`. Start an `OidcRuntime` with the application's network
and clock grants. Discovery requires an exact issuer match and carries the issuer's
asymmetric signature allowlist into verification. The runtime narrows any client secret to the token endpoint's
TLS host. With `ClientSecretBasic`, supply a Secret containing the already Base64-encoded
RFC 6749 client credentials. With `ClientSecretPost`, supply the original Secret. Public
PKCE clients accept no Secret. The explicit `LoopbackHttpTestOnly` transport sends only
public-client PKCE credentials over HTTP, confined to numeric loopback addresses.

`auth.edge` provides login, callback, session, and logout handlers. Pass scoped functions
that connect those handlers to the application's transactions. The login transaction uses
`auth.begin_oidc_flow` to record the redirect and optional application metadata. The
callback computes `auth.challenge_proof` outside the Store and passes the digest to
`auth.claim_oidc_flow`. A successful claim spends the ceremony before the client sends the
authorization code. The callback exchanges that code once and passes the request-local
`TokenReply` and the exchange deadline to the verifier hook. It generates a session
registration after the verifier returns an identity, then calls the completion transaction.
The callback clears the pre-authentication cookie on success and refusal.
`oidc_client.provider_issuer` and `oidc_client.provider_client_id` read the validated
provider identity from the client, so `begin_tx` passes them to `auth.begin_oidc_flow`
without keeping its own copy. The client secret has no accessor.

Use `oidc_client.verify` for standard OIDC or OAuth user-info. `OidcIdToken` requires
`include_nonce: true`, which discovery sets. `OAuth2UserInfo` takes the TLS endpoint,
its host and an explicit subject selector. `TextField("sub")` requires a nonempty string.
`TextOrUnsignedField("id")` accepts nonempty text or an unsigned 64-bit integer rendered
in decimal. Pure OAuth can omit the nonce. Both modes send state and S256 proof.

Use `SignedTokens` with public keys and an application verifier for issuer-specific token
responses. `has_id_token` reports member presence, including invalid values. Verify a
present ID token with `verify_id_token` using the ceremony nonce. For a signed access
token, `verify_access_jwt` checks the signature, issuer, times and an explicit client
binding only: it does not require a subject, so an access token with no `sub` still
passes. `Audience` requires the token's only audience to be the client ID;
`StringClaim(name)` requires the named claim to equal it and the token to name no
audience. `extension_object` reads a named
application response object. Bind any profile data used for sign-in to the verified
subject, and treat the subject as optional unless `claims.sub` is present. Token
values stay inside the reply, except the ID token an `OidcEndSession` client returns as its
logout hint.

`VerifiedIdentity.logout_hint` is what the provider needs to end this sign-in: the
verified ID token for `OidcEndSession`, the `sid` for `FrontChannel`, and nothing for
`LocalOnly`. Store it with the session `auth.create` returns and return it from the
logout transaction. `LocalOnly` leaves logout at the application. `OidcEndSession(endpoint)`
adds `id_token_hint` and `post_logout_redirect_uri`, as RP-Initiated Logout 1.0 lets a
provider require. `FrontChannel(endpoint, session_param, return_param)` adds the session ID
and return target using the configured parameter names. Both provider modes omit the provider
redirect when the hint is missing or empty, so a passkey session ends locally. The edge applies the
application's return policy and checks POST and CSRF before revoking the local session.
An empty logout target drops the provider redirect but still revokes the session and
clears the browser cookie.

`auth.cookie` handles repeated Cookie fields and refuses ambiguous names. Its standard
HTTPS cookies use `__Host-` for sessions and `__Secure-` for scoped pre-authentication.
`clear_cookie` sends both epoch `Expires` and `Max-Age=0` with the configured scope.

The runtime verifies JWTs with a bounded `auth.jwks` cache. A key miss can request one
rate-limited refresh. Successful refreshes replace the snapshot, and verification refuses
stale keys. `auth.oidc_client.verify_backchannel_logout` verifies a logout token and returns
its `jti` and session or subject. The application owns replay tracking and revocation.

## Scoped bearer credentials

Use `auth.mint_scoped` to issue a short-lived token for one issuer, audience and
action. Pass the compact token as UTF-8 bytes in the generated client's `credential`
option. The client sends `Authorization: Bearer <token>` on the `hirsel.11` upgrade.
The binder receives the complete Authorization value. See the
[SDK client example](https://github.com/hirsel-lang/hirsel/blob/main/docs/spec/sdk.md#scoped-bearer-credentials).

Bind `hirsel.ai/auth@3` under the `auth` alias in the Place manifest. In its
bind mint, configure the verifier with the key, algorithm
and accepted scope. The key and clock reach `bind_app` through the per-bind grant.

```hirsel
type ReadGrant: send {
    token: auth.ScopedCredential,
    clock: Clock
}

fn read_grant(take key: std.jwt.PublicKey, clock: Clock) -> ReadGrant {
    let scope = auth.Scope(issuer: "accounts", audience: "library", action: "read")
    ReadGrant(token: auth.scoped_credential(take key, EdDsa, take scope), clock: clock)
}

fn bind_app(g: ReadGrant, credential: Bytes) -> Result[runner.BindAnswer[runner.BoundCaller], runner.BindRefusal] {
    let session = (code.callable(g.token.bind))(g.token.verifier, credential, host.wall_ms(g.clock))?
    runner.check_subject_length(list.len(session.subject))?
    Ok(Named(runner.BoundCaller(origin: None, caller: store.Caller(issuer: 7u8, subject: clone(session.subject)),
        expires_at_ms: Some(session.expires_at_ms))))
}
```

Neither a session cookie nor a scoped token grants a WebSocket origin. The
session's `origin` identifies its Store. Even an HTTPS audience is not an
origin grant. Both binders return `origin: None`, so Runner refuses an
upgrade under `granted_origin()` without independent verification.

This Place assigns Caller issuer `7` to subjects from its trusted accounts
issuer for this scope. The app supplies `code.describe(bind_app)` to `runner.wire`
for Hello, or to `runner.bind_credential` when an app-owned front opens a private
session. Both pass the credential and the per-bind grant to the same function.
The verifier checks the signature, scope and exclusive expiry. A failed check
returns `Rejected`, which the Runner sends as J5 (WebSocket Close 1008) before
Welcome. The token's end (`auth.scoped_expiry`) bounds only when the token is accepted.
The returned Session keeps its own expiry, so a bound wire lives until the source session ends.

## OAuth 2.0 authorization code

Use RFC 6749 §4.1 with RFC 7636 PKCE S256 for third-party APIs that grant an access
token. OIDC sign-in is this flow plus ID-token
verification: `exchange_oidc` sends the same token request and reads the same response.

1. `auth.fresh_challenge(r)` gives the verifier for the browser's HttpOnly pre-auth cookie and
   a seed. `auth.begin_oauth2(mut tx, t, client, seed, ttl_ms) -> Result[String, Error]` stores
   a challenge row keyed by `state` (with the client and its scopes, and only the verifier's
   S256 digest) and returns the authorization URL with `response_type=code`, `client_id`,
   `redirect_uri`, `scope` (space-joined), `state`, `code_challenge` and
   `code_challenge_method=S256`. The endpoints must be `https`, and `client.resource_names`
   must list at least one TLS-3 name pattern (`api.example.test`, `*.resources.example.test`).
2. On the redirect, `auth.claim_oauth2(mut tx, t, state, browser) -> Result[Claim, Error]`
   deletes the row. A second claim of the same state, a foreign browser or an expired state is
   `Rejected`. The state is spent before the code is disclosed.
3. Create one `auth.exchanger(n, tasks, clock, take trust)` for the caller. Outside the
   transaction, `auth.exchange_oauth2(exchanger, take claim, code, client_secret, deadline_ns)
   -> Result[Grant, OAuth2Error]` POSTs `grant_type`,
   `client_id`, `redirect_uri`, `code`, `code_verifier` and, for a confidential client,
   `client_secret` (RFC 6749 §2.3.1 body form). The code, verifier and secret travel only as
   sealed segments to the token endpoint's TLS name, and the pool follows no redirect.
4. `auth.refresh_oauth2(exchanger, client, refresh_token: Secret[Bytes], client_secret, deadline_ns)
   -> Result[Grant, OAuth2Error]` (RFC 6749 §6) sends
   `grant_type=refresh_token`, with the refresh token as a sealed segment.

`client_secret` is an `Option[Secret[Bytes]]` whose uses allow `tls_send` to the token endpoint's
name, from the same per-Place grant as the rest of the client configuration. It is never
written to a table or a log. Pass `None` for a public client. OIDC confidential clients
use `client_secret_post` (OpenID Connect Core §9) with the same sealed field.

Parse trusted JWKS with `auth.parse_provider_jwks` before installing it with
`auth.cache_provider`. Load it from a snapshot with `auth.load_provider_jwks` before
opening the transaction for `auth.finish_oidc`. The latter checks that the installed
JWKS still matches the parsed set and consumes the ceremony only after verification.

A `Grant` holds `access_token: Secret[Bytes]`, `token_type`, `expires_at_ms: Option[u64]` (receipt
time plus `expires_in`), `refresh_token: Option[Secret[Bytes]]` and `scope` (the requested scope when
the provider omits it). This API receives the response body as ordinary HTTP bytes. The JSON parser
reads the tokens before sealing them for subsequent use. Recording can capture the
response. Use this API only where the caller may read both tokens. The access token
allows TLS sends to the configured resource names. The refresh token allows TLS sends
to the token endpoint's host, including other paths on that host. After a
refresh, `refresh_token` is the rotated token, or a share of the one sent when the provider
keeps it.

`OAuth2Error` is `Provider(ErrorCode)` for an RFC 6749 §5.2 error body in a 400, 401,
or 200 response, where
`ErrorCode` is `InvalidRequest`, `InvalidClient`, `InvalidGrant`, `UnauthorizedClient`,
`UnsupportedGrantType`, `InvalidScope` or `Unrecognized`, or `Local(Error)`: `Rejected` for a
refused state, a malformed or incomplete response or another status, `Unavailable` for a
transport failure or a 5xx.

## OAuth 2.1 authorization server

`auth.oauth_server` is an authorization server for public clients, such as MCP clients and CLIs,
that call a `mcp.server.mount_bearer` resource. It follows OAuth 2.1 with RFC 8414 metadata,
RFC 7591 dynamic registration, RFC 7636 PKCE (S256 only), RFC 8707 resource indicators and
RFC 9207 `iss` on the authorization response.

`oauth_server.server(cfg) -> Result[Server, ConfigError]` checks a `Config`:

- `issuer`: `https`, or `http` on a loopback host, with no query, fragment or trailing slash.
  The metadata document is served at `/.well-known/oauth-authorization-server` followed by the
  issuer's path (RFC 8414 §3).
- `authorize_path`, `token_path` and `register_path`: the endpoints, below the issuer's origin.
- `resources`: the canonical resource identifiers tokens may name. A token's `aud` is the one
  its authorization asked for.
- `scopes`: the scope words clients may ask for; empty for none.
- `clients`: static public clients, such as a CLI, with their exact redirect URIs.
- `sign_in` and `return_to_param`: where a request without a session is sent, with the
  authorization request's target as the return parameter.
- `origin`: the `auth.OriginPolicy` that the consent form's POST must pass.
- `code_ttl_ms` (at most 10 minutes), `consent_ttl_ms`, `refresh_ttl_ms` and `access_max_s`.
- `client_ttl_ms`, `unused_clients_max`, `unused_clients_per_source_max`,
  `used_client_idle_ms` and `trusted_proxy` bound dynamic registration: every limit and
  lifetime field must be nonzero (`DEFAULT_UNUSED_CLIENTS_PER_SOURCE_MAX` is 8 and
  `DEFAULT_USED_CLIENT_IDLE_MS` is 30 days). A registered client that completes no code
  exchange within `client_ttl_ms` (24 hours is a good default) ends and is swept; while
  `unused_clients_max` (say 1024) such clients are live globally, or
  `unused_clients_per_source_max` are live for the request's source key, `register` answers
  429 with `Retry-After`. IPv4 keys on the full address (v4-mapped IPv6 keys as IPv4), and
  IPv6 keys on its `/64` prefix. With `trusted_proxy: None`, the source is the transport
  peer; with `Some(TrustedProxy(peers, header))` (for example `Fly-Client-IP` or
  `CF-Connecting-IP`), a request whose transport peer matches one of `peers` must supply the
  client IP as one literal in a single `header` field, and `register` answers 400 when that
  field is missing, repeated, a list or malformed. Forwarded headers from untrusted peers are
  ignored. A `peers` entry with a zero-bit prefix (`0.0.0.0/0`, `::/0`) would trust every peer,
  so `server` refuses it with `BadProxy`. A request over a Unix socket is charged to one shared
  `"unix"` source key; that is meant for a local-only listener. A used registered client with no live refresh family and no use within
  `used_client_idle_ms` is swept the same way. Static `Config.clients` are never swept.

`oauth_server.mount(mut routes, server, handler)` adds the metadata, authorize (GET and POST),
token and register routes. Only metadata, token and register answer CORS preflights. Route
functions cannot capture, so `handler` is the application's route function and calls
`oauth_server.serve` with three hooks:

- `session(req) -> Result[Option[String], auth.Error]`: the signed-in principal, or `None` to
  redirect to `sign_in`.
- `consent(req, ask) -> Result[Consent, auth.Error]`: `Render(response, app)` for a consent
  page, or `Approve(app)` or `Deny` to decide now. `app` is opaque data the application
  chooses, such as which connection the user is asked to grant, at most
  `oauth_server.APP_MAX` (256) bytes; a longer value gets a 500 page and no code. The library
  never reads it. `Render`'s `app` is bound server-side to that consent: when the user
  approves through the page's POST, the library stores exactly those bytes with the code. The
  browser never sends or sees them, and a POST for one consent cannot carry another's. The
  library passes the stored bytes to `redeem` as `grant.app` on the code exchange and on every
  refresh of that token family.
  `Approve(app)` skips the user: any site can send a signed-in user's browser to the authorize
  URL, so a hook that approves at once hands that site a code. Return it only for clients the
  application trusts, such as its own first-party CLI, never for a dynamically registered
  client; recognise a trusted client by its `client_id` in `Config.clients`, never by
  `client_name` or `redirect_uris`. The page must POST `intent` (from `ask.intent`) and
  `decision` (`approve` or `deny`) to the authorize path. The library checks the origin policy,
  the intent token and that the same principal decides. An intent is used once. A rendered
  page is served with `Referrer-Policy: same-origin`, so the browser sends the page's real
  `Origin` on its own POST (under `no-referrer` it sends `Origin: null`, which is refused) and
  no `Referer` to other sites.
- `run(step) -> Result[Reply, auth.Error]`: runs
  `oauth_server.apply(mut tx, tables, step, redeem)` in one Store transaction and returns its
  value whether it commits or aborts. `oauth_server.declare` declares the tables.

`redeem(mut tx, principal, grant) -> Result[Minted, auth.Error]` runs inside that transaction
for every code exchange and refresh. `grant` carries the client, audience, scope, whether it
is a refresh, the refresh family's opaque `family` id (the same on the exchange and every
refresh of its tokens, different for every code) and the approved consent's `app` bytes. An
app that revokes a grant can record family to grant and refuse that family. It returns the
token's `subject` and lifetime, or an error that refuses the grant (`invalid_grant`).
`Unavailable` aborts the transaction and the client sees 503. `Rejected`, or a lifetime or
subject out of bounds, refuses the grant on a code exchange and on a refresh alike: `redeem`
runs in a Store layer (`store.rollback_writes_on_error`), so a refusal discards its table
writes as a typed error does, and the library commits the grant's end in that same
transaction (the code is spent; a refresh token's family is revoked). The client sees
`invalid_grant` only from that committed transaction, so no later exchange or refresh of that
grant succeeds. `apply` takes `redeem` as a `scoped[view] fn`: it captures by view only, so
the transaction is all it changes. The library signs the access token after commit with
the `std.jwt.Signer` given to `serve`. Its claims are `iss` (the issuer), `sub`, `aud` (the
canonical resource), `client_id`, `jti`, `iat`, `exp` and `scope`.

The library enforces the rest:

- A redirect URI must equal a registered one. The port may differ only on `http://127.0.0.1`
  and `http://[::1]` (RFC 8252 §7.3). An unregistered redirect gets an error page and is never
  followed.
- A code is single-use, expires, and is bound to its client, redirect URI, challenge, resource
  and principal. Presenting it spends it. A replayed code is refused and revokes the refresh
  tokens its first exchange issued.
- Refresh tokens rotate on use. A rotated token presented again revokes its whole family.
- Codes, intents and refresh tokens are stored only as digests and compared in constant time.
- Every `apply` first deletes up to 16 ended consents, codes, refresh tokens and families, so
  the tables need no timer and stop growing. A refresh token goes at its own end. A family and
  the code that began it stay until the family's last token ends, so a revoked family is
  refused for as long as any of its tokens could be presented, and a replayed code still
  revokes it. A registered client that never completes a code exchange, or a used registered
  client with no live refresh family and no use within `used_client_idle_ms`, is swept the
  same way; `Config.clients` are never swept.
- Token and registration responses carry `Cache-Control: no-store` and `Pragma: no-cache`, and
  errors use RFC 6749 §5.2 bodies.

To protect an MCP endpoint, use one issuer string for the authorization server and the
resource's jwtbind grant, and list the resource's `aud` in `resources`:

```hirsel
type App: send {
    oauth: oauth_server.Server,
    signer_key: Secret[Bytes],
    random: Random,
    store: Sender[Call],
    mcp: mcp.server.Bearer[Tools, Ctx],
}

fn oauth_route(req: std.http.Request, arena: Region, mut body: std.http.Responder,
    app: App) -> Result[std.http.Outcome, std.http.HandlerError] waits {
    let signer = std.jwt.signer(EdDsa, app.random, secret.share(app.signer_key))
    oauth_server.serve(req, arena, mut body, app.oauth, app.random, signer, scoped fn(
        r: std.http.Request) -> Result[Option[String], auth.Error] waits {
        signed_in(r, app)
    }, scoped fn(_r: std.http.Request, ask: oauth_server.ConsentAsk) -> Result[
        oauth_server.Consent, auth.Error] {
        // The app data names what the page asks the user to grant.
        Ok(Render(consent_page(ask), b"connection-7"))
    }, scoped fn(take step: oauth_server.Step) -> Result[oauth_server.Reply, auth.Error] waits {
        // The Store task runs oauth_server.apply(mut tx, tables, step, redeem).
        call_store(app.store, take step)
    })
}

fn routes(app: App, take mcp_state: mcp.server.Server, grant: jwtbind.PublicGrant) ->
    std.router.Builder[App] {
    let mut routes: std.router.Builder[App] = std.router.builder()
    result.unwrap(oauth_server.mount(mut routes, app.oauth, oauth_route))
    result.unwrap(mcp.server.mount_bearer(mut routes, mut mcp_state, grant, 1048576, 65536,
        mcp_route, mcp_metadata_route))
    take routes
}
```

Here `jwtbind.issuer_defaults(issuer, "https://mcp.example/mcp", ...)` builds the grant and
the authorization server is configured with the same `issuer` and
`resources: ["https://mcp.example/mcp"]`. `mount_bearer` lists that issuer as the resource's
authorization server, and its jwtbind grant accepts the tokens this server mints.
