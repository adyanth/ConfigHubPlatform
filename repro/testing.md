# Create DB

docker run -d --rm --name mariadb -p 3306:3306 -e MARIADB_ROOT_PASSWORD=secret mariadb:10.3
docker exec mariadb mysqladmin ping -uroot -psecret
# bunzip2 mysql_backup_20261202-060001.sql.bz2 | docker exec -i mariadb mysql -uroot -psecret
docker exec -i mariadb mysql -uroot -psecret < mysql_backup_20261202-060001.sql
docker exec mariadb mysql -uroot -psecret -e "FLUSH PRIVILEGES;"
# docker exec mariadb mysql_upgrade -uroot -psecret



----
cd ConfigHubPlatform
mkdir -p ~/.m2

# Build WAR
```bash
docker run --rm -u "$(id -u):$(id -g)" \
  -v "$PWD":/src -v "$HOME/.m2":/var/maven/.m2 -e HOME=/var/maven \
  -e MAVEN_CONFIG=/var/maven/.m2 -w /src \
  maven:3.9-eclipse-temurin-8 \
  mvn -B -Duser.home=/var/maven clean package -DskipTests
```

# Build image, pulls from github release (with DB_VERSION set to 1.9.2)
`docker build -f dockerdev/Dockerfile -t confighub-dev .`

# DBManager run against local DB
```bash
docker run --rm --add-host=host.docker.internal:host-gateway \
  -v "$PWD/ConfigHubDBManager-1.9.3.jar":/ConfigHubDBManager.jar:ro \
  eclipse-temurin:8-jre \
  java -jar /ConfigHubDBManager.jar -t mysql \
    -r jdbc:mysql://host.docker.internal:3306/confighub -uroot -psecret
```

# Run Confighub
```bash
# -v "$PWD/ConfigHubDBManager-1.9.3.jar":/ConfigHubDBManager.jar:ro \
docker run -d --name confighub \
  --add-host=host.docker.internal:host-gateway \
  -p 8080:80 -p 8443:443 \
  -v "$PWD/rest/target":/buildtarget:z \
  -e DB_TYPE=mysql \
  -e DB_HOST=host.docker.internal \
  -e DB_NAME=confighub \
  -e DB_USERNAME=root \
  -e DB_PASSWORD=secret \
  confighub-dev
```

--- 

Testing, change `/etc/aether/config.ini` to point to `http://localhost:8080`.


```bash
# 01_check_baseline.sql
docker exec -i mariadb mysql -uroot -psecret < 01_check_baseline.sql 
REVTYPE COUNT(*)
0       200268
2       625461
Table   Non_unique      Key_name        Seq_in_index    Column_name     Collation       Cardinality     Sub_part        Packed  Null    Index_type      Comment Index_comment
property_ctxlevel_audit 0       PRIMARY 1       REV     A       1445799 NULL    NULL            BTREE
property_ctxlevel_audit 0       PRIMARY 2       properties_id   A       1445799 NULL    NULL            BTREE
property_ctxlevel_audit 0       PRIMARY 3       context_id      A       1445799 NULL    NULL            BTREE
property_ctxlevel_audit 1       FK836wucyouiewg9olc674m8q9u     1       REVEND  A       131436  NULL    NULL    YES     BTREE
id      select_type     table   type    possible_keys   key     key_len ref     rows    Extra
1       SIMPLE  property_ctxlevel_audit ref     FK836wucyouiewg9olc674m8q9u     FK836wucyouiewg9olc674m8q9u     9       const   722899  Using index condition
@@tx_isolation  @@innodb_lock_wait_timeout
REPEATABLE-READ 50
```

