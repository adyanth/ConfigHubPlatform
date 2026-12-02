# Audit lookup indexes (Database-Manager 1.9.3): write cost, size, build time

**Change under test:** `db/changes/v1.9-audit-lookup-indexes.yml` (Database-Manager `f3a2928`, released as 1.9.3).
It adds 7 indexes `(owner_id, element_id, REVEND)`, one per Envers *collection* audit table
(`property_ctxlevel_audit`, `repofile_ctxlevel_audit`, `ctxlevel_ctxlevel_audit`, `repofile_propertykey_audit`,
`team_token_audit`, `team_useraccount_audit`, `token_securityprofile_audit`).
It does **not** index every audit table: `property_audit`, `propertykey_audit`, `ctxlevel_audit`, `repofile_audit`
and the others are untouched.

**Environment:** ConfigHub 1.10.6 (`confighub-dev`, DB manager 1.9.2) on `localhost:8080`, MariaDB 10.3.39 in Docker
with a prod data snapshot (3.1 GB schema, `property_ctxlevel_audit` = 1.45M rows), REPEATABLE READ,
`innodb_lock_wait_timeout=50`, `innodb_flush_log_at_trx_commit=1`. Test date: 2026-12-02.

## How to run

```bash
./run.sh            # A (no fix) -> B (apply 1.9.3 jar) -> A' (revert) -> DB microbench; results in results/
```

- `bench_push.py` drives the real push API against `Belvedere/ComponentRuntime`, so every write goes through Envers.
  Each cycle uses a fresh `IDXBENCH_*` key and runs:
  - `create`: 2 values on `Dev;Laser;*` and `Prod;Laser;*`, which adds 4 link rows.
  - `update`: changes both values. No link changes, so this is the control.
  - `delvalue`: deletes 1 value.
  - `delkey`: deletes the key.
- `db_microbench.sh` measures index maintenance on a scratch copy of `property_ctxlevel_audit`. It does not touch the real tables.
  - 50 Envers lookups.
  - 3 × 20,000 single-row-commit INSERTs.
  - 3 × 20,000 `UPDATE ... SET REVEND`.
- `sizes.sql` gives the exact per-index size from `mysql.innodb_index_stats`.
- `run.sh` applies the fix with the actual `ConfigHubDBManager-1.9.3.jar`, as `init.sh` does on deploy. It reverts by dropping the indexes and their `DATABASECHANGELOG` rows.

## Results

### 1. Size

| Index | Rows | Size |
|---|---:|---:|
| `idx_pca_lookup` (property_ctxlevel_audit) | 1,412,976 | 54.64 MB |
| `idx_rpka_lookup` (repofile_propertykey_audit) | 69,727 | 3.52 MB |
| `idx_rca_lookup` (repofile_ctxlevel_audit) | 18,859 | 1.52 MB |
| `idx_tua_lookup` (team_useraccount_audit) | 3,762 | 0.14 MB |
| `idx_cca`, `idx_tta`, `idx_tspa` | ~0 | 0.02 MB each |
| **Total** | | **59.9 MB** |

- The schema grows from 3,095 MB to 3,155 MB (**+1.9%**).
- On disk, `/var/lib/mysql/confighub` grows from 3,398 MB to 3,456 MB (+58 MB).
- Growth: about 38 B per row. `property_ctxlevel_audit` gains about 160–300K rows a year (2020–2026), so the index grows by about **6–11 MB a year**.
- The build is MariaDB online DDL (in place, concurrent DML allowed). It needs temporary sort space about the size of the index (about 55 MB) in `tmpdir`.

### 2. Build time (real 1.9.3 jar against prod data)

| Changeset | Time |
|---|---:|
| `property_ctxlevel_audit` | 2,664 ms |
| `repofile_propertykey_audit` | 175 ms |
| `repofile_ctxlevel_audit` | 103 ms |
| the other 4 | 8–20 ms each |
| Whole jar run, including Liquibase startup | **5.2 s** |

### 3. Index maintenance cost on writes (isolated, scratch copy of the 1.45M-row table)

Average of 3 rounds × 20,000 rows. Each statement is its own commit, as Envers' small transactions are.

