# Benchmark

The cost of one durable operation of `effect`, `coordination`, `inbox` and `tenants`. Each operation
runs in its own transaction on a real Store in the working directory. A row named `bare` is the
floor: the same Store or Runner without the library.

```sh
hirsel build bench --release -o build/durable-bench
mkdir -p build/run && cd build/run
../durable-bench ROW COUNT SIZE group|commit
```

`commit` waits for the disk after every transaction, and `group` once at the end. Each run leaves its
Store in the working directory.

Hirsel `73ec8ff05f`, release build, two performance cores of an Intel i9-13900 that other jobs were
also using, on its NVMe disk. Instructions are per operation, the difference between a `group` run
and one of twice the count, averaged over two estimates. Times are per operation with `commit`:
medians of 11 alternating pairs with the floor. The ratio is the median of the pairs, with the 3rd
and 9th of the 11 beside it.

Every durable commit is one write to a journal opened with `O_DSYNC`, so the floor of `bare-put` is
`raw-sync`: a 256-byte append and one sync.

## One commit

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-put` | Put one 64-byte row | 417,000 | 573 | `raw-sync`, 394 | 1.45 (1.27 to 1.78) |
| `bare-put2` | Put that row and a mark | 448,000 | 557 | `bare-put`, 562 | 0.98 (0.88 to 1.10) |
| `index-apply` | Apply the next message to an index | 437,000 | 639 | `bare-put2`, 599 | 1.14 (1.01 to 1.22) |
| `quota-capacity` | Set a pool's capacity | 318,000 | 579 | `bare-put`, 596 | 0.95 (0.83 to 1.12) |
| `tenant-add` | Add a child to the directory | 466,000 | 625 | `bare-put`, 594 | 1.05 (0.91 to 1.16) |
| `bare-trigger` 1 | Schedule one Runner step | 691,000 | 757 | `bare-put`, 681 | 1.29 (1.09 to 1.39) |
| `outbox-new` | Stage the first version of an item | 2,748,000 | 1,141 | `bare-put`, 529 | 2.14 (1.91 to 2.38) |
| `outbox-again` | Stage the next version of a waiting item | 493,000 | 648 | `bare-put`, 512 | 1.26 (1.08 to 1.31) |

## Cost that grows with SIZE

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-trigger` 8 | Schedule 8 Runner steps | 3,494,000 | | | |
| `bare-trigger` 64 | Schedule 64 Runner steps | 33,404,000 | | | |
| `fanout` 8 | Stage one message for 8 recipients | 8,435,000 | 2,426 | `bare-put`, 580 | 4.09 (3.77 to 4.66) |
| `fanout` 64 | Stage one message for 64 recipients | 108,093,000 | | | |
| `command-send` 16 | Send while the backlog fills to 16 | 1,482,000 | 975 | `bare-put`, 569 | 1.58 (1.40 to 1.88) |
| `command-send` 128 | Send while the backlog fills to 128 | 4,469,000 | 1,510 | `bare-put`, 629 | 2.40 (2.23 to 2.80) |
| `command-send` 1024 | Send while the backlog fills to 1,024 | 28,440,000 | 3,867 | `bare-put`, 257 | 11.14 (9.50 to 14.55) |

One row holds a stream's whole backlog, so each send writes all of it again.

`fanout` to one recipient is left out: its two instruction estimates were 2.5 and 2.0 million.

## 100 reads in one transaction

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-get` 100 | Read one row 100 times | 737,000 | 96 | | |
| `index-get` 100 | Read an index row and its mark 100 times | 1,274,000 | 174 | `bare-get`, 96 | 1.80 (1.73 to 1.84) |

## One request to a running Place

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-receive` | A keyed HTTP request bound with Runner alone | 2.7 and 3.1 million | 1,405 | | |
| `inbox-receive` | The same request bound with `inbox.bind` | 4.2 and 4.9 million | 1,522 | `bare-receive`, 1,405 | 1.02 (0.91 to 1.08) |

Each request opens its own loopback connection, and its answer waits for the disk. The instructions
include the client, and both estimates are given because they differ.

## Not measured

- An operation called through a running Place with `hirsel call`. Its client can't start on Hirsel
  `f4c046c5` to `73ec8ff05f`.
- The receiving side of a command, reservations, rollups, and delivery to another Place.
- `auth`.
