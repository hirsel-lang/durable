# Ordered commands

## MultiCut transport

This package depends on Runner and supports cross-Place MultiCut waves through
the `cut` module. A cut-aware link must use `cut.send` and `cut.receive` on an
ordered `runner.CutChannel`. Application frames carry `runner.Epoched[Bytes]`.
Markers use `runner.CutMarker` and share the same channel, so a receiver can
record the pre-cut in-flight prefix before it delivers post-cut messages.
`cut.serve` and `cut.complete` commit the Runner decision before invoking the
application callback. Duplicate markers and duplicate data therefore replay
the durable receiver result without executing the application again, while a
reordered or untrusted peer is refused.

The existing `command` HTTP endpoints and `outbox.stage` API remain the
non-cut transport. They do not claim MultiCut participation. Use `command.drive_cut`
or `delivery.run_cut_worker` with a `cut.Link` when a command or publication
must cross a cut. A link must identify the same peer in both the member's
ordered inbound and outbound channel lists.

Use `command` when every operation matters. A stream is one producer, channel
and destination Place. Operations on that stream share a sequence. Use
`outbox` to replace the latest value of a key and `fanout` for independent
recipient obligations.

## Send a digit

The [shared declarations](../ci/commands/shared.hirsel) specify a name,
semantic version, request type, success type, refusal type and limits.

```hirsel
fn digit(version: u64) -> command.Contract[u64, u64, u64] {
    result.unwrap(command.contract(
        "append",
        version,
        command.Limits(input: 8, outcome: 12, request_wire: 2048, reply_wire: 2048),
    ))
}
```

The [receiver](../ci/commands/receiver.hirsel) binds its own function and
exports `command.pin(binding)` as deployment data. The producer needs only
the contract and the trusted pin. Include the same shared application types
on both sides when using nominal records.

```hirsel
let binding = command.bind(digit(1), code.describe(append), b"append")?
```

Prepare the sender once. In the [producer](../ci/commands/producer.hirsel)
the callback is `collect`. Pass a typed `None` to omit a callback.

```hirsel
let dest = command.sender(
    h.commands, target(), stream("ledger"), digit(1), pin,
    Some(code.describe(collect)), b"collect",
)?
let ticket = command.send(mut tx, dest, 3u64)?
```

Propagate errors out of the transaction. Each successful send allocates a new
ticket. To tolerate a lost response to an application request, see `submit`
in the producer. Save the authenticated caller, stable intent ID, exact plan
and ticket with the business write. On retry, return the saved ticket before
any mutation and reject changed input. The example retains intents for the
life of the application. In production retain them throughout the promised
retry horizon and budget that application history separately.

## Configure the Places

1. Declare Runner trigger tables and pass them to `command.declare_tables`.
   Agree on a `Route` with the producer subject and issuer, channel, destination,
   both Store identities and two logical operation names. Configure a finite
   stream quota. Bind each stream once with `open_receiver` and `open_sender`
   in trusted transactions. Keep the route, worker target and policy fixed.
   Deploy receiver support for each contract and distribute its pin before
   sending that version.
2. On the receiver register two keyed `command.endpoint` bindings. Use
   `command.claim` with a trusted issuer and audience. Check the caller and
   allowed route with `command.authorized` against a trusted grant before
   keyed replay. Use `command.verify` in the transaction against the saved
   route. Decode with `command.request`. Select the exact
   local binding for `command.receive` and return a `command.packet` containing
   the request and its answer. The separate `command.lookup` path needs
   only current authority and the saved request. Keep it available when
   retiring executable handlers.
3. On the producer register the granted worker and result dispatcher with
   `command.register`, allow the same target with `command.allow` and set
   Runner's trigger tables. Grant only the designated endpoints and current
   credentials. Call `command.drive` in the worker. Use `command.operation`
   to dispatch the completion to `command.apply_result` with its original
   contract and callback. Keep those callback versions until settled, or move
   the waiting commands to a new callback with `command.adopt`.
4. Contracts bind the codec schemas and storage fingerprint. Execution and
   callback pins include static function identity, build revision when
   available and a reviewed identity. Where a build supplies no revision,
   a nonempty reviewed identity is required. Change it for every behavior
   change, including changes to dependencies. A version number alone cannot
   authorize a replacement.

