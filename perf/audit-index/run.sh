#!/usr/bin/env bash
# A/B/A test of Database-Manager 1.9.3 (v1.9-audit-lookup-indexes) against a local ConfigHub + MariaDB
# loaded with prod data.
#   A  baseline (no lookup indexes)       -> sizes, app benchmark
#   B  apply 1.9.3 via the real DB-manager jar (timed) -> sizes, app benchmark
#   A' revert (drop indexes, forget changesets)        -> app benchmark again (noise check)
# Then the isolated DB microbenchmark (scratch table only).
#
# Requires containers `confighub` (port 8080) and `mariadb` (port 3306), and ConfigHubDBManager-1.9.3.jar.
set -euo pipefail
cd "$(dirname "$0")"
JAR=${JAR:-../../ConfigHubDBManager-1.9.3.jar}
OUT=results; mkdir -p "$OUT"
M=(docker exec -i mariadb mysql -uroot -psecret confighub)
BENCH=(python3 bench_push.py --seq "${SEQ:-10}" --warmup "${WARMUP:-2}" --threads "${THREADS:-4}" --per-thread "${PER_THREAD:-3}")

sizes() { "${M[@]}" < sizes.sql > "$OUT/sizes_$1.txt"; cat "$OUT/sizes_$1.txt"; }
disk()  { docker exec mariadb sh -c 'du -sm /var/lib/mysql/confighub; ls -l /var/lib/mysql/confighub/*_audit.ibd' > "$OUT/disk_$1.txt"; }

revert() {
  "${M[@]}" <<'SQL'
DROP INDEX IF EXISTS idx_pca_lookup  ON property_ctxlevel_audit;
DROP INDEX IF EXISTS idx_rca_lookup  ON repofile_ctxlevel_audit;
DROP INDEX IF EXISTS idx_cca_lookup  ON ctxlevel_ctxlevel_audit;
DROP INDEX IF EXISTS idx_rpka_lookup ON repofile_propertykey_audit;
DROP INDEX IF EXISTS idx_tta_lookup  ON team_token_audit;
DROP INDEX IF EXISTS idx_tua_lookup  ON team_useraccount_audit;
DROP INDEX IF EXISTS idx_tspa_lookup ON token_securityprofile_audit;
DELETE FROM DATABASECHANGELOG WHERE id LIKE 'v1.9-audit-lookup-idx-%';
SQL
}

echo "== A: baseline (no fix)"; revert
sizes A; disk A
"${BENCH[@]}" --label A_baseline --out "$OUT/A_baseline.json"

echo "== B: apply Database-Manager 1.9.3"
docker cp "$JAR" confighub:/tmp/ConfigHubDBManager-1.9.3.jar
start=$(date +%s.%N)
docker exec confighub java -jar /tmp/ConfigHubDBManager-1.9.3.jar -t mysql \
  -r jdbc:mysql://host.docker.internal:3306/confighub -uroot -psecret > "$OUT/migrate.log" 2>&1
echo "migration_seconds=$(echo "$(date +%s.%N) - $start" | bc)" | tee "$OUT/migration_time.txt"
"${M[@]}" -e "SELECT id, dateexecuted, exectype FROM DATABASECHANGELOG WHERE id LIKE 'v1.9-audit-lookup-idx-%'" | tee -a "$OUT/migration_time.txt"
sizes B; disk B
"${BENCH[@]}" --label B_with_index --out "$OUT/B_with_index.json"
# Larger run only possible with the index (baseline is ~25s/cycle): steady-state latency + concurrency
python3 bench_push.py --seq 150 --warmup 10 --threads 8 --per-thread 40 --label B_large --out "$OUT/B_large.json"

echo "== A': revert to baseline (noise check)"; revert
"${BENCH[@]}" --label A2_baseline --out "$OUT/A2_baseline.json"

echo "== DB microbenchmark (scratch copy only)"
./db_microbench.sh | tee "$OUT/microbench.txt"

echo "== leftover benchmark keys (should be 0)"
"${M[@]}" -e "SELECT COUNT(*) FROM propertykey WHERE propertyKey LIKE 'IDXBENCH%'"
