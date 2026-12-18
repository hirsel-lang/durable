# Ordered commands

Use `command` when every operation matters. A stream is one producer, channel
and destination Place. Two operations on that stream share the same sequence.
Use `outbox` for the latest value of a key and `fanout` for independent
recipient obligations.

## Send a digit

This example uses the declarations in [the executable consumer](command-laws.hirsel).
The receiver appends a digit to a number and returns the new number. Define
the operation once for both Places. The issuer and subject identify the
authorized producer. The two operation names resolve at the destination.

```hirsel
fn append_operation() -> command.Operation[ReceiverTables, Digit, u64, Denied] {
    let route = command.Route(
        stream: command.Stream(producer: b"checkout", channel: b"digits", destination: "merchant"),
        issuer: 9,
        operation: "append",
        lookup: "lookup",
    )
    result.unwrap(command.operation(take route, code.describe(append_digit)))
}

fn sender(h: Producer) -> command.Sender[Producer, ReceiverTables, Digit, u64, Denied] {
    command.sender(
        h.commands,
        h.workers,
        targets(),
        append_operation(),
        command.Policy(outstanding: 4, attempts: 2, backoff_ms: 60000),
        Some(code.describe(collect)),
    )
}

fn submit_digit(mut tx: store.Tx, h: Producer) -> Result[command.Ticket, delivery.Error] {
    store.put(mut tx, h.totals, b"sent", 1u64) ?=> Store
    command.send(mut tx, sender(h), Digit(value: 3))
}
```

Propagate errors out of the transaction. The ticket becomes durable with
the business write. The sender schedules only the head, after commit.
The worker resolves fresh endpoint and credential grants outside Store.

## Bind both Places

* Declare `command.declare_tables(mut d)?` on each Place. The
  [producer](producer-laws.hirsel) also declares delivery, triggers and
  steps, registers the worker, supervisor and fold with `delivery.register`,
  and allows both trigger targets. Grant only the declared destination's
  send and lookup routes to the worker. Use `delivery.run_worker` and
  `delivery.drive`. The `Invoke` fold calls
  `command.acknowledge(mut tx, sender(h), h, ack)`.
* On the [receiver](receiver-laws.hirsel), use `delivery.bind` for both
  endpoints. Use `delivery.claim` with the trusted issuer and audience.
  Check `command.authorized(append_operation(), caller, request)` for
  `Invoke(request)` before keyed replay and in the transaction verifier.
  Pass the resulting `inbox.Verified` to `command.receive` or
  `command.lookup`. Select the operation from trusted local declarations.
* The handler returns `Ok(value)`, `Error(Refuse(reason))` or
  `Error(Abort(problem))`. Success commits the writes and receipt together.
  A refusal rolls back the handler's writes and commits the refusal as the
  original outcome. An abort leaves the ticket unresolved. The receiver
  pins the originating Store on first acceptance, rejects gaps and changed
  duplicates, and retains exact receipts beyond transport key expiry.
* The optional result handler receives the ticket and `Result[R, E]`.
  Pass `None` to omit it. The handler's writes, acknowledgement and release
  of the next head commit together. A failed fold leaves the head open.
  Keep both handlers available for outstanding tickets. The operation
  binds the static function identity, codec schemas and storage fingerprint.
  Function revisions participate when the build provides them. A changed
  contract or missing callback cannot settle an earlier ticket.

## Inspect and retry

`command.status(tx, sender(h), ticket)` returns `None` for an unknown ticket.
`Pending` includes queued successors. `Uncertain` means an attempt may have
reached the receiver. `Confirmed(value)` and `Refused(reason)` are final.
`Blocked(generation)` means the automatic attempt budget ran out without
proof. Inspect `command.delivery_row` for the active run and retry history.
After repair, call `command.retry(mut tx, sender(h), ticket, generation)`
from an authorized transaction. This preserves the request and original
transport key. Runner administrative holds still require operator repair.

`outstanding` bounds unsettled commands per stream. A full stream returns
`Exhausted` without dropping or coalescing any ticket. `attempts` bounds
scheduled runs per generation, with supervisor checks every `backoff_ms`.
An unresolved head blocks only its own stream. Size the Store for retained
ticket history and both endpoints for the largest request and echoed
receipt. The library never expires business receipts.

Run the consumer with
`hirsel test coordination --frozen --rerun --exact hirsel.ai/coordination@1/laws/ordered_commands`.
