-- Read-only check that the dev DB (restored from a prod backup) is in the "before" state.
-- Nothing here writes data.
USE confighub;

-- 1) Size of the set the Envers lookup walks. Prod had ~820k (200k adds + 620k delete markers).
SELECT REVTYPE, COUNT(*) FROM property_ctxlevel_audit WHERE REVEND IS NULL GROUP BY REVTYPE;

-- 2) The fix index must NOT exist yet. Expect only PRIMARY and FK836... (REVEND).
SHOW INDEX FROM property_ctxlevel_audit;

-- 3) Expect type=ref on the REVEND index (FK836...) with rows in the hundreds of thousands,
--    the same as prod:
EXPLAIN SELECT * FROM property_ctxlevel_audit
WHERE properties_id = 12345 AND context_id = 38 AND REVEND IS NULL FOR UPDATE;

-- 4) Same isolation and timeout as prod (REPEATABLE-READ, 50).
SELECT @@tx_isolation, @@innodb_lock_wait_timeout;
