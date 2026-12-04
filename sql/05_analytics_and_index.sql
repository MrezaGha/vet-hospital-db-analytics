-- ============================================================================
-- MIS 686: ClinicOps Enterprise Database Solution
-- Script: 05_analytics_and_index.sql
-- Owner: Person C (Analytics & QA Lead)   Verifier: Person A
-- Target: MySQL 8.0+ / AWS RDS (CTEs and window functions need 8.0)
-- Run after: 01_schema (A), 02_seed_data (B) [+ optional 02b_seed_volume],
--            03_procedures_triggers (B), 04_security (A).
--
-- Part 1  Additional index idx_appt_room_start with EXPLAIN before/after
-- Part 2  Eight analytical questions AQ-1 .. AQ-8, each saved as a view
-- Part 3  SELECT grants on the eight views for analyst_role (dashboard)
-- Part 4  Run the eight queries
-- Documentation: docs/analytical_questions.md, docs/index_analysis.md
-- ============================================================================
USE clinicops_db;

-- ============================================================================
-- PART 1. ADDITIONAL INDEX
-- Target: the BR-02 room-overlap check that runs on every booking
-- (trg_appointment_before_insert_guard, sp_book_surgical_appointment)
-- and the front desk's "what is booked in this suite today" lookup.
-- Both filter ONE room (equality) and a short time window (range), so
-- room_id goes first and scheduled_start second.
--
-- The overlap test needs a lower bound to use the range:
--   scheduled_start <  :end
--   AND scheduled_start >  :start - INTERVAL 1 DAY   -- safe: no booking lasts 24 h
--   AND scheduled_end   >  :start
-- Run this part ONCE on a fresh database: the "before" plan is only
-- meaningful while the index does not exist yet.
-- ============================================================================

-- Step 1. Before: only A's single-column FK index on room_id exists.
SHOW INDEX FROM appointment;

EXPLAIN
SELECT COUNT(*) AS clashes
FROM appointment
WHERE room_id = 1
  AND status <> 'CANCELLED'
  AND scheduled_start <  '2026-03-10 12:00:00'
  AND scheduled_start >  '2026-03-10 10:00:00' - INTERVAL 1 DAY
  AND scheduled_end   >  '2026-03-10 10:00:00';

-- Step 2. Create the composite index (skipped if it already exists).
SET @idx_exists := (SELECT COUNT(*) FROM information_schema.statistics
                    WHERE table_schema = DATABASE() AND table_name = 'appointment'
                      AND index_name = 'idx_appt_room_start');
SET @ddl := IF(@idx_exists = 0,
               'CREATE INDEX idx_appt_room_start ON appointment (room_id, scheduled_start)',
               'SELECT ''idx_appt_room_start already exists'' AS note');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
ANALYZE TABLE appointment;

-- Step 3. After: same query. Expect type=range, key=idx_appt_room_start,
-- a handful of rows instead of a full scan.
SHOW INDEX FROM appointment;

EXPLAIN
SELECT COUNT(*) AS clashes
FROM appointment
WHERE room_id = 1
  AND status <> 'CANCELLED'
  AND scheduled_start <  '2026-03-10 12:00:00'
  AND scheduled_start >  '2026-03-10 10:00:00' - INTERVAL 1 DAY
  AND scheduled_end   >  '2026-03-10 10:00:00';

-- Step 4. Why the lower bound matters: without it the range is open
-- to the left and MySQL reads every earlier booking of the room.
EXPLAIN
SELECT COUNT(*) AS clashes
FROM appointment
WHERE room_id = 1
  AND status <> 'CANCELLED'
  AND scheduled_start <  '2026-03-10 12:00:00'
  AND scheduled_end   >  '2026-03-10 10:00:00';

-- Step 5. Actual rows read (MySQL 8 syntax; on MariaDB use ANALYZE SELECT ...).
EXPLAIN ANALYZE
SELECT COUNT(*) AS clashes
FROM appointment
WHERE room_id = 1
  AND status <> 'CANCELLED'
  AND scheduled_start <  '2026-03-10 12:00:00'
  AND scheduled_start >  '2026-03-10 10:00:00' - INTERVAL 1 DAY
  AND scheduled_end   >  '2026-03-10 10:00:00';


