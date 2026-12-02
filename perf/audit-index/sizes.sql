-- Exact per-index size (pages * page size) for the 7 tables touched by v1.9-audit-lookup-indexes.
-- Run ANALYZE first so innodb_index_stats is current.
ANALYZE TABLE property_ctxlevel_audit, repofile_ctxlevel_audit, ctxlevel_ctxlevel_audit,
              repofile_propertykey_audit, team_token_audit, team_useraccount_audit,
              token_securityprofile_audit;

SELECT s.table_name,
       s.index_name,
       t.table_rows                                            AS approx_rows,
       s.stat_value                                            AS pages,
       ROUND(s.stat_value * @@innodb_page_size / 1048576, 2)  AS size_mb
FROM mysql.innodb_index_stats s
JOIN information_schema.tables t
  ON t.table_schema = s.database_name AND t.table_name = s.table_name
WHERE s.database_name = DATABASE()
  AND s.stat_name = 'size'
  AND s.table_name IN ('property_ctxlevel_audit', 'repofile_ctxlevel_audit', 'ctxlevel_ctxlevel_audit',
                       'repofile_propertykey_audit', 'team_token_audit', 'team_useraccount_audit',
                       'token_securityprofile_audit')
ORDER BY s.table_name, s.index_name;

SELECT ROUND(SUM(s.stat_value) * @@innodb_page_size / 1048576, 2) AS new_lookup_indexes_total_mb
FROM mysql.innodb_index_stats s
WHERE s.database_name = DATABASE() AND s.stat_name = 'size' AND s.index_name LIKE 'idx\_%\_lookup';

SELECT ROUND(SUM(data_length + index_length) / 1048576, 1) AS schema_total_mb
FROM information_schema.tables WHERE table_schema = DATABASE();
