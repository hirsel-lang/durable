# Checking the Incarnation traces

Use TLC 1.7.4 from the TLA+ tools release. The SHA-256 of tla2tools.jar is
`936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`.
From the repository root, capture the new observations.

```
hirsel test tenants --frozen --all --rerun --test-timeout 300 -j 2 --grant Stdout --grant Fs --grant Clock --grant Random --grant Net --grant Tasks --grant Telemetry --exact hirsel.ai/tenants@1/laws/incarnation_answer_traces --test-outputs traces
```

Use the eight tuples from
`traces/hirsel.ai/tenants@1/laws/incarnation_answer_traces.stdout`
as the comma-separated elements of `Traces` in `proofs/Observed.tla`.

```tla
---- MODULE Observed ----
Traces == { ... }
====
```

From `proofs`, run `java -cp /tmp/tla2tools.jar tlc2.TLC -workers 2 -cleanup Incarnation`.
TLC checks 40 transitions, including each intermediate observation. The
first three fields select the schedule. The last field records the outputs
of the native implementation. A missing schedule or a differing observation
fails the model.