-- ============================================================================
-- PART 2. EIGHT ANALYTICAL QUESTIONS (one view each)
-- Views run with DEFINER rights. analyst_role gets SELECT on them in Part 3,
-- and none of them returns client names, emails, phones or licence numbers.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- AQ-1  Room utilization by month (CH-1)
-- Stakeholder: Practice Manager. Decision: add suite hours or staff, or move
--              exam work out of rooms that sit idle.
-- Utilization = booked hours / available hours per room and month.
--   Available: SURGERY_SUITE 08:00-20:00 daily (12 h); EXAM_ROOM 09:00-18:00
--   Mon-Sat (9 h). Recovery ward and triage bay are excluded.
--   Booked: appointments that are not CANCELLED, by start date.
--   Window: the 12 complete calendar months before the current month.
-- Technique: recursive CTE calendar CROSS JOIN rooms, LEFT JOIN bookings
--   (pre-aggregated per room and day) so idle days count as 0.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq1_room_utilization AS
WITH RECURSIVE cal AS (
    SELECT CAST(DATE_FORMAT(CURRENT_DATE - INTERVAL 12 MONTH, '%Y-%m-01') AS DATE) AS d
    UNION ALL
    SELECT d + INTERVAL 1 DAY FROM cal
    WHERE d + INTERVAL 1 DAY < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01')
),
capacity AS (
    SELECT r.room_id, r.room_number, r.room_type, c.d,
           CASE
             WHEN r.room_type = 'SURGERY_SUITE' THEN 12
             WHEN r.room_type = 'EXAM_ROOM' AND DAYOFWEEK(c.d) <> 1 THEN 9   -- 1 = Sunday
             ELSE 0
           END AS available_hours
    FROM cal c
    CROSS JOIN facility_room r
    WHERE r.room_type IN ('SURGERY_SUITE', 'EXAM_ROOM')
),
booked AS (
    SELECT room_id, DATE(scheduled_start) AS d,
           SUM(TIMESTAMPDIFF(MINUTE, scheduled_start, scheduled_end)) / 60 AS booked_hours,
           COUNT(*) AS appointments
    FROM appointment
    WHERE status <> 'CANCELLED'
    GROUP BY room_id, DATE(scheduled_start)
)
SELECT DATE_FORMAT(cap.d, '%Y-%m')                     AS month,
       cap.room_number,
       cap.room_type,
       SUM(cap.available_hours)                         AS available_hours,
       ROUND(COALESCE(SUM(b.booked_hours), 0), 1)       AS booked_hours,
       COALESCE(SUM(b.appointments), 0)                 AS appointments,
       ROUND(100 * COALESCE(SUM(b.booked_hours), 0)
             / NULLIF(SUM(cap.available_hours), 0), 1)  AS utilization_pct
FROM capacity cap
LEFT JOIN booked b ON b.room_id = cap.room_id AND b.d = cap.d
GROUP BY DATE_FORMAT(cap.d, '%Y-%m'), cap.room_number, cap.room_type;