```bash
# 02_lock_test.md terminal 1
$ docker exec -it mariadb mysql -uroot -psecret 
Welcome to the MariaDB monitor.  Commands end with ; or \g.
Your MariaDB connection id is 33
Server version: 10.3.39-MariaDB-1:10.3.39+maria~ubu2004 mariadb.org binary distribution

Copyright (c) 2000, 2018, Oracle, MariaDB Corporation Ab and others.

Type 'help;' or '\h' for help. Type '\c' to clear the current input statement.

MariaDB [(none)]> USE confighub;
Reading table information for completion of table and column names
You can turn off this feature to get a quicker startup with -A

Database changed
MariaDB [confighub]> SET SESSION innodb_lock_wait_timeout = 50;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> BEGIN;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> SELECT * FROM property_ctxlevel_audit
    ->  WHERE properties_id = 111 AND context_id = 1 AND REVEND IS NULL FOR UPDATE;
Empty set (0.837 sec)

MariaDB [confighub]> -- note the time this takes (it walks the whole REVEND IS NULL set)
MariaDB [confighub]> 
MariaDB [confighub]> SELECT trx_id, trx_rows_locked, trx_lock_structs
    ->   FROM information_schema.INNODB_TRX WHERE trx_mysql_thread_id = CONNECTION_ID();
+--------+-----------------+------------------+
| trx_id | trx_rows_locked | trx_lock_structs |
+--------+-----------------+------------------+
| 5779   |          827285 |             1558 |
+--------+-----------------+------------------+
1 row in set (0.000 sec)

MariaDB [confighub]> ROLLBACK;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> -- after applying new db manager change
MariaDB [confighub]> SET SESSION innodb_lock_wait_timeout = 50;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> BEGIN;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> SELECT * FROM property_ctxlevel_audit
    ->  WHERE properties_id = 111 AND context_id = 1 AND REVEND IS NULL FOR UPDATE;
Empty set (0.001 sec)

MariaDB [confighub]> -- note the time this takes (it walks the whole REVEND IS NULL set)
MariaDB [confighub]> 
MariaDB [confighub]> SELECT trx_id, trx_rows_locked, trx_lock_structs
    ->   FROM information_schema.INNODB_TRX WHERE trx_mysql_thread_id = CONNECTION_ID();
+--------+-----------------+------------------+
| trx_id | trx_rows_locked | trx_lock_structs |
+--------+-----------------+------------------+
| 5870   |               1 |                2 |
+--------+-----------------+------------------+
1 row in set (0.000 sec)

MariaDB [confighub]> ROLLBACK
    -> ;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> 
```

```bash
# 02_lock_test.md terminal 2
$ docker exec -it mariadb mysql -uroot -psecret 
Welcome to the MariaDB monitor.  Commands end with ; or \g.
Your MariaDB connection id is 34
Server version: 10.3.39-MariaDB-1:10.3.39+maria~ubu2004 mariadb.org binary distribution

Copyright (c) 2000, 2018, Oracle, MariaDB Corporation Ab and others.

Type 'help;' or '\h' for help. Type '\c' to clear the current input statement.

MariaDB [(none)]> USE confighub;
Reading table information for completion of table and column names
You can turn off this feature to get a quicker startup with -A

Database changed
MariaDB [confighub]> SET SESSION innodb_lock_wait_timeout = 50;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> BEGIN;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> -- 1) the same kind of lookup for an unrelated value:
MariaDB [confighub]> SELECT * FROM property_ctxlevel_audit
    ->  WHERE properties_id = 222 AND context_id = 2 AND REVEND IS NULL FOR UPDATE;
Empty set (48.301 sec)

MariaDB [confighub]> 
MariaDB [confighub]> -- 2) or the insert Envers does right after (a new delete marker):
MariaDB [confighub]> SET @rev := (SELECT MAX(id) FROM revisionentry);
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> INSERT INTO property_ctxlevel_audit (REV, properties_id, context_id, REVTYPE, REVEND)
    -> VALUES (@rev, -900000001, 2, 2, NULL);
Query OK, 1 row affected (0.002 sec)

MariaDB [confighub]> ROLLBACK;
Query OK, 0 rows affected (0.004 sec)

MariaDB [confighub]> -- after applying new db manager change
MariaDB [confighub]> SET SESSION innodb_lock_wait_timeout = 50;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> BEGIN;
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> -- 1) the same kind of lookup for an unrelated value:
MariaDB [confighub]> SELECT * FROM property_ctxlevel_audit
    ->  WHERE properties_id = 222 AND context_id = 2 AND REVEND IS NULL FOR UPDATE;
Empty set (0.000 sec)

MariaDB [confighub]> 
MariaDB [confighub]> -- 2) or the insert Envers does right after (a new delete marker):
MariaDB [confighub]> SET @rev := (SELECT MAX(id) FROM revisionentry);
Query OK, 0 rows affected (0.000 sec)

MariaDB [confighub]> INSERT INTO property_ctxlevel_audit (REV, properties_id, context_id, REVTYPE, REVEND)
    -> VALUES (@rev, -900000001, 2, 2, NULL);
Query OK, 1 row affected (0.000 sec)

MariaDB [confighub]> ROLLBACK;
Query OK, 0 rows affected (0.003 sec)

MariaDB [confighub]> 
```

