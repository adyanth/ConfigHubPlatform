# Two-session lock test: the Envers lookup without ConfigHub

Open two `mysql` / `mariadb` shells on the dev DB (`USE confighub;` in both).
This repeats what Envers does at commit for each value-to-context link it creates or deletes.

## Session A: the lookup Envers runs for value 111 under context level 1

```sql
SET SESSION innodb_lock_wait_timeout = 50;
BEGIN;
SELECT * FROM property_ctxlevel_audit
 WHERE properties_id = 111 AND context_id = 1 AND REVEND IS NULL FOR UPDATE;
-- note the time this takes (it walks the whole REVEND IS NULL set)

SELECT trx_id, trx_rows_locked, trx_lock_structs
  FROM information_schema.INNODB_TRX WHERE trx_mysql_thread_id = CONNECTION_ID();
-- trx_rows_locked in the hundreds of thousands = the lock footprint
-- leave this transaction OPEN
```

## Session B: a *different* value and context, like another regression's teardown

```sql
SET SESSION innodb_lock_wait_timeout = 50;
BEGIN;
-- 1) the same kind of lookup for an unrelated value:
SELECT * FROM property_ctxlevel_audit
 WHERE properties_id = 222 AND context_id = 2 AND REVEND IS NULL FOR UPDATE;

-- 2) or the insert Envers does right after (a new delete marker):
SET @rev := (SELECT MAX(id) FROM revisionentry);
INSERT INTO property_ctxlevel_audit (REV, properties_id, context_id, REVTYPE, REVEND)
VALUES (@rev, -900000001, 2, 2, NULL);
```

**Without the fix:** session B hangs until A commits. If A stays open for 50s, B fails with
`ERROR 1205 (HY000): Lock wait timeout exceeded`. That's the same error as in configHub.log.

From a third session you can watch the wait:

```sql
SELECT r.trx_query waiting, b.trx_query blocking, b.trx_rows_locked
FROM information_schema.INNODB_LOCK_WAITS w
JOIN information_schema.INNODB_TRX r ON r.trx_id = w.requesting_trx_id
JOIN information_schema.INNODB_TRX b ON b.trx_id = w.blocking_trx_id;
```

Finish with `ROLLBACK;` in both sessions.

## With the fix

```sql
ALTER TABLE property_ctxlevel_audit
  ADD INDEX idx_owner_elem_revend (properties_id, context_id, REVEND),
  ALGORITHM=INPLACE, LOCK=NONE;
```

Repeat the test. Session A's lookup returns instantly with `trx_rows_locked` at about 1,
and session B doesn't block.
To return to the "before" state: `ALTER TABLE property_ctxlevel_audit DROP INDEX idx_owner_elem_revend;`