## Commit and recovery rules

A send commits with the business writes. Only the head runs after durability.
The worker commits a dispatch marker before network I/O. After interruption
it asks for the original outcome before resending the identical request. Each
resend uses a new transport key: Runner retains a refusal under its key and
would replay it after the receiver recovers. The receiver's inbox, not the
key, prevents a second execution. A missing reply proves nothing about
execution.

The receiver commits a successful handler's writes and the latest receipt
together. `Error(Refuse(reason))` discards handler writes and commits the
refusal. `Error(Abort(problem))` aborts the whole operation. Only the exact
latest request can recover its outcome from the command inbox. Gaps,
altered duplicates and older requests cannot execute. Transport replay
may return a still-cached older response without executing again.

The HTTP example rejects a wrong caller or route with 401 before transport
replay. Reusing an existing transport key with a different request returns
Runner's 422 request mismatch. With a fresh transport key, a gap or changed
duplicate reaching `command.receive` returns `Error(Conflict)`. The receive
endpoint propagates that error as HTTP 409. Lookup reports `Gap` or `Changed`
without executing the operation. None of these failures settles a ticket.

The producer commits callback writes, acknowledgement and release of the
successor together. An unsuccessful callback keeps the proof for local
repair. A blocked stream leaves other destinations free to proceed.

**One durable writer per stream is essential.** The next request proves that
the producer finished handling the preceding reply. This lets the receiver
keep only the latest receipt, even across long idle periods. Never send
commands directly with the worker's credential, clone a live writer or
rewind either Store. The library checks Store identity and main branch.
Fence old processes and reconcile outstanding work before resuming after
a restore. A fresh Store identity cannot reconstruct a lost callback.

## Inspect and repair

`command.status(tx, tables, ticket, contract)` checks the typed contract
without requiring a callback.

| Status | Meaning |
| --- | --- |
| `Unknown`, `Retired` | Never issued, or settled outside the retained history |
| `Pending`, `Uncertain` | Queued, or dispatched with no durable answer yet |
| `Blocked(reason, generation)` | Execution or recovery needs attention. The remote effect may have committed. |
| `AwaitingCallback(outcome, generation)` | Remote proof is durable and local settlement remains |
| `Confirmed(value)`, `Refused(reason)` | Settled success or committed application refusal |

