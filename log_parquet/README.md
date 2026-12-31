# Durable Store.Log archives

`hirsel.ai/log_parquet@1` projects a contiguous prefix of one durable Store.Log
into ordinary typed Parquet files. Give it a dedicated, durably created directory
on a filesystem with advisory file locks, atomic rename, sync and open-file
retention across unlink. The app supplies the schedule, retention policy,
resource budgets and destination. The source Store and archive use separate
directories.

This package has its own workspace. Use a Hirsel kit with `store.LogSeq` and
structural `readable` and `buildable` declarations. The reference kit is
[91d7929c4e](https://github.com/hirsel-lang/hirsel/tree/91d7929c4e9e58a0734936294d3ee3c21c240b7d).
All commands here run from `log_parquet/`.

## Publish and read

```hirsel
let branch = store.main_branch(db)
let cut = log_parquet.capture(mut db, branch, events, deadline_ns)?
let bounds = log_parquet.limits()
let manifest = log_parquet.advance(archive, take cut, bounds)?
```

`capture` drains prior commits through Store's durability barrier. It refuses
an in-memory Store. The returned `Capture[V]` owns the snapshot and reader, and
can move to a worker while the caller continues writing to the open Store.
`capture_follower(follower, branch, events, pin_bytes)` selects the follower's
applied version. Keep the corresponding Store or follower available until the
worker finishes. Do not retain captures indefinitely.

Each `advance` publishes up to `bounds.rows` rows, in Store sequence order,
from the previous exclusive cursor. Repeating the operation resumes at that
cursor. If the archive is already caught up to the captured version the call
leaves it unchanged. The log value `V` supplies the Parquet columns through
`readable`. The archive adds no payload wrapper. Read `pinned` for metadata
and use the matching handles throughout a query.

```hirsel
let mut generation = log_parquet.pin(archive, bounds)?
let n = list.len(log_parquet.pinned(generation).parts)
for index in 0u64 .. n {
    let data = log_parquet.read_part(mut generation, index)?
    // Pass data to an ordinary Parquet reader.
}
```

Each part covers `[first, next)`. Its row at offset `i` has sequence `first + i`.
The footer includes `hirsel.store`, `hirsel.branch`, `hirsel.log`, `hirsel.schema`,
`hirsel.first` and `hirsel.next`. `read_part` checks length and SHA-256, including
on repeated reads. Dropping the pinned generation releases its file handles.
A reader that loses a race with cleanup while opening a generation can retry
`Changed`. A missing file in a stable generation returns `BadPart`. Reading an
archive by glob can include abandoned or superseded files.

| Catalog field | Meaning |
| --- | --- |
| `source` | Store identity, branch id, collection id, value codec schema digest |
| `observed` and `observed_next` | Version and exclusive end of the last accepted source snapshot |
| `next` | Every sequence in `[0, next)` is present exactly once |
| `through` | Latest accepted Store version whose entire prefix was published, or `None` if none has been covered |

For example, publishing three of seven events at version 12 leaves `next = 3`
and `observed_next = 7`. The previous `through` stays in force until a captured
prefix is complete. A caller can use the confirmed sequence cursor to decide
when to trim its source. If the retained log begins after the cursor, `Gap`
reports both positions. Regressions and identity changes are refused. Keep one
monotone source history per archive. A restored or copied Store that can
diverge under the same identity needs a separate archive.

## Commit, recovery and reclamation

All mutators take the same nonblocking lock on `archive.lock`. A held lock
returns `Busy`. Each new part is content-addressed and synced before publishing.
The sole commit point is replacement of the checksummed `catalog` file.

1. Sync the `publishing` marker's directory entry before replacing the catalog.
2. Atomically replace and sync the catalog. Only then remove the marker and
   sync the directory before returning success.
3. Readers read the catalog first and check the marker afterwards. `Unsettled`
   means retry after the writer finishes, or call `recover(archive, bounds)`
   on a writable directory. Every mutator already performs that recovery.
4. An interrupted writer may leave either complete catalog. Recovery validates
   and writes the visible generation afresh before clearing the marker. A
   later sync alone cannot resolve an earlier failed barrier. A failed initial
   publication can leave no catalog, in which case `advance` starts from zero.

`PartWrite` and `CatalogWrite` preserve the original replacement failure,
including its effect and cleanup diagnostics. `Finalize` identifies a failure
while retiring the marker. Reopen or retry before acknowledging a cursor after
any refusal. Collected names may reappear after interrupted cleanup. A later
`collect` can remove them again.

`compact(archive, codec, first, next, bounds)` re-encodes whole adjacent parts
in log order. Supply the original `std.codec.Codec[V]` with `V: readable + buildable`.
Both endpoints must be part boundaries. Increase the output row and byte caps
to cover the combined part. Retrying an already compacted range leaves the
catalog unchanged. Other parts and the high-water marks stay intact.
`collect(archive, bounds)` removes unreachable `part-<sha256>.parquet` files
and replacement temporaries with the reserved `.hirsel-tmp-0` prefix. Readers
that already pinned an older generation keep their files.

Default limits allow 65,536 rows per output part, 8,192 rows per group,
32 MiB per file, a 1 MiB catalog and 256 parts. Pinning opens one descriptor
per part. The default 128 MiB work budget covers each mutator's inner scope.
Fund enough task memory for that scope plus the Store and active snapshots.
The final file size is checked after encoding. A budget refused on entry
returns `Limit`. Exhaustion inside a byte bound follows Hirsel's normal
capacity failure semantics. Select smaller batches for large or expanding
values and compact before reaching the file-count limit.

## Laws and profiling

```sh
hirsel check . --locked
hirsel test . --all --frozen --grant Fs --grant Clock --grant Random --grant Tasks
hirsel pack . --frozen -o /tmp/log_parquet.hpkg
hirsel run bench --release --frozen -- 500000 12500 50 8
hirsel prof run bench --frozen --release --delay 1 --out projection.hprof -- 500000 12500 50 24
hirsel prof top projection.hprof --limit 24
hirsel prof annotate projection.hprof store@1/page_layout/cursor_read_leaf --code
```

The benchmark accepts rows, rows per part, percentage of parts to rewrite
and optional trial count. It seeds a real Store once, then starts each trial
with an empty archive. It reports capture, append, rewrite, reclamation and
verified read time in nanoseconds. Compare like-sized trials. For an eight-trial
run discard the first three and report the median of the last five. The last
archive stays on disk for an independent readback. The source and earlier
trial directories are removed. A seeded projection rate excludes source
ingestion and cannot be reported as transactional throughput.

Repeat with `--tasks` for wait attribution or `--mem=sampled` and `hirsel prof
peak-mem` for allocations. Adjust `--delay` for the measured seed time and check
the profile quality report. On Linux `--set host.prof.stack_bytes=64000` gives
more room for sampled call stacks.

The independent [DuckDB readback](bench/README.md) checks every generated field
and sequence using the footer offsets. Only use its glob on the finished,
cleaned benchmark archive.

### References

The laws and workload independently adapt scenarios from Apache Iceberg
1.10.1 (Apache-2.0), pinned at `ccb8bc435062171e64bc8b7e5f56e6aed9c5b934`.

- [TestFastAppend](https://github.com/apache/iceberg/blob/ccb8bc435062171e64bc8b7e5f56e6aed9c5b934/core/src/test/java/org/apache/iceberg/TestFastAppend.java)
  motivates stale-snapshot, commit failure, recovery and retry checks.
- [TestRewriteFiles](https://github.com/apache/iceberg/blob/ccb8bc435062171e64bc8b7e5f56e6aed9c5b934/core/src/test/java/org/apache/iceberg/TestRewriteFiles.java)
  and [TestRemoveSnapshots](https://github.com/apache/iceberg/blob/ccb8bc435062171e64bc8b7e5f56e6aed9c5b934/core/src/test/java/org/apache/iceberg/TestRemoveSnapshots.java)
  motivate failed rewrites, reachable-file retention and abandoned-file cleanup.
  The Hirsel tests interrupt every sync and rename during append and rewrite,
  retain or discard unsynced names, and interrupt recovery a second time.
- [AppendBenchmark](https://github.com/apache/iceberg/blob/ccb8bc435062171e64bc8b7e5f56e6aed9c5b934/core/src/jmh/java/org/apache/iceberg/AppendBenchmark.java)
  and [RewriteDataFilesBenchmark](https://github.com/apache/iceberg/blob/ccb8bc435062171e64bc8b7e5f56e6aed9c5b934/core/src/jmh/java/org/apache/iceberg/RewriteDataFilesBenchmark.java)
  supply the setup separation, single-writer trials, seven-field rewrite shape
  and 5/25/50/100 percent rewrite cases. Here each part contains actual rows.
  Iceberg's generated file metadata has a different cost, so these timings
  do not compare the two implementations.

The archive format is specific to this library. Individual files follow
Apache Parquet through [hirsel.ai/parquet](https://github.com/hirsel-lang/parquet/tree/f93eb76c3f67b443b67744e8f73ecb466585750f).