-- ----------------------------------------------------------------------------
-- AQ-2  Surgeon revenue yield and ranking by quarter
-- Stakeholder: Practice Manager / Medical Director. Decision: how to split
--              block time in the two surgery suites.
-- Revenue = total_gross_amount of TREATMENT invoices of COMPLETED
--   appointments, credited to the appointment's veterinarian. Penalty
--   invoices are not clinical work and are excluded. Only cases that started
--   before today count (test fixtures in 06 are booked in 2031+).
-- Surgical hours = scheduled duration of those cases in SURGERY_SUITE rooms.
-- Technique: CTE at appointment grain (one invoice per appointment and type,
--   so joins cannot fan out), RANK() and SUM() OVER (PARTITION BY quarter).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq2_surgeon_revenue AS
WITH appt_rev AS (
    SELECT a.appointment_id, a.veterinarian_id, r.room_type,
           CONCAT(YEAR(a.scheduled_start), '-Q', QUARTER(a.scheduled_start)) AS quarter,
           TIMESTAMPDIFF(MINUTE, a.scheduled_start, a.scheduled_end) / 60 AS hours,
           i.total_gross_amount AS revenue
    FROM appointment a
    JOIN facility_room r ON r.room_id = a.room_id
    JOIN invoice i       ON i.appointment_id = a.appointment_id
                        AND i.invoice_type = 'TREATMENT'
                        AND i.status <> 'VOID'
    WHERE a.status = 'COMPLETED'
      AND a.scheduled_start < CURRENT_DATE      -- excludes QA fixtures booked in 2031+
),
per_vet AS (
    SELECT quarter, veterinarian_id,
           SUM(revenue)                                                     AS revenue,
           SUM(CASE WHEN room_type = 'SURGERY_SUITE' THEN revenue END)      AS surgical_revenue,
           SUM(CASE WHEN room_type = 'SURGERY_SUITE' THEN hours ELSE 0 END) AS surgical_hours,
           SUM(CASE WHEN room_type = 'SURGERY_SUITE' THEN 1 ELSE 0 END)     AS surgeries,
           COUNT(*)                                                         AS cases
    FROM appt_rev
    GROUP BY quarter, veterinarian_id
)
SELECT p.quarter,
       CONCAT(s.first_name, ' ', s.last_name)                    AS surgeon,
       p.cases,
       p.surgeries,
       ROUND(p.surgical_hours, 1)                                AS surgical_hours,
       ROUND(p.revenue, 2)                                       AS revenue,
       ROUND(p.surgical_revenue / NULLIF(p.surgical_hours, 0), 2) AS revenue_per_surgical_hour,
       ROUND(100 * p.revenue / SUM(p.revenue) OVER (PARTITION BY p.quarter), 1) AS share_of_quarter_pct,
       RANK() OVER (PARTITION BY p.quarter ORDER BY p.revenue DESC) AS revenue_rank
FROM per_vet p
JOIN staff_member s ON s.staff_id = p.veterinarian_id;


-- ----------------------------------------------------------------------------
-- AQ-3  Unbilled medication (drug leakage) by month and drug schedule (CH-2)
-- Stakeholder: Practice Manager, pharmacy lead. Decision: where to audit
--              charting; did go-live close the paper-chart gap?
-- Dispensed = dispensed_medication rows on appointments that already have a
--   TREATMENT invoice (patients still in RECOVERY are not billable yet).
-- Billed = an invoice_line_item of type MEDICATION_CHARGE on that invoice
--   points to the dispense_id (reference_id).
-- Leakage % = unbilled value / dispensed value (quantity x billed_unit_price).
-- Technique: LEFT JOIN anti-match, conditional aggregation, RANK() per month.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq3_unbilled_medication AS
WITH dispensed AS (
    SELECT dm.dispense_id, dm.medication_id,
           DATE_FORMAT(dm.administered_at, '%Y-%m')          AS month,
           dm.quantity_administered                          AS quantity,
           dm.quantity_administered * dm.billed_unit_price   AS value,
           CASE WHEN il.line_item_id IS NULL THEN 1 ELSE 0 END AS is_unbilled
    FROM dispensed_medication dm
    JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
    JOIN invoice i        ON i.appointment_id = pl.appointment_id
                         AND i.invoice_type = 'TREATMENT'
                         AND i.status <> 'VOID'
    LEFT JOIN invoice_line_item il ON il.invoice_id = i.invoice_id
                                  AND il.item_type = 'MEDICATION_CHARGE'
                                  AND il.reference_id = dm.dispense_id
),
agg AS (
    SELECT d.month, m.trade_name, m.drug_schedule,
           SUM(d.quantity)                 AS units_dispensed,
           SUM(d.quantity * d.is_unbilled) AS units_unbilled,
           SUM(d.value)                    AS value_dispensed,
           SUM(d.value * d.is_unbilled)    AS value_unbilled
    FROM dispensed d
    JOIN medication_inventory m ON m.medication_id = d.medication_id
    GROUP BY d.month, m.trade_name, m.drug_schedule
)
SELECT month, trade_name, drug_schedule,
       CASE WHEN drug_schedule = 'NON_CONTROLLED' THEN 'Non-controlled' ELSE 'Controlled' END AS control_class,
       units_dispensed, units_unbilled,
       ROUND(value_dispensed, 2) AS value_dispensed,
       ROUND(value_unbilled, 2)  AS value_unbilled,
       ROUND(100 * value_unbilled / NULLIF(value_dispensed, 0), 1) AS leakage_pct,
       RANK() OVER (PARTITION BY month ORDER BY value_unbilled DESC) AS leakage_rank_in_month
