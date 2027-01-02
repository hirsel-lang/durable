# Hirsel durable libraries

This workspace contains five packages for durable Places. They require
a Hirsel toolchain with hirsel.hdata support.

| Package | Purpose |
| --- | --- |
| `hirsel.ai/effect@1` | Durable effects and processed-message indexes |
| `hirsel.ai/inbox@1` | Durable message delivery and deduplication |
| [`hirsel.ai/auth@3`](auth/README.md) | Authentication, OIDC HTTP handlers, sessions, and scoped credentials |
| [`hirsel.ai/coordination@1`](coordination/README.md) | Ordered commands, durable delivery, reservations, quotas, fanout, and rollups |
| `hirsel.ai/tenants@1` | Child Place directories, lifecycle, and template rollouts |

The independent [`hirsel.ai/log_parquet@1` workspace](log_parquet/README.md)
archives durable Store.Log prefixes in Parquet files. Its own manifest, laws,
benchmark and profiling instructions use the current typed Store sequence API.

The independent [`hirsel.ai/live_columns@1` workspace](live_columns/README.md)
keeps a column copy of a Store table current for scans.

Run the law commands in .github/workflows/laws.yml from the root
with `hirsel test` and `--all --frozen --rerun --test-timeout 300 -j 2`.
The inbox recovery law creates a private directory in its test working directory.
See proofs/README.md to replay the incarnation traces against TLC.
See [bench/README.md](bench/README.md) for the cost of each operation.

## Checking delivery upgrades

Run `bash ci/check-delivery-reopen.sh PREVIOUS_COMMIT CANDIDATE_COMMIT` with
both revisions available locally. For example, use `3cc5aae3` as the published
coordination 1.0.3 baseline. Use a Hirsel toolchain compatible with both
revisions. The check compiles the same external client against each revision,
opens existing deliveries before migration, writes a new delivery after
migration and reopens it with the original library. It checks pending worker
registrations, delivery keys and confirmed outcomes on disk. It does not
start a network service.