| Operation | Without index | With index | Extra cost |
|---|---:|---:|---:|
| INSERT audit row | 764 µs | 793 µs | +29 µs (+4%) |
| UPDATE REVEND (link removed) | 830 µs | 970 µs | +140 µs (+17%) |
| Envers lookup `WHERE owner=? AND element=? AND REVEND IS NULL FOR UPDATE` | **5,889 ms** (examines about 725K rows) | **0.09 ms** (examines 1 row) | 65,000× faster |

The second index write costs tens to low hundreds of microseconds per link row. Every link add or remove also does one lookup, and that lookup goes from seconds to sub-millisecond. The lookup saving is 4–5 orders of magnitude larger than the added write cost.

### 4. End-to-end push latency (ConfigHub API)

Sequential, 10 cycles (150 for the "with index, large" run):

| Op | A (no fix) | A' (no fix, rerun) | B (with fix) | B large (150 cycles) |
|---|---:|---:|---:|---:|
| create (4 links) | 13,418 ms | 13,565 ms | 61 ms | 54 ms (p95 62) |
| update (no links; control) | 30 ms | 20 ms | 26 ms | 21 ms (p95 25) |
| delete value (2 links) | 6,724 ms | 6,784 ms | 30 ms | 23 ms |
| delete key (2 links) | 6,724 ms | 6,778 ms | 27 ms | 24 ms |
| Throughput | 0.04 cycles/s | 0.04 cycles/s | 6.9 cycles/s | 8.2 cycles/s |

The control (`update`) shows no measurable slowdown from the extra index.

Concurrent writers, all pushing to the same context levels:

| Run | Wall time | create mean / max | Failed pushes | Failure type |
|---|---:|---:|---:|---|
| No fix, 4 threads × 3 cycles | 338 s | 42.4 s / 56.7 s | 0 / 48 | none (fully serialized) |
| No fix, 8 threads × 2 cycles | 306 s | 50.2 s / 62.0 s | **25 / 64** (8 of 16 creates) | 15 × `Lock wait timeout exceeded` (prod symptom) |
| Fix, 4 threads × 3 cycles | 0.8 s | 0.10 s / 0.16 s | 12 / 48 | deadlock (1213) |
| Fix, 8 threads × 40 cycles | 14.9 s | 0.15 s / 0.20 s | 303 / 1,280 | deadlock (1213) |

Failure counts include knock-on failures: the later ops of a cycle fail once its create fails.

## Finding: the fix trades lock-wait timeouts for fast-failing deadlocks under concurrency

With the index, concurrent pushes to the **same context levels** deadlock. In the 8-thread run, 22% of creates deadlocked.

From `SHOW ENGINE INNODB STATUS`:

- Txn 1 holds a gap lock on `idx_pca_lookup` from its Envers `... FOR UPDATE` lookup. It then waits on the hot `ctxlevel_audit` row for the shared level (`UPDATE ctxlevel_audit SET REVEND=... WHERE id=4906`).
- Txn 2 already holds that `ctxlevel_audit` row and wants to insert into `property_ctxlevel_audit`. That insert needs the gap Txn 1 has locked.

Without the index the same lookup locks about 725K `REVEND` entries, effectively a table lock. Writers therefore queue, and past 50s they time out. With the index, the transactions really run in parallel and can lock in opposite order.

This is not a reason to drop the index. It is far better than the baseline: a failure happens in about 100 ms instead of 50 s, and throughput is 500× higher. ConfigHub surfaces a deadlock to the client as `304 "A relationship to another item exists..."` and does not retry. Follow-ups worth considering, which this test did **not** measure:

- Retry SQLState `40001`/error 1213 in `AStore` commit (or in the push client).
- Run the app connection at READ COMMITTED, which drops most gap locks.

## Checking prod

This test could not reach the prod DB. To confirm there is room, run on prod:

```sql
SELECT table_name, table_rows, ROUND(data_length/1048576) data_mb, ROUND(index_length/1048576) idx_mb
FROM information_schema.tables WHERE table_schema = 'confighub'
  AND table_name IN ('property_ctxlevel_audit','repofile_propertykey_audit','repofile_ctxlevel_audit','team_useraccount_audit');
SELECT @@datadir, @@tmpdir;
```

Then run `df -h` on the datadir and tmpdir mounts. Expect index growth of about 40 bytes × `table_rows` (about 60 MB on this snapshot). The free space needed is that amount on the datadir, plus about the same again in `tmpdir` during the build.
