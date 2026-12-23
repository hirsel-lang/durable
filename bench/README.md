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
| `delivery-stage` 1 | Stage one delivery to another Place | 1,349,000 | 557 | `bare-put`, 222 | 2.46 (1.93 to 2.65) |
| `auth-create` | Create one durable session | 474,000 | 169 | `bare-put`, 171 | 1.06 (0.85 to 1.21) |

## Cost that grows with SIZE

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-trigger` 8 | Schedule 8 Runner steps | 3,494,000 | | | |
| `bare-trigger` 64 | Schedule 64 Runner steps | 33,404,000 | | | |
| `fanout` 8 | Stage one message for 8 recipients | 8,435,000 | 2,426 | `bare-put`, 580 | 4.09 (3.77 to 4.66) |
| `fanout` 64 | Stage one message for 64 recipients | 108,093,000 | | | |
| `command-send` 16 | Send while the backlog fills to 16 | 1,071,000 | 1,947 | `bare-put`, 1,045 | 1.82 (1.62 to 2.23) |
| `command-send` 128 | Send while the backlog fills to 128 | 1,047,000 | 497 | `bare-put`, 218 | 1.92 (1.72 to 2.52) |
| `command-send` 1024 | Send while the backlog fills to 1,024 | 1,029,000 | 1,407 | `bare-put`, 888 | 1.49 (1.35 to 1.58) |
| `reservation-submit` 2 | Submit a 2-leg checkout reservation | 4,208,000 | 761 | `bare-put`, 144 | 4.85 (4.55 to 5.45) |
| `reservation-submit` 8 | Submit an 8-leg checkout reservation | 10,818,000 | | | |

Each waiting command has its own row, so a send costs the same however many wait. The three sizes ran
at different times on shared disks: compare their ratios, not their times.

`fanout` to one recipient is left out: its two instruction estimates were 2.5 and 2.0 million.

## 100 reads in one transaction

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-get` 100 | Read one row 100 times | 737,000 | 96 | | |
| `index-get` 100 | Read an index row and its mark 100 times | 1,274,000 | 174 | `bare-get`, 96 | 1.80 (1.73 to 1.84) |
| `auth-verify` 100 | Verify a session cookie 100 times | 1,812,000 | 278 | `bare-get`, 53 | 5.35 (3.11 to 5.70) |
| `rollup-read` 100 | Read a 100-row materialized rollup image | 4.8 and 6.9 million | 859 | `bare-get`, 94 | 9.22 (8.83 to 9.44) |

## One request to a running Place

| Row | Work | Instructions | Time, µs | Floor, µs | Time ratio |
|---|---|---:|---:|---|---:|
| `bare-receive` | A keyed HTTP request bound with Runner alone | 2.7 and 3.1 million | 1,405 | | |
| `inbox-receive` | The same request bound with `inbox.bind` | 4.2 and 4.9 million | 1,522 | `bare-receive`, 1,405 | 1.02 (0.91 to 1.08) |
| `command-receive` | A command received and answered by its receiver | 3,718,000 | 1,363 | `bare-receive`, 1,289 | 1.06 (0.97 to 1.30) |

Each request opens its own loopback connection, and its answer waits for the disk. The instructions
include the client, and both estimates are given because they differ.

## Whole workloads, killed and recovered

`bench/workloads` holds whole workloads on a served Place, and `bench/drive` runs one of them whole.

```sh
hirsel build bench/workloads --release -o build/workloads
hirsel build bench/drive --release --grant Exec=host -o build/drive
cd "$(mktemp -d)"
/path/to/build/drive turns N      # or: runs N, or: queue shared|split|killed-worker
```

`drive` takes `workloads` from its own directory, so name it by a path. It starts the Place, kills it
with SIGKILL when its work is done, reopens the Store and prints the answer that passed the check,
which is the same on every run. Every figure of the run is one line of JSON on stderr. What the first
process printed stays in `first`, and what the second printed in `second`. By hand, the steps are
`workloads WORKLOAD run CASE`, `recover CASE` and `verify CASE first second`.

### A long session

`turns` is one session of N turns. Each turn stores a 200-byte prompt, asks a scripted model, reads a
1,200-byte document for it and asks again for a 300-byte answer, through `effect`. Every result is
committed with the next call.