```bash
# 02_lock_test.md terminal 3
$ docker exec -it mariadb mysql -uroot -psecret 
Welcome to the MariaDB monitor.  Commands end with ; or \g.
Your MariaDB connection id is 35
Server version: 10.3.39-MariaDB-1:10.3.39+maria~ubu2004 mariadb.org binary distribution

Copyright (c) 2000, 2018, Oracle, MariaDB Corporation Ab and others.

Type 'help;' or '\h' for help. Type '\c' to clear the current input statement.

MariaDB [(none)]> USE confighub;
Reading table information for completion of table and column names
You can turn off this feature to get a quicker startup with -A

Database changed
MariaDB [confighub]> SELECT r.trx_query waiting, b.trx_query blocking, b.trx_rows_locked
    -> FROM information_schema.INNODB_LOCK_WAITS w
    -> JOIN information_schema.INNODB_TRX r ON r.trx_id = w.requesting_trx_id
    -> JOIN information_schema.INNODB_TRX b ON b.trx_id = w.blocking_trx_id;
+-------------------------------------------------------------------------------------------------------------------+----------+-----------------+
| waiting                                                                                                           | blocking | trx_rows_locked |
+-------------------------------------------------------------------------------------------------------------------+----------+-----------------+
| SELECT * FROM property_ctxlevel_audit
 WHERE properties_id = 222 AND context_id = 2 AND REVEND IS NULL FOR UPDATE | NULL     |          827285 |
+-------------------------------------------------------------------------------------------------------------------+----------+-----------------+
1 row in set (0.001 sec)

MariaDB [confighub]> -- after applying new db manager change
MariaDB [confighub]> SELECT r.trx_query waiting, b.trx_query blocking, b.trx_rows_locked
    -> FROM information_schema.INNODB_LOCK_WAITS w
    -> JOIN information_schema.INNODB_TRX r ON r.trx_id = w.requesting_trx_id
    -> JOIN information_schema.INNODB_TRX b ON b.trx_id = w.blocking_trx_id;
Empty set (0.000 sec)

MariaDB [confighub]> 
MariaDB [confighub]> 
```

