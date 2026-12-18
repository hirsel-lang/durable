# Hirsel durable libraries

This workspace contains five packages for durable Places. They require Hirsel
0.4.4 or newer.

| Package | Purpose |
| --- | --- |
| `hirsel.ai/effect@1` | Durable effects and processed-message indexes |
| `hirsel.ai/inbox@1` | Durable message delivery and deduplication |
| [`hirsel.ai/auth@3`](auth/README.md) | Authentication, OIDC HTTP handlers, sessions, and scoped credentials |
| [`hirsel.ai/coordination@1`](coordination/README.md) | Ordered commands, durable delivery, reservations, quotas, fanout, and rollups |
| `hirsel.ai/tenants@1` | Child Place directories, lifecycle, and template rollouts |

Run the laws with `hirsel test <member> --locked --backend cranelift` or
`hirsel test <member> --locked --backend llvm`.
