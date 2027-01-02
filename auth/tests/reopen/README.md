# Auth Store baseline

auth-3.6.3.hpkg is an offline test fixture from hirsel-lang/durable at
2ad452b089a00e6453f2c3db31011a4d2f99999a with effect 1.0.1. previous.pack
records the roots. This is a rebuild of that revision, with the
following source adaptations for the toolchain.

- Rename manifests and regenerate locks. Keep the 3.6.3 and 1.0.1 versions.
- Use Secret[Bytes], pass PublicWeb1 to pools and supply the optional
  BoundCaller origin. Update the HTTP peer laws for the handshake profile.
- Use the typed table declaration API for the same keys and values,
  declare_table_with for explicit codecs, and string interpolation for ports.
  No table name, schema, value type or expected observation changes.
- Delete two `take`s, in edge.hirsel and oauth_server.hirsel, on arguments
  that are only borrowed. The compiler refuses them now.
- Pass three arguments to std.json.push_typed (with `A: codec`) in
  effect/place.hirsel, and delete two borrowed `take`s on std.http.header in
  auth/cookie.hirsel.
- Remove `waits` annotations, add `nowait` on transaction callbacks, name
  exhaustively matched variants, add `readable` to `effect.place.command`,
  pass `None` to `std.stream_watch.release_guard`, and use
  `std.jwt.allow_many` / `DEFAULT_MAX_TOKEN` / `DEFAULT_MAX_JWKS` for
  bootstrap-de549aea. No table name, schema, value type or expected
  observation changes.

The workflow first seeds a private Store with this archive. The second build
uses the current packed Auth. It reads all three saved values, checks the
provider key, verifies the session and claims the ceremony exactly once.
The virtual clock starts at 1,000,000 ms in both processes. The
compiler must admit that provided clock without granting a host clock.