- **Compaction:** the model sees the last 8 turns and no summary of older ones.
- **Checkpoints:** Store's default settings.
- **Durability:** every commit is synced before it is acknowledged.
- **Ending:** `run` is killed after its last acknowledged turn, while the model holds the first
  request of one more. `recover` must send that request again under the same key and finish the turn.
- **Check:** `verify` compares the Store with what the two processes printed. Each acknowledged turn
  is there once with the generated text, each outside call was answered once, and only the open
  request was sent twice.

`REOPENED` is taken once the Place answers and `RECOVERED` once the open turn is finished. Neither is
the cost of opening alone: a served Store starts an integrity scrub, which reads every stored pack,
as soon as it is idle, and at small sizes that is before `REOPENED`.

### Evaluation runs

`runs` is 4 runs that each append N results to one log over a connection of their own, while a reader
takes snapshots of the whole log, 20 ms apart. The first process is killed after the last result.

- **Sent again:** one result in 10, right after it was acknowledged, as after a lost reply. It must
  keep its position.
- **After the restart:** the last result of a run is sent once more and must keep its position. A
  changed result and a changed input must be refused.
- **Check:** the reopened Place answers each result once, in the order of its run and at the position
  that was acknowledged, with no gap. Every snapshot is a prefix of that log.

## The schedule of a leased queue

A comparison of two queues needs the same work on both. Both sides follow this schedule.

- **Load:** jobs 1 to 17,500. Job n is due 2 ms × n after the start. One producer commits each job
  alone when it is due and skips none. The first 2,500 jobs are warm-up and give no wait.
- **Content:** the payload is the lowercase hex SHA-256 of the decimal job number, four times over
  (256 bytes). The result is the lowercase hex SHA-256 of the payload (64 bytes). There is no other
  work.
- **Clients:** 8 workers and the producer, each with one loopback TCP connection that stays open and
  carries one request at a time.
- **Arms:** `shared` is one queue with 8 workers. `split` is 8 queues with one worker each, and job n
  goes to queue n % 8. Neither keeps order, so a leased job never holds back the others.
- **Lease:** 1,000 ms from the claim. A renewal sets it to 1,000 ms from the renewal. When n % 4 is
  0, the claimer that completes the job renews once before the work.
- **Handover:** when n % 20 is 0, the first claimer does no work on the job and goes on with others.
  From 1,500 ms after its claim it checks every 100 ms whether the job was claimed again, and then
  tries to complete with the old fence. That must be refused and leave no result.
- **Wait:** from the time a job was due, not from its commit, to its first claim. If the last first
  claim is more than 1,000 ms after the last job was due, the run was overloaded and has no wait
  percentiles.
- **Durability:** every commit is synced before it is acknowledged, on both sides.
- **Check:** after the run the server is killed and started again. Every job must then have exactly
  one result, with the right content.
- **Report:** each side gives its own commits and bytes per job, over all 17,500 jobs, and how its
  workers wait for a job.

### A run whose workers are killed

`killed-worker` is `shared` with these changes:

- **Processes:** each worker is a process of its own, with its own connection. None gives a job up,
  so the handover rule above does not apply.
- **Work:** after its claim, and after the renewal when n % 4 is 0, a worker holds the job for 5 ms
  before it completes it.
- **Kills:** 60. Kill k, from 0, takes the worker in place k % 8 with SIGKILL. It is due 500 ms × k
  after job 2,500 was due, and then waits up to 400 ms until that worker holds a lease. If the worker
  still holds none, it is killed all the same.
- **Replacement:** a new worker starts at once under a new name, k + 8.
- **Handover:** from the end of the last lease of a killed worker to the next claim of that job. The
  95th percentile is given only from 59 handovers up. Kills that hit a held lease and handovers
  measured are counted apart, because a later kill can take the second claimer too.

### How `queue` runs it

`drive queue ARM` starts the Place and its clients as separate processes. The producer and the 8
workers share one client process, except in `killed-worker`, where each has its own.

- **How a worker waits:** it watches a view of its queue and asks for a job when the view changes.
- **Check:** `verify` compares the results that the reopened Place answers with what every client
  printed. It also refuses a claim made before the previous lease had ended, a fence given out twice,
  and a job left in the queue.
- **Times:** a handover is taken from the Store's commit times, which are whole milliseconds. A wait
  is taken from the client's clock, after the claim was answered.
- **`WROTE`** is what the Place's process alone has read and written.

## Not measured

- An operation called through a running Place with `hirsel call`. Its client can't start on Hirsel
  `f4c046c5` to `73ec8ff05f`.
