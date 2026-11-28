# ClinicOps - Person C workstream (Analytics & QA)

MIS 686 final project, Paws & Palms Specialty Vet & Surgical Hospital.
DBMS: MySQL 8.0 on AWS RDS. Tested locally on MariaDB 10.11 with a provisional schema.

## Folder

```
sql/
  30_analytics_views.sql         8 analytical questions as views (AQ-1..AQ-8)
  31_analytics_verification.sql  independent checks V-1..V-8 + double-count trap demo
  40_index_benchmark.sql         idx_appt_room_start + EXPLAIN before/after
  50_test_suite.sql              automated tests -> clinicops_qa.test_result
  51_rollback_demo.sql           live rollback proof for the presentation
  52_security_tests.sql          T-19..T-21, run per login
  53_dashboard_grants.sql        analyst role + dashboard_user (merge into A's RBAC)
dashboard/
  dashboard.py  requirements.txt  .env.example   (dashboard.html is generated, see below)
docs/
  analytical_questions.md  test_plan.md  index_analysis.md  team_handoff.md
local_test/                      NOT for submission: provisional schema, test data, stubs of B's objects
```

## Run order (on RDS, after A's schema and B's seed + objects)

```
mysql -h $DB_HOST -u admin -p clinicops < sql/30_analytics_views.sql
mysql -h $DB_HOST -u admin -p clinicops < sql/31_analytics_verification.sql
mysql -h $DB_HOST -u admin -p clinicops < sql/40_index_benchmark.sql
mysql -h $DB_HOST -u admin -p           < sql/50_test_suite.sql
```
`51_rollback_demo.sql` and `52_security_tests.sql` are run block by block, live.

## Dashboard

```
cd dashboard
pip install -r requirements.txt
cp .env.example .env        # fill in endpoint + dashboard_user password
python dashboard.py         # writes dashboard.html (submission export)
python dashboard.py --serve # http://localhost:8050, live: change data, reload page
```

## Local test setup (only if you want to reproduce without RDS)

```
mysql < local_test/00_provisional_schema.sql
python local_test/gen_test_data.py
mysql clinicops < sql/30_analytics_views.sql
mysql clinicops < local_test/01_stub_person_b_objects.sql
mysql < sql/50_test_suite.sql
```

## Known limitations

- Column names follow the proposal; they must be aligned with A's final DDL.
- Test calls assume B's procedure signatures listed in `docs/test_plan.md`.
- All numbers in the docs come from local test data and must be refreshed on RDS.
- `EXPLAIN ANALYZE` is MySQL 8 syntax; on MariaDB use `ANALYZE SELECT`.
