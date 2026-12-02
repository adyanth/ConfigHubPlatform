#!/usr/bin/env bash
# Isolated DB-level cost of maintaining idx_pca_lookup on property_ctxlevel_audit.
#
# Works on a scratch copy (bench_pca) of the real table, so the live schema is never touched.
# Measures, without and then with the new index:
#   1. Envers lookup: SELECT ... WHERE properties_id=? AND context_id=? AND REVEND IS NULL FOR UPDATE
#      (time for 50 random live links)
#   2. Pure write cost: 20,000 single-row INSERTs (one commit each, like Envers' small txns)
#      and 20,000 UPDATEs of REVEND (what Envers does when a link is removed)
#   3. Index build time and size on the 1.45M-row copy
set -euo pipefail
M=(docker exec -i mariadb mysql -uroot -psecret confighub)
N=${N:-20000}

"${M[@]}" <<'SQL'
DROP TABLE IF EXISTS bench_pca;
CREATE TABLE bench_pca LIKE property_ctxlevel_audit;
INSERT INTO bench_pca SELECT * FROM property_ctxlevel_audit;
DROP TABLE IF EXISTS bench_probe;
CREATE TABLE bench_probe AS
  SELECT properties_id, context_id FROM property_ctxlevel_audit
  WHERE REVEND IS NULL AND REVTYPE = 0 ORDER BY RAND() LIMIT 50;

DROP PROCEDURE IF EXISTS bench_lookup;
DROP PROCEDURE IF EXISTS bench_write;
DELIMITER //
CREATE PROCEDURE bench_lookup()
BEGIN
  DECLARE done INT DEFAULT 0; DECLARE p BIGINT; DECLARE c BIGINT; DECLARE t0 DATETIME(6);
  DECLARE cur CURSOR FOR SELECT properties_id, context_id FROM bench_probe;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET done = 1;
  SET t0 = NOW(6);
  OPEN cur;
  l: LOOP
    FETCH cur INTO p, c; IF done THEN LEAVE l; END IF;
    START TRANSACTION;
    SELECT COUNT(*) INTO @x FROM bench_pca WHERE properties_id = p AND context_id = c AND REVEND IS NULL FOR UPDATE;
    COMMIT;
  END LOOP;
  CLOSE cur;
  SELECT 'lookup_50' AS test, ROUND(TIMESTAMPDIFF(MICROSECOND, t0, NOW(6)) / 50 / 1000, 3) AS ms_per_lookup;
END//
CREATE PROCEDURE bench_write(IN n INT)
BEGIN
  DECLARE i INT DEFAULT 0; DECLARE t0 DATETIME(6); DECLARE base BIGINT;
  SET base = 900000000;
  DELETE FROM bench_pca WHERE REV >= base;
  SET t0 = NOW(6);
  WHILE i < n DO
    INSERT INTO bench_pca (REV, properties_id, context_id, REVTYPE, REVEND)
      VALUES (base + i, FLOOR(RAND() * 3100000), FLOOR(RAND() * 3100000), 0, NULL);
    SET i = i + 1;
  END WHILE;
  SELECT 'insert' AS test, n AS rows_, ROUND(TIMESTAMPDIFF(MICROSECOND, t0, NOW(6)) / n, 1) AS us_per_row;
  SET i = 0; SET t0 = NOW(6);
  WHILE i < n DO
    UPDATE bench_pca SET REVEND = base + n + i WHERE REV = base + i;
    SET i = i + 1;
  END WHILE;
  SELECT 'update_revend' AS test, n AS rows_, ROUND(TIMESTAMPDIFF(MICROSECOND, t0, NOW(6)) / n, 1) AS us_per_row;
  DELETE FROM bench_pca WHERE REV >= base;
END//
DELIMITER ;
SQL

run_round() {
  echo "### $1"
  "${M[@]}" -e "EXPLAIN SELECT * FROM bench_pca WHERE properties_id=(SELECT properties_id FROM bench_probe LIMIT 1) AND context_id=(SELECT context_id FROM bench_probe LIMIT 1) AND REVEND IS NULL FOR UPDATE;"
  "${M[@]}" -e "CALL bench_lookup();"
  # autocommit=1 inside the procedure body: each statement is its own txn + redo fsync
  for r in 1 2 3; do "${M[@]}" -e "SET autocommit=1; CALL bench_write($N);"; done
}

run_round "WITHOUT idx_pca_lookup"

echo "### build index on 1.45M-row copy"
"${M[@]}" -e "SET profiling=1; CREATE INDEX idx_pca_lookup ON bench_pca (properties_id, context_id, REVEND); SHOW PROFILES;" | tail -1
"${M[@]}" -e "ANALYZE TABLE bench_pca; SELECT index_name, ROUND(stat_value*@@innodb_page_size/1048576,2) size_mb FROM mysql.innodb_index_stats WHERE database_name='confighub' AND table_name='bench_pca' AND stat_name='size';"

run_round "WITH idx_pca_lookup"

"${M[@]}" -e "DROP PROCEDURE bench_lookup; DROP PROCEDURE bench_write; DROP TABLE bench_pca; DROP TABLE bench_probe;"
