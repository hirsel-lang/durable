# Column copies of Store tables

`hirsel.ai/live_columns@1` keeps a column copy of a Store table next to the table, in the same
Store. The app writes rows as before. Store's background work folds the changes into the copy,
and a scan reads the copy together with the changes it does not have yet, so the scan sees exactly
the rows of its snapshot.

This package has its own workspace. All commands here run from `live_columns/`.

## Declare and keep current

```hirsel
type Order: codec { region: String, cents: i64 }

type OrderRow: readable { id: u64, region: String, cents: i64 }

fn order_row(id: u64, o: Order) -> Result[OrderRow, Capacity] {
    Ok(OrderRow(id, region: clone(o.region), cents: o.cents))
}

let columns = live_columns.declare(
    mut d,
    orders,
    "orders_columns",
    code.describe(order_row),
    store.Cadence(tail: 4096, ratio: 1, generations: 16),
    1u64 << 30,
)?
```

`declare` runs in the same declaration as the table. The record names the columns to keep. A
field is a bool, an integer, an f32 or f64, a String, Bytes, or an Option of one.

The app calls `store.tend` as it does for any projector. A commit to the table does no work for
the copy. `cadence.tail` is how many changes may wait before they are folded: a larger tail costs
less upkeep and makes each scan read more rows from the table.

## Scan

```hirsel
let Some(plan) = live_columns.plan(tx, columns)? else {
    return Ok(None)   // not built yet: read the table
}
let names: List[String] = ["region", "cents"]
visit(live_columns.fresh_rows(plan, names))
for i in 0u64 .. live_columns.part_count(plan) {
    visit(live_columns.part_frame(tx, columns, plan, i, names)?)
}
```

`plan` belongs to its transaction and includes that transaction's own writes. Each part is one
`dataframe.Frame` of at most 65,536 rows with the replaced and deleted rows already hidden. To
decode on several cores, call `load` in the transaction, send the result to a task and call
`stored_frame` there.

## What it costs

A table without a copy costs nothing extra. A table with one pays in disk, in journal and in
background work, all in proportion to what changes:

- Each change is written to the copy when it folds and again at each merge it goes through.
- While a generation or an open fold needs it, Store keeps the older version of the table.
- Scans of the copy read every waiting change from the table.

Use a copy for tables that are scanned by column far more than they are changed. A lookup by key
should read the table.

## Laws and profiling

```sh
hirsel check . --locked
hirsel test . --locked --grant Clock --grant Random --grant Tasks
hirsel build bench --locked -o /tmp/livecols
/tmp/livecols lineitem.parquet out 1 65536 4194304 300 1000 1 4096
```

One law compares the copy with the table at random points between folds, merges and rebuilds,
inside transactions that have just written to it, and checks that nothing is left over at the end.
The other checks that one page of a merge stops at its limits.

The benchmark takes a TPC-H `lineitem` Parquet file, a directory to create, scan workers, the row
and byte limits of one `tend`, commits, changes per commit, 1 to keep a copy or 0 for none, and
the tail. It checks every answer against a scan of the rows. Run it with 0 and 1 to see what the
copy costs.