FROM agg;


-- ----------------------------------------------------------------------------
-- AQ-4  Cancellation cohorts by booking month and lead time (BR-08)
-- Stakeholder: Front desk lead, Practice Manager. Decision: deposits or
--              reminder calls for long-lead bookings.
-- Cohort = month the booking was made (appointment.created_at) x lead-time
--   bucket. Only appointments whose start is in the past (outcome known).
-- Cancelled at = the audit row with new_status = 'CANCELLED'
--   (falls back to appointment.updated_at if no audit row exists).
-- Late = cancelled less than 24 h before scheduled_start.
-- Penalty billed / collected = CANCELLATION_PENALTY invoices and their
--   payments (payments pre-aggregated so they are not double counted).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq4_cancellation_cohorts AS
WITH cancel_time AS (
    SELECT appointment_id, MIN(changed_at) AS cancelled_at
    FROM appointment_status_audit
    WHERE new_status = 'CANCELLED'
    GROUP BY appointment_id
),
penalty AS (
    SELECT i.appointment_id,
           SUM(i.total_gross_amount)  AS penalty_billed,
           SUM(COALESCE(p.paid, 0))   AS penalty_collected
    FROM invoice i
    LEFT JOIN (SELECT invoice_id, SUM(amount_paid) AS paid
               FROM payment_transaction GROUP BY invoice_id) p
           ON p.invoice_id = i.invoice_id
    WHERE i.invoice_type = 'CANCELLATION_PENALTY'
      AND i.status <> 'VOID'
    GROUP BY i.appointment_id
),
base AS (
    SELECT a.appointment_id,
           DATE_FORMAT(a.created_at, '%Y-%m') AS booking_month,
           CASE
             WHEN TIMESTAMPDIFF(DAY, a.created_at, a.scheduled_start) < 3  THEN '1: <3 days'
             WHEN TIMESTAMPDIFF(DAY, a.created_at, a.scheduled_start) < 14 THEN '2: 3-13 days'
             ELSE '3: 14+ days'
           END AS lead_time_bucket,
           a.status = 'CANCELLED' AS is_cancelled,
           a.status = 'CANCELLED'
             AND TIMESTAMPDIFF(MINUTE, COALESCE(ct.cancelled_at, a.updated_at), a.scheduled_start) < 24 * 60
             AS is_late_cancel
    FROM appointment a
    LEFT JOIN cancel_time ct ON ct.appointment_id = a.appointment_id
    WHERE a.scheduled_start < CURRENT_DATE
      AND a.appointment_type = 'ELECTIVE'
)
SELECT b.booking_month, b.lead_time_bucket,
       COUNT(*)                                       AS bookings,
       SUM(b.is_cancelled)                            AS cancellations,
       SUM(b.is_late_cancel)                          AS late_cancellations,
       ROUND(100 * SUM(b.is_cancelled) / COUNT(*), 1) AS cancel_rate_pct,
       ROUND(100 * SUM(b.is_late_cancel) / NULLIF(SUM(b.is_cancelled), 0), 1) AS late_share_of_cancels_pct,
       COALESCE(SUM(pn.penalty_billed), 0)            AS penalty_billed,
       COALESCE(SUM(pn.penalty_collected), 0)         AS penalty_collected
FROM base b
LEFT JOIN penalty pn ON pn.appointment_id = b.appointment_id
GROUP BY b.booking_month, b.lead_time_bucket;