`AwaitingCallback` and `Blocked(Unsupported, _)` can both mean that the code
changed since the command was sent. No number of retries settles such a command.
Ask `command.waits(tx, sender, ticket)` before you retry: `callback_changed` and
`receiver_changed` compare the pins the command holds with the sender's own, and
`callback` and `receiver` are the pins it holds. Either deploy the old code
again, or adopt the pin as in [the upgrade](#upgrade-from-110-or-earlier).

After repair call `command.retry(mut tx, tables, target, ticket, generation)`
from an authorized transaction. Live runs, cancellation and administrative
holds must finish or be resolved in Runner first. A launch refusal retains
one exceptional Runner outcome and prevents further retries while it exists.
Coordinate its retirement with the Store operator. Runner's outcome pruning
affects a global prefix, so the library never prunes other users' history.

`Policy` limits outstanding count, reserved bytes, recent result count and
bytes, attempts and retry delay. Admission charges the item, job argument,
maximum outcome and encoded request and reply with framing. Configure the
Store for the sum of stream budgets plus fixed metadata, trigger definitions
and transport key policies. Size both endpoints and the worker for the
declared wire, decoding, transaction and response limits. An oversized
outcome rolls back and blocks with `Size`. Inspect `command.usage` and
`command.inbox_bytes` for live command records. Save permanent business
history separately if needed.

## Upgrade from 1.1.0 or earlier

Version 1.2.0 keeps each waiting command in a row of its own. Earlier versions
kept a stream's whole backlog in one row. The new tables also change the build
revision of every callback and handler that can reach them, and so their pins,
even where your source did not change. A command sent before the upgrade still
holds the old pins, so the new build refuses it until you adopt them. Upgrade in
this order:

1. **Before anything stops**, record the pins the running receiver exports with
   `command.pin(binding)`, one for each contract. The producer already has them.
2. **Upgrade the receiver.** List those pins, and no others, on the new binding:

   ```hirsel
   let binding = command.answer_former(
       command.bind(digit(1), code.describe(append), b"append")?,
       former,
   )?
   ```

   Do this only if the new handler may run requests made for the old one. A pin
   that is not listed is still refused, and the producer shows
   `Blocked(Unsupported, generation)`.
3. **Upgrade the producer.** Start the new build once with `--hirsel-install`, or
   open the Store with `Migrate`. If a worker was cut short while it sent a
   command, Runner refuses the install as `Unsettled` until you give the held run
   a fate. Add `--hirsel-held=release`: the worker then looks the command up at
   its receiver before it sends anything again.
4. **Adopt the waiting commands**, once for each contract, in a trusted
   transaction and with the sender the new build uses:

   ```hirsel
   if let Some(held) = command.waits(tx, dest, ticket)? {
       if held.callback_changed {
           let count = command.adopt(mut tx, dest, option.unwrap(clone(held.callback)))?
       }
   }
   ```

   `adopt` gives the sender's callback to every waiting command of its stream and
   contract that holds exactly that old pin, and returns how many changed. Other
   pins stay as they are. Running it again returns 0.
5. **Retry the head** with `command.retry` if it was already refused, that is, if
   it reports `AwaitingCallback` or `Blocked`.
6. Send new commands with the new receiver pin. Remove the old pins from the
   binding once no waiting command holds them.

Every stream moves over in the one schema commit: numbers, order, reservations,
history and a command already dispatched stay as they were. An upgrade or an
adoption cut short changes nothing, so run it again. Until the Store is migrated
the new version refuses to open it.

**There is no way back.** Version 1.1.0 and earlier refuse a Store that 1.2.0
has migrated. Take a backup before the upgrade if you may need the old version,
but don't resume sending from it once the upgraded Store has sent a command.

`command.usage` now reports in `row_bytes` the stream's own row, without the
waiting commands. `charged` still covers both.

## Run the consumers

Run `hirsel test coordination --all --frozen --rerun --exact hirsel.ai/coordination@1/laws/ordered_commands`.
The [loopback test](../ci/commands/flow.py) runs the producer and receiver of
[ci/commands](../ci/commands) as two programs with their own Stores. From the
repository root with Hirsel, OpenSSL and Python on Linux, use a new absolute
scratch directory for the ephemeral certificates and Stores. The producer's
grants pin this run's certificate, and the receiver can make no connection. The
last step checks the observed order against the model, in a copy of the
committed tree.

```sh
work=$(mktemp -d)
mkdir "$work/producer" "$work/receiver"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
    -subj '/CN=Loopback CA' -keyout "$work/ca.key" -out "$work/ca.pem"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
    -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost' \
    -addext 'extendedKeyUsage=serverAuth' -addext 'basicConstraints=critical,CA:FALSE' \
    -CA "$work/ca.pem" -CAkey "$work/ca.key" -keyout "$work/server.key" -out "$work/server.pem"
roots=$(sha256sum "$work/ca.pem" | cut -d' ' -f1)
grants=(--dir . --grant Clock --grant Random --grant Tasks --grant Args --grant Stdout --grant Telemetry)
listen='Listen 127.0.0.0/8 0-65535'
hirsel build ci/commands --frozen --entry local/commands@1/receiver/main \
    "${grants[@]}" --grant "Net=$listen" -o "$work/receiver/app"
hirsel build ci/commands --frozen --entry local/commands@1/producer/main \
    "${grants[@]}" -o "$work/producer/app" \
    --grant "Net=$listen; Connect 127.0.0.0/8 1-65535; Resolve localhost; Tls localhost 1-65535 Roots=sha256:$roots"
python3 ci/commands/flow.py "$work"
mkdir "$work/trace"
git archive HEAD | tar -x -C "$work/trace"
cat ci/commands/trace.hirsel >> "$work/trace/coordination/command-model.hirsel"
(cd "$work/trace" && hirsel test coordination --all --frozen --rerun --test-timeout 300 \
    --exact hirsel.ai/coordination@1/laws/served_trace --rebind-dir "root=$work")
```
