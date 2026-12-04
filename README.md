# ClinicOps - Person C workstream (Analytics & QA)

MIS 686 final project, Paws & Palms Specialty Vet & Surgical Hospital.
DBMS: MySQL 8.0 on AWS RDS, database `clinicops_db`. Built against Person A's `01_schema.sql` / `04_security.sql` and Person B's `02_seed_data.sql` / `03_procedures_triggers.sql`, and tested locally on MariaDB 10.11 with those files unchanged.

## Folder

```
sql/
  02b_seed_volume.sql        OPTIONAL volume add-on to B's seed (~4,000 appointments, IDs from 1001)
  05_analytics_and_index.sql index + EXPLAIN before/after, 8 analytical views, grants, the 8 queries
  06_validation_tests.sql    T-01..T-25 automated -> clinicops_qa.test_result
  06b_rollback_demo.sql      live rollback proof for the presentation (BR-07)
  06c_security_tests.sql     T-26..T-32, one login per block
dashboard/
  dashboard.py  requirements.txt  .env.example
docs/
  analytical_questions.md  index_analysis.md  test_plan.md  team_notes.md
local_test/                  NOT for submission
  gen_volume_seed.py         writes sql/02b_seed_volume.sql
  run_local.sh               reproduces everything on a local MariaDB/MySQL
```

## Run order on RDS (AWS guide)

```
01_schema.sql (A) -> 02_seed_data.sql (B) -> [02b_seed_volume.sql] -> 03_procedures_triggers.sql (B)
-> 04_security.sql (A) -> 05_analytics_and_index.sql (C) -> 06_validation_tests.sql (C)
```

```bash
mysql -h $DB_HOST -u admin -p < sql/05_analytics_and_index.sql
```

```bash
mysql -h $DB_HOST -u admin -p < sql/06_validation_tests.sql
```

`02b` is optional and must run before `03`, because it inserts finished history and its own audit rows. Without it the analytics still run, but B's 12 appointments give one data point per month.
Run Part 1 of `05` (the index) only once on a fresh database, otherwise the "before" plan already shows the index.
`06b` and `06c` are run block by block, live.

## Dashboard

```bash
cd dashboard
pip install -r requirements.txt
cp .env.example .env        # RDS endpoint + analyst_user password from A, never commit .env
python dashboard.py         # writes dashboard.html (submission export)
python dashboard.py --serve # http://localhost:8050, re-queries on every reload (live demo)
```

The dashboard logs in as `analyst_user` (read-only `analyst_role` from A's `04_security.sql`) and reads only the eight `vw_aq*` views. The footer of the page shows the login it used.

## Local reproduction

```bash
local_test/run_local.sh <folder with A's and B's four .sql files>
```

## Status (local run, 4 Dec)

- 26 of 27 automated tests pass. T-11 fails on two seed rows (invoice 1, invoice 4); see `docs/team_notes.md`.
- Security T-26 to T-31 pass. T-32 is open until A enables section 3.4 of `04_security.sql`.
- All numbers in `docs/` are local and must be refreshed on RDS.
- `EXPLAIN ANALYZE` is MySQL 8 syntax; on MariaDB `run_local.sh` swaps in `ANALYZE`.