-- ----------------------------------------------------------------------------
-- AQ-5  Accounts receivable aging and BR-01 credit holds
-- Stakeholder: Practice Manager / billing. Decision: who to call, what to
--              send to collections, how many clients cannot book electives.
-- Open balance per invoice = total_gross_amount - all payments on it
--   (insurer deposits included). VOID invoices are excluded.
-- Days past due = CURRENT_DATE - due_date; buckets Current, 1-30, 31-60,
--   61-90, 90+.
-- BR-01 hold: the SAME test sp_book_surgical_appointment uses (status in
--   UNPAID / PARTIALLY_PAID / SENT_TO_COLLECTIONS and due_date more than
--   30 days ago), so the dashboard number equals what the booking SP blocks.
-- Technique: payments pre-aggregated per invoice (double-count trap), CASE
--   buckets, COUNT(DISTINCT), SUM() OVER () for share. The hold count is one
--   clinic-wide figure repeated on each row and must not be summed.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq5_ar_aging AS
WITH paid AS (
    SELECT invoice_id, SUM(amount_paid) AS paid
    FROM payment_transaction
    GROUP BY invoice_id
),
open_inv AS (
    SELECT i.invoice_id, i.client_id, c.client_type,
           i.total_gross_amount - COALESCE(p.paid, 0) AS open_balance,
           DATEDIFF(CURRENT_DATE, i.due_date)         AS days_past_due
    FROM invoice i
    JOIN client c    ON c.client_id = i.client_id
    LEFT JOIN paid p ON p.invoice_id = i.invoice_id
    WHERE i.status <> 'VOID'
      AND i.total_gross_amount - COALESCE(p.paid, 0) > 0.005
),
bucketed AS (
    SELECT o.*,
           CASE
             WHEN days_past_due <= 0  THEN '0 Current'
             WHEN days_past_due <= 30 THEN '1 1-30 days'
             WHEN days_past_due <= 60 THEN '2 31-60 days'
             WHEN days_past_due <= 90 THEN '3 61-90 days'
             ELSE '4 90+ days'
           END AS aging_bucket
    FROM open_inv o
),
holds AS (
    SELECT COUNT(DISTINCT client_id) AS clients_on_br01_hold
    FROM invoice
    WHERE status IN ('UNPAID', 'PARTIALLY_PAID', 'SENT_TO_COLLECTIONS')
      AND due_date < CURRENT_DATE - INTERVAL 30 DAY
)
SELECT b.aging_bucket, b.client_type,
       COUNT(*)                      AS open_invoices,
       COUNT(DISTINCT b.client_id)   AS clients,
       ROUND(SUM(b.open_balance), 2) AS open_balance,
       ROUND(100 * SUM(b.open_balance) / SUM(SUM(b.open_balance)) OVER (), 1) AS share_of_ar_pct,
       MAX(h.clients_on_br01_hold)   AS clinic_clients_on_br01_hold
FROM bucketed b
CROSS JOIN holds h
GROUP BY b.aging_bucket, b.client_type;


-- ----------------------------------------------------------------------------
-- AQ-6  Medication stock cover and reorder priority (CH-2)
-- Stakeholder: Pharmacy / surgical tech lead. Decision: what to reorder this
--              week so no case runs out mid-surgery.
-- Avg daily use = units dispensed in the last 90 days / 90. Every drug is
--   listed, also ones not used (LEFT JOIN + COALESCE).
-- Days of cover = units_on_hand / avg daily use.
-- Technique: LEFT JOIN from full inventory, peak week via second CTE,
--   ROW_NUMBER() for the reorder priority.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq6_stock_cover AS
WITH use90 AS (
    SELECT medication_id, SUM(quantity_administered) AS units_90d
    FROM dispensed_medication
    WHERE administered_at >= CURRENT_DATE - INTERVAL 90 DAY
      AND administered_at <  CURRENT_DATE
    GROUP BY medication_id
),
weekly AS (
    SELECT medication_id, YEARWEEK(administered_at, 3) AS yw,
           SUM(quantity_administered) AS units_week
    FROM dispensed_medication
    WHERE administered_at >= CURRENT_DATE - INTERVAL 90 DAY
      AND administered_at <  CURRENT_DATE
    GROUP BY medication_id, YEARWEEK(administered_at, 3)
),
peak AS (
    SELECT medication_id, MAX(units_week) AS peak_week_units
    FROM weekly GROUP BY medication_id
)
SELECT m.trade_name, m.drug_schedule, m.unit_measure,
       m.units_on_hand, m.reorder_threshold,
       COALESCE(u.units_90d, 0)                         AS units_used_90d,
       ROUND(COALESCE(u.units_90d, 0) / 90, 2)          AS avg_daily_use,
       COALESCE(pk.peak_week_units, 0)                  AS peak_week_units,
       ROUND(m.units_on_hand / NULLIF(COALESCE(u.units_90d, 0) / 90, 0), 1) AS days_of_cover,
       m.units_on_hand <= m.reorder_threshold           AS below_reorder_threshold,
       ROW_NUMBER() OVER (ORDER BY
           m.units_on_hand <= m.reorder_threshold DESC,
           m.units_on_hand / NULLIF(COALESCE(u.units_90d, 0) / 90, 0) ASC) AS reorder_priority
