#!/bin/bash
# Local reproduction on MariaDB/MySQL via the root socket. NOT for RDS.
# Usage: local_test/run_local.sh <folder with A's and B's files> [novolume]
#   The folder must contain 01_schema.sql, 02_seed_data.sql,
#   03_procedures_triggers.sql and 04_security.sql (unchanged team files).
# 04 gets throwaway local passwords here; on RDS use your .env values.
# On MariaDB, "SET DEFAULT ROLE x TO u" is rewritten to "... FOR u".
set -e
T="$1"; R="$(cd "$(dirname "$0")/.." && pwd)/sql"
mysql -e "DROP DATABASE IF EXISTS clinicops_db; DROP DATABASE IF EXISTS clinicops_qa;
          DROP ROLE IF EXISTS reception_role; DROP ROLE IF EXISTS technician_role; DROP ROLE IF EXISTS analyst_role;" || true
mysql < "$T/01_schema.sql" > /dev/null
mysql < "$T/02_seed_data.sql" > /dev/null
[ "$2" != "novolume" ] && mysql < "$R/02b_seed_volume.sql" > /dev/null
mysql < "$T/03_procedures_triggers.sql" > /dev/null
sed -e "s/<RECEPTION_PASSWORD>/${RECEPTION_PW:-LocalRec#1}/; s/<TECH_PASSWORD>/${TECH_PW:-LocalTech#1}/; s/<ANALYST_PASSWORD>/${ANALYST_PW:-LocalAna#1}/" \
    -e "s/^SET DEFAULT ROLE \(.*\) TO \(.*\);/SET DEFAULT ROLE \1 FOR \2;/" "$T/04_security.sql" | mysql --force > /dev/null 2>&1
sed 's/^EXPLAIN ANALYZE$/ANALYZE/' "$R/05_analytics_and_index.sql" | mysql clinicops_db > /dev/null
mysql < "$R/06_validation_tests.sql" > /dev/null
mysql -t -e "SELECT test_id, rule_id, result, LEFT(actual, 100) AS actual FROM clinicops_qa.test_result ORDER BY test_no, test_id"
