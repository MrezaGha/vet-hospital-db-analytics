-- =====================================================================
-- 53_dashboard_grants.sql  |  Proposed by Person C, owned by Person A
-- Least-privilege access for the dashboard. Hand this to Person A to merge
-- into the RBAC script (A creates the roles and the other two users).
-- MySQL 8 syntax. Password comes from the environment, never from git:
--   mysql ... -e "SET @pw='...'; SOURCE 53_dashboard_grants.sql"
-- or replace <DASHBOARD_PASSWORD> locally and do not commit the result.
-- =====================================================================
USE clinicops;

CREATE ROLE IF NOT EXISTS analyst_role;

-- Only the eight analytical views. No base tables, so no client names,
-- emails, licence numbers or tax IDs reach the dashboard.
GRANT SELECT ON clinicops.vw_aq1_room_utilization     TO analyst_role;
GRANT SELECT ON clinicops.vw_aq2_surgeon_revenue      TO analyst_role;
GRANT SELECT ON clinicops.vw_aq3_unbilled_medication  TO analyst_role;
GRANT SELECT ON clinicops.vw_aq4_cancellation_cohorts TO analyst_role;
GRANT SELECT ON clinicops.vw_aq5_ar_aging             TO analyst_role;
GRANT SELECT ON clinicops.vw_aq6_stock_cover          TO analyst_role;
GRANT SELECT ON clinicops.vw_aq7_revenue_trend        TO analyst_role;
GRANT SELECT ON clinicops.vw_aq8_suite_turnaround     TO analyst_role;
-- (add vw_open_surgeries here if the dashboard should show it)

CREATE USER IF NOT EXISTS 'dashboard_user'@'%' IDENTIFIED BY '<DASHBOARD_PASSWORD>';
GRANT analyst_role TO 'dashboard_user'@'%';
SET DEFAULT ROLE analyst_role TO 'dashboard_user'@'%';   -- MySQL 8 (MariaDB: ... FOR ...)

-- Views run with DEFINER rights (SQL SECURITY DEFINER is the default),
-- which is why the analyst can read them without table privileges.
-- The definer account (admin) must keep its privileges or the views break.

SHOW GRANTS FOR 'dashboard_user'@'%' USING analyst_role;