FROM medication_inventory m
LEFT JOIN use90 u ON u.medication_id = m.medication_id
LEFT JOIN peak pk ON pk.medication_id = m.medication_id;


-- ----------------------------------------------------------------------------
-- AQ-7  Monthly revenue: billed vs collected, insurer vs client
-- Stakeholder: Owner / Practice Manager. Decision: cash planning; are
--              insurer payments slowing down?
-- Billed = SUM(total_gross_amount) by issue month (all non-VOID invoices),
--   split into insurance_claim_amount and client_copay_amount.
-- Collected = SUM(amount_paid) by payment month (cash basis); insurer =
--   payment_method 'INSURANCE_DIRECT_DEPOSIT'.
-- Every month appears, also with zero activity.
-- Technique: recursive month calendar, separate CTEs for billed and
--   collected (no join fan-out), LAG() for month-over-month change,
--   AVG() OVER (ROWS 2 PRECEDING) for a 3-month moving average.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq7_revenue_trend AS
WITH RECURSIVE months AS (
    SELECT CAST(DATE_FORMAT((SELECT MIN(issue_date) FROM invoice), '%Y-%m-01') AS DATE) AS m
    UNION ALL
    SELECT m + INTERVAL 1 MONTH FROM months
    WHERE m + INTERVAL 1 MONTH <= CURRENT_DATE
),
billed AS (
    SELECT DATE_FORMAT(issue_date, '%Y-%m-01') AS m,
           SUM(total_gross_amount)     AS billed,
           SUM(insurance_claim_amount) AS billed_insurer,
           SUM(client_copay_amount)    AS billed_client
    FROM invoice
    WHERE status <> 'VOID'
    GROUP BY DATE_FORMAT(issue_date, '%Y-%m-01')
),
collected AS (
    SELECT DATE_FORMAT(payment_date, '%Y-%m-01') AS m,
           SUM(amount_paid) AS collected,
           SUM(CASE WHEN payment_method = 'INSURANCE_DIRECT_DEPOSIT' THEN amount_paid ELSE 0 END) AS collected_insurer
    FROM payment_transaction
    GROUP BY DATE_FORMAT(payment_date, '%Y-%m-01')
)
SELECT DATE_FORMAT(mo.m, '%Y-%m')                 AS month,
       ROUND(COALESCE(b.billed, 0), 2)            AS billed,
       ROUND(COALESCE(b.billed_insurer, 0), 2)    AS billed_insurer,
       ROUND(COALESCE(b.billed_client, 0), 2)     AS billed_client,
       ROUND(COALESCE(c.collected, 0), 2)         AS collected,
       ROUND(COALESCE(c.collected_insurer, 0), 2) AS collected_insurer,
       ROUND(100 * (COALESCE(b.billed, 0) - LAG(COALESCE(b.billed, 0)) OVER w)
             / NULLIF(LAG(COALESCE(b.billed, 0)) OVER w, 0), 1) AS billed_mom_pct,
       ROUND(AVG(COALESCE(b.billed, 0)) OVER (ORDER BY mo.m ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
                                                  AS billed_3m_avg
FROM months mo
LEFT JOIN billed b    ON b.m = mo.m
LEFT JOIN collected c ON c.m = mo.m
WINDOW w AS (ORDER BY mo.m);


-- ----------------------------------------------------------------------------
-- AQ-8  Surgery suite turnaround gaps (CH-1)
-- Stakeholder: OR coordinator / surgical tech lead. Decision: enforce a
--              minimum cleaning buffer, or fill long idle gaps.
-- Gap = next case start - this case end, same suite, same day, cases that
--   were not cancelled. Tight = under 30 min (assumed minimum to clean and
--   re-sterilise a suite). Idle = over 90 min.
-- Technique: LEAD() OVER (PARTITION BY room, day ORDER BY start), then a
--   monthly aggregation.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq8_suite_turnaround AS
WITH cases AS (
    SELECT a.room_id, r.room_number, a.scheduled_start, a.scheduled_end,
           LEAD(a.scheduled_start) OVER (
               PARTITION BY a.room_id, DATE(a.scheduled_start)
               ORDER BY a.scheduled_start) AS next_start
    FROM appointment a
    JOIN facility_room r ON r.room_id = a.room_id
    WHERE r.room_type = 'SURGERY_SUITE'
      AND a.status <> 'CANCELLED'
      AND a.scheduled_start < CURRENT_DATE
),
gaps AS (
    SELECT room_number, DATE_FORMAT(scheduled_start, '%Y-%m') AS month,
           TIMESTAMPDIFF(MINUTE, scheduled_end, next_start) AS gap_min
    FROM cases
    WHERE next_start IS NOT NULL
)
SELECT month, room_number,
       COUNT(*)                                     AS turnovers,
       ROUND(AVG(gap_min), 0)                       AS avg_gap_min,
       SUM(gap_min < 30)                            AS tight_turnovers,
       ROUND(100 * SUM(gap_min < 30) / COUNT(*), 1) AS tight_pct,
       SUM(gap_min > 90)                            AS idle_gaps,
       ROUND(SUM(CASE WHEN gap_min > 90 THEN gap_min - 90 ELSE 0 END) / 60, 1) AS idle_hours_beyond_90min
FROM gaps
GROUP BY month, room_number;


-- ============================================================================
-- PART 3. DASHBOARD ACCESS
-- 04_security.sql (A) already gives analyst_role column-limited SELECT.
-- The dashboard only reads these eight views; grant them here because the
-- views do not exist yet when 04 runs.
-- ============================================================================
GRANT SELECT ON clinicops_db.vw_aq1_room_utilization     TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq2_surgeon_revenue      TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq3_unbilled_medication  TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq4_cancellation_cohorts TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq5_ar_aging             TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq6_stock_cover          TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq7_revenue_trend        TO 'analyst_role';
GRANT SELECT ON clinicops_db.vw_aq8_suite_turnaround     TO 'analyst_role';


-- ============================================================================
-- PART 4. RUN THE EIGHT QUERIES
-- ============================================================================
-- AQ-1: last 3 months, busiest rooms first
SELECT * FROM vw_aq1_room_utilization
WHERE month >= DATE_FORMAT(CURRENT_DATE - INTERVAL 3 MONTH, '%Y-%m')
ORDER BY month, utilization_pct DESC;

-- AQ-2: surgeon ranking per quarter
SELECT * FROM vw_aq2_surgeon_revenue ORDER BY quarter, revenue_rank;

-- AQ-3: controlled vs non-controlled leakage, before vs after go-live (Sep 2026)
SELECT CASE WHEN month < '2026-09' THEN 'before go-live' ELSE 'after go-live' END AS period,
       control_class,
       ROUND(SUM(value_unbilled), 2) AS value_unbilled,
       ROUND(100 * SUM(value_unbilled) / NULLIF(SUM(value_dispensed), 0), 1) AS leakage_pct
FROM vw_aq3_unbilled_medication
GROUP BY period, control_class
ORDER BY period DESC, control_class;

-- AQ-4: cancellation and late-cancellation rate by lead time
SELECT lead_time_bucket, SUM(bookings) AS bookings, SUM(cancellations) AS cancellations,
       ROUND(100 * SUM(cancellations) / SUM(bookings), 1) AS cancel_rate_pct,
       SUM(late_cancellations) AS late_cancellations,
       SUM(penalty_billed) AS penalty_billed, SUM(penalty_collected) AS penalty_collected
FROM vw_aq4_cancellation_cohorts
GROUP BY lead_time_bucket ORDER BY lead_time_bucket;

-- AQ-5: aging buckets
SELECT * FROM vw_aq5_ar_aging ORDER BY aging_bucket, client_type;

-- AQ-6: reorder list
SELECT * FROM vw_aq6_stock_cover ORDER BY reorder_priority;

-- AQ-7: monthly trend
SELECT * FROM vw_aq7_revenue_trend ORDER BY month;

-- AQ-8: turnaround by suite and month
SELECT * FROM vw_aq8_suite_turnaround ORDER BY month, room_number;

SELECT '05_analytics_and_index.sql executed successfully.' AS status;
