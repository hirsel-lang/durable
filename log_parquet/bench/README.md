# Independent Parquet readback

Run the [benchmark](../README.md#laws-and-profiling) with 500,000 rows,
12,500 rows per part, 50 percent rewritten and eight trials. After the process
succeeds, change to the `archive` directory printed by the benchmark and run
the following query in the DuckDB CLI. The reference run used DuckDB 2.0.1
(`8d78114e90`). This check can read every file by glob because the final trial
has already collected its abandoned parts and stopped all writers.

```sql
WITH bounds AS (
  SELECT file_name AS filename,
         (max(decode(value)) FILTER (WHERE decode(key)='hirsel.first'))::BIGINT AS lo,
         (max(decode(value)) FILTER (WHERE decode(key)='hirsel.next'))::BIGINT AS hi
    FROM parquet_kv_metadata('*.parquet') GROUP BY file_name
), actual AS (
  SELECT lo+file_row_number AS seq, hi, hi-lo AS expected, count(*) OVER (PARTITION BY filename) AS actual_rows,
         * EXCLUDE (filename,file_row_number,lo,hi)
    FROM read_parquet('*.parquet',filename=true,file_row_number=true) JOIN bounds USING (filename)
)
SELECT count(*) AS rows_read, count(DISTINCT seq) AS seqs,
       min(seq) AS first_seq, max(seq) AS last_seq,
       count(*) FILTER (WHERE (expected=actual_rows AND seq<hi AND int_col=seq%97 AND long_col=seq
            AND decimal_col=(seq*43)%10000000000 AND date_col=20000+seq%367
            AND timestamp_col=1728000000000000+seq*1000
            AND timestamp_tz_col=1728000000000000+seq*1000
            AND str_col='device-'||CAST(seq%257 AS VARCHAR)) IS NOT TRUE) AS mismatches
  FROM actual;
```

The expected result is 500,000 rows, 500,000 distinct sequence numbers,
minimum 0, maximum 499,999 and zero mismatches. The checker derives the
sequence from the file's range and row offset, independently of the stored
event fields. It also checks each file's physical row count against its two
footer endpoints. For a different input size `N`, expect `N,N,0,N-1,0`.