```bash
# Applying new confighub DB manager
$ docker run --rm --add-host=host.docker.internal:host-gateway \
>   -v "$PWD/ConfigHubDBManager-1.9.3.jar":/ConfigHubDBManager.jar:ro \
>   eclipse-temurin:8-jre \
>   java -jar /ConfigHubDBManager.jar -t mysql \
>     -r jdbc:mysql://host.docker.internal:3306/confighub -uroot -psecret
Unable to find image 'eclipse-temurin:8-jre' locally
8-jre: Pulling from library/eclipse-temurin
07873f573b71: Pull complete 
061e132f6062: Pull complete 
584422f54d73: Pull complete 
c73ac9281537: Pull complete 
3cf5353f3471: Pull complete 
0c2b2c2904e5: Pull complete 
Digest: sha256:df1a421b9cf9de7afab93da138f4107b6cafcf8464789d812bd983054e599acb
Status: Downloaded newer image for eclipse-temurin:8-jre
Loading class `com.mysql.jdbc.Driver'. This is deprecated. The new driver class is `com.mysql.cj.jdbc.Driver'. The driver is automatically registered via the SPI and manual loading of the driver class is generally unnecessary.
INFO 12/2/26 7:23 PM: liquibase: Successfully acquired change log lock
INFO 12/2/26 7:23 PM: liquibase: Reading from confighub.DATABASECHANGELOG
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-property-ctxlevel::adyanth: Index idx_pca_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-property-ctxlevel::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-property-ctxlevel::adyanth ran successfully in 3364ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-ctxlevel::adyanth: Index idx_rca_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-ctxlevel::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-ctxlevel::adyanth ran successfully in 61ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-ctxlevel-ctxlevel::adyanth: Index idx_cca_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-ctxlevel-ctxlevel::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-ctxlevel-ctxlevel::adyanth ran successfully in 13ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-propertykey::adyanth: Index idx_rpka_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-propertykey::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-repofile-propertykey::adyanth ran successfully in 171ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-token::adyanth: Index idx_tta_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-token::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-token::adyanth ran successfully in 10ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-useraccount::adyanth: Index idx_tua_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-useraccount::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-team-useraccount::adyanth ran successfully in 21ms
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-token-securityprofile::adyanth: Index idx_tspa_lookup created
INFO 12/2/26 7:23 PM: liquibase: db/changelog-master.yml: db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-token-securityprofile::adyanth: ChangeSet db/changes/v1.9-audit-lookup-indexes.yml::v1.9-audit-lookup-idx-token-securityprofile::adyanth ran successfully in 10ms
INFO 12/2/26 7:23 PM: liquibase: Successfully released change log lock
```

```bash
# Token with Push override
export CH_PRODUCER_TOKEN="eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJDb25maWdIdWIiLCJyaWQiOjQ5MDIsInRzIjo5NDUxNjI4ODN9.KZaJJTvUmB5h4pYcVLn-_v_zmKx1OMYExZnvZN_pLyo"
python3 -I 03_churn.py --url http://localhost:8080 --token "$CH_PRODUCER_TOKEN" \
    --context-prefix "DEV;Laser" --instance-suffix _behave \
    --key Port --vdt Integer --value-base 40000 \
    --workers 20 --iterations 30

# Before
[ 1481s] done=1200/1200 throughput=0.81/s p50=30.42s p95=45.05s p99=45.05s max=45.06s mean=23.08s failures=634 {'timeout': 588, '304': 46}
   ('set', 10, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 17, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 2, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 19, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 6, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 16, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 0, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 5, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 1, 0, 'timeout', "timeout('timed out',)", 45.1)
   ('set', 4, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 7, 0, 'timeout', "timeout('timed out',)", 45.1)
   ('set', 11, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 12, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 14, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 13, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 9, 0, 'timeout', "timeout('timed out',)", 45.1)
   ('set', 18, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('set', 8, 1, 'timeout', "timeout('timed out',)", 45.0)
   ('del', 3, 0, 'timeout', "timeout('timed out',)", 45.0)
   ('del', 3, 1, 304, '"A relationship to another item exists, preventing this transaction.; {"key":"Port","values":[{"context":"DEV;Laser;repr', 11.2)

# After
pushes=1200 wall=15.2s throughput=79.0/s
latency p50=0.25s p95=0.36s p99=0.41s max=0.48s mean=0.24s
failures=371

# ----

CH_TOKEN="$CH_PRODUCER_TOKEN" REPO=Producer KEY=Port \
ENVIRONMENT=DEV FIELD2=Service COMPONENT=Laser SUFFIX=_behave VALUE_BASE=40000 \
WORKERS=20 ITERATIONS=30 ./03_churn_aether.sh
```