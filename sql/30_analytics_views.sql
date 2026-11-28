-- =====================================================================
-- 30_analytics_views.sql  |  Owner: Person C  |  Verifier: Person A
-- ClinicOps - Paws & Palms Specialty Vet & Surgical Hospital
-- Eight analytical questions (AQ-1 .. AQ-8), each wrapped in a view.
--
-- Why views: the dashboard logs in as dashboard_user (analyst_role),
-- which gets SELECT on these eight views and nothing else. The views
-- run with DEFINER rights, so the analyst never touches base tables or
-- client personal data (names, emails, licence numbers).
--
-- Run after: schema (A), seed data (B), procedures (B).
-- DBMS: MySQL 8.0 (RDS). Needs 8.0+ for CTEs and window functions.
-- Documentation of each question: docs/analytical_questions.md
-- =====================================================================
USE clinicops;

-- ---------------------------------------------------------------------
-- AQ-1  Room utilization by month (CH-1)
-- Stakeholder: Practice Manager. Decision: add suite hours / staff,
--              or move exam work out of under-used rooms.
-- Utilization = booked hours / available hours for each room and month.
--   Available hours: SURGERY 08:00-20:00 every day (12 h);
--                    EXAM 09:00-18:00 Mon-Sat (9 h). RECOVERY excluded.
--   Booked hours: appointments not CANCELLED, start date in the window.
--   Window: the 12 complete calendar months before the current month.
-- Technique: recursive CTE calendar, CROSS JOIN rooms, LEFT JOIN so
--   rooms/days with no bookings count as 0, not disappear.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq1_room_utilization AS
WITH RECURSIVE cal AS (
    SELECT DATE_FORMAT(CURRENT_DATE - INTERVAL 12 MONTH, '%Y-%m-01') AS d
    UNION ALL
    SELECT d + INTERVAL 1 DAY FROM cal
    WHERE d + INTERVAL 1 DAY < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01')
),
capacity AS (                         -- one row per room per day
    SELECT r.room_id, r.room_code, r.room_type, c.d,
           CASE
             WHEN r.room_type = 'SURGERY' THEN 12
             WHEN r.room_type = 'EXAM' AND DAYOFWEEK(c.d) <> 1 THEN 9  -- 1 = Sunday
             ELSE 0
           END AS available_hours
    FROM cal c
    CROSS JOIN facility_room r
    WHERE r.room_type IN ('SURGERY', 'EXAM')
),
booked AS (                           -- aggregate BEFORE joining
    SELECT room_id, DATE(scheduled_start) AS d,
           SUM(TIMESTAMPDIFF(MINUTE, scheduled_start, scheduled_end)) / 60 AS booked_hours,
           COUNT(*) AS appointments
    FROM appointment
    WHERE status <> 'CANCELLED'
    GROUP BY room_id, DATE(scheduled_start)
)
SELECT DATE_FORMAT(cap.d, '%Y-%m')                 AS month,
       cap.room_code,
       cap.room_type,
       SUM(cap.available_hours)                     AS available_hours,
       ROUND(COALESCE(SUM(b.booked_hours), 0), 1)   AS booked_hours,
       COALESCE(SUM(b.appointments), 0)             AS appointments,
       ROUND(100 * COALESCE(SUM(b.booked_hours), 0)
             / NULLIF(SUM(cap.available_hours), 0), 1) AS utilization_pct
FROM capacity cap
LEFT JOIN booked b ON b.room_id = cap.room_id AND b.d = cap.d
GROUP BY DATE_FORMAT(cap.d, '%Y-%m'), cap.room_code, cap.room_type;


-- ---------------------------------------------------------------------
-- AQ-2  Surgeon revenue yield and ranking by quarter
-- Stakeholder: Practice Manager / Medical Director. Decision: surgeon
--              block-time allocation in the two suites.
-- Revenue = invoice.total_amount of DISCHARGE invoices (services + drugs)
--   for COMPLETED appointments, attributed to the appointment's vet.
--   Penalty invoices are excluded (not clinical work).
-- Surgical hours = scheduled duration of those appointments in SURGERY rooms.
-- Technique: one CTE per grain (appointment) so joins cannot multiply
--   rows; RANK() and SUM() OVER (PARTITION BY quarter) for share.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq2_surgeon_revenue AS
WITH appt_rev AS (
    SELECT a.appointment_id, a.vet_id, r.room_type,
           CONCAT(YEAR(a.scheduled_start), '-Q', QUARTER(a.scheduled_start)) AS quarter,
           TIMESTAMPDIFF(MINUTE, a.scheduled_start, a.scheduled_end) / 60 AS hours,
           i.total_amount
    FROM appointment a
    JOIN facility_room r ON r.room_id = a.room_id
    JOIN invoice i       ON i.appointment_id = a.appointment_id
                        AND i.invoice_type = 'DISCHARGE'
    WHERE a.status = 'COMPLETED'
),
per_vet AS (
    SELECT quarter, vet_id,
           SUM(total_amount)                                              AS revenue,
           SUM(CASE WHEN room_type = 'SURGERY' THEN total_amount END)    AS surgical_revenue,
           SUM(CASE WHEN room_type = 'SURGERY' THEN hours ELSE 0 END)    AS surgical_hours,
           SUM(CASE WHEN room_type = 'SURGERY' THEN 1 ELSE 0 END)        AS surgeries,
           COUNT(*)                                                       AS cases
    FROM appt_rev
    GROUP BY quarter, vet_id
)
SELECT p.quarter,
       s.full_name                                            AS surgeon,
       p.cases,
       p.surgeries,
       ROUND(p.surgical_hours, 1)                             AS surgical_hours,
       ROUND(p.revenue, 2)                                    AS revenue,
       ROUND(p.surgical_revenue / NULLIF(p.surgical_hours, 0), 2) AS revenue_per_surgical_hour,
       ROUND(100 * p.revenue / SUM(p.revenue) OVER (PARTITION BY p.quarter), 1) AS share_of_quarter_pct,
       RANK() OVER (PARTITION BY p.quarter ORDER BY p.revenue DESC) AS revenue_rank
FROM per_vet p
JOIN staff_member s ON s.staff_id = p.vet_id;


-- ---------------------------------------------------------------------
-- AQ-3  Unbilled medication (drug leakage) by month and DEA schedule (CH-2)
-- Stakeholder: Practice Manager, pharmacy lead. Decision: where to audit
--              charting and whether the system closed the paper-chart gap.
-- Dispensed = DISPENSED_MEDICATION rows on appointments that already have
--   a DISCHARGE invoice (patients still in RECOVERY are not yet billable).
-- Billed    = the dispensed row is referenced by an INVOICE_LINE.
-- Leakage % = unbilled value / dispensed value.
-- Technique: LEFT JOIN anti-match, conditional aggregation,
--   RANK() within month.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq3_unbilled_medication AS
WITH dispensed AS (
    SELECT dm.dispensed_id, dm.medication_id,
           DATE_FORMAT(dm.dispensed_at, '%Y-%m') AS month,
           dm.quantity, dm.quantity * dm.unit_price_snapshot AS value,
           CASE WHEN il.invoice_line_id IS NULL THEN 1 ELSE 0 END AS is_unbilled
    FROM dispensed_medication dm
    JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
    JOIN invoice i        ON i.appointment_id = pl.appointment_id
                         AND i.invoice_type = 'DISCHARGE'
    LEFT JOIN invoice_line il ON il.dispensed_id = dm.dispensed_id
),
agg AS (
    SELECT d.month, m.trade_name, m.dea_schedule,
           SUM(d.quantity)                                   AS units_dispensed,
           SUM(d.quantity * d.is_unbilled)                   AS units_unbilled,
           SUM(d.value)                                      AS value_dispensed,
           SUM(d.value * d.is_unbilled)                      AS value_unbilled
    FROM dispensed d
    JOIN medication_inventory m ON m.medication_id = d.medication_id
    GROUP BY d.month, m.trade_name, m.dea_schedule
)
SELECT month, trade_name, dea_schedule,
       CASE WHEN dea_schedule = 'NONE' THEN 'Non-controlled' ELSE 'Controlled' END AS control_class,
       units_dispensed, units_unbilled,
       ROUND(value_dispensed, 2) AS value_dispensed,
       ROUND(value_unbilled, 2)  AS value_unbilled,
       ROUND(100 * value_unbilled / NULLIF(value_dispensed, 0), 1) AS leakage_pct,
       RANK() OVER (PARTITION BY month ORDER BY value_unbilled DESC) AS leakage_rank_in_month
FROM agg;


-- ---------------------------------------------------------------------
-- AQ-4  Cancellation cohorts by booking month and lead time (BR-08)
-- Stakeholder: Front desk lead, Practice Manager. Decision: deposit
--              policy / reminder calls for long-lead bookings.
-- Cohort = month the booking was MADE (booked_at) x lead-time bucket.
--   Only appointments whose scheduled start is in the past (outcome known).
-- Late cancellation = cancelled < 24 h before scheduled_start.
-- Fee collected = client payments on the CANCELLATION_FEE invoice.
-- Technique: payments aggregated in their own CTE (prevents the
--   invoice x payment double count), CASE buckets.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq4_cancellation_cohorts AS
WITH fee_paid AS (
    SELECT i.appointment_id, SUM(i.total_amount) AS fee_billed,
           SUM(COALESCE(p.paid, 0)) AS fee_collected
    FROM invoice i
    LEFT JOIN (SELECT invoice_id, SUM(amount) AS paid
               FROM payment_transaction GROUP BY invoice_id) p
           ON p.invoice_id = i.invoice_id
    WHERE i.invoice_type = 'CANCELLATION_FEE'
    GROUP BY i.appointment_id
),
base AS (
    SELECT a.appointment_id,
           DATE_FORMAT(a.booked_at, '%Y-%m') AS booking_month,
           CASE
             WHEN TIMESTAMPDIFF(DAY, a.booked_at, a.scheduled_start) < 3  THEN '1: <3 days'
             WHEN TIMESTAMPDIFF(DAY, a.booked_at, a.scheduled_start) < 14 THEN '2: 3-13 days'
             ELSE '3: 14+ days'
           END AS lead_time_bucket,
           a.status = 'CANCELLED' AS is_cancelled,
           a.status = 'CANCELLED'
             AND TIMESTAMPDIFF(MINUTE, a.cancelled_at, a.scheduled_start) < 24 * 60 AS is_late_cancel
    FROM appointment a
    WHERE a.scheduled_start < CURRENT_DATE
)
SELECT b.booking_month, b.lead_time_bucket,
       COUNT(*)                                        AS bookings,
       SUM(b.is_cancelled)                             AS cancellations,
       SUM(b.is_late_cancel)                           AS late_cancellations,
       ROUND(100 * SUM(b.is_cancelled) / COUNT(*), 1)  AS cancel_rate_pct,
       ROUND(100 * SUM(b.is_late_cancel) / NULLIF(SUM(b.is_cancelled), 0), 1) AS late_share_of_cancels_pct,
       COALESCE(SUM(f.fee_billed), 0)                  AS penalty_billed,
       COALESCE(SUM(f.fee_collected), 0)               AS penalty_collected
FROM base b
LEFT JOIN fee_paid f ON f.appointment_id = b.appointment_id
GROUP BY b.booking_month, b.lead_time_bucket;


-- ---------------------------------------------------------------------
-- AQ-5  Accounts receivable aging (client share) and BR-01 credit holds
-- Stakeholder: Practice Manager / billing. Decision: collections calls,
--              write-offs; how many clients are blocked from elective booking.
-- Open client balance per invoice = client_portion - client payments.
-- Days past due = CURRENT_DATE - due_date. Buckets: Current, 1-30,
--   31-60, 61-90, 90+. WRITTEN_OFF invoices excluded.
-- BR-01 hold = client has at least one invoice > 30 days past due with
--   open balance > 0.
-- Technique: payments pre-aggregated per invoice (double-count trap),
--   bucket CASE, COUNT(DISTINCT), window total for share. The BR-01
--   hold count is a clinic-wide figure repeated on each row (CROSS JOIN).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq5_ar_aging AS
WITH client_paid AS (
    SELECT invoice_id, SUM(amount) AS paid
    FROM payment_transaction
    WHERE payer = 'CLIENT'
    GROUP BY invoice_id
),
open_inv AS (
    SELECT i.invoice_id, i.client_id, c.client_type,
           i.client_portion - COALESCE(cp.paid, 0) AS open_balance,
           DATEDIFF(CURRENT_DATE, i.due_date)      AS days_past_due
    FROM invoice i
    JOIN client c ON c.client_id = i.client_id
    LEFT JOIN client_paid cp ON cp.invoice_id = i.invoice_id
    WHERE i.payment_status <> 'WRITTEN_OFF'
      AND i.client_portion - COALESCE(cp.paid, 0) > 0.005
),
bucketed AS (
    SELECT *,
           CASE
             WHEN days_past_due <= 0  THEN '0 Current'
             WHEN days_past_due <= 30 THEN '1 1-30 days'
             WHEN days_past_due <= 60 THEN '2 31-60 days'
             WHEN days_past_due <= 90 THEN '3 61-90 days'
             ELSE '4 90+ days'
           END AS aging_bucket
    FROM open_inv
),
holds AS (   -- one number for the whole clinic; a client can sit in several buckets,
             -- so this must not be summed across rows
    SELECT COUNT(DISTINCT client_id) AS clients_on_br01_hold
    FROM open_inv WHERE days_past_due > 30
)
SELECT b.aging_bucket, b.client_type,
       COUNT(*)                         AS open_invoices,
       COUNT(DISTINCT b.client_id)      AS clients,
       ROUND(SUM(b.open_balance), 2)    AS open_balance,
       ROUND(100 * SUM(b.open_balance) / SUM(SUM(b.open_balance)) OVER (), 1) AS share_of_ar_pct,
       MAX(h.clients_on_br01_hold)      AS clinic_clients_on_br01_hold
FROM bucketed b
CROSS JOIN holds h
GROUP BY b.aging_bucket, b.client_type;


-- ---------------------------------------------------------------------
-- AQ-6  Medication stock cover and reorder priority (CH-2)
-- Stakeholder: Pharmacy / surgical tech lead. Decision: what to reorder
--              this week so no surgery runs out mid-case.
-- Avg daily use = units dispensed in the last 90 days / 90 (every
--   medication listed, including ones not used: LEFT JOIN + COALESCE).
-- Days of cover = units_on_hand / avg daily use.
-- Technique: LEFT JOIN from full inventory, window ROW_NUMBER for
--   priority, peak week via a second CTE with MAX() OVER.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq6_stock_cover AS
WITH use90 AS (
    SELECT medication_id, SUM(quantity) AS units_90d
    FROM dispensed_medication
    WHERE dispensed_at >= CURRENT_DATE - INTERVAL 90 DAY
      AND dispensed_at <  CURRENT_DATE
    GROUP BY medication_id
),
weekly AS (
    SELECT medication_id, YEARWEEK(dispensed_at, 3) AS yw, SUM(quantity) AS units_week
    FROM dispensed_medication
    WHERE dispensed_at >= CURRENT_DATE - INTERVAL 90 DAY
      AND dispensed_at <  CURRENT_DATE
    GROUP BY medication_id, YEARWEEK(dispensed_at, 3)
),
peak AS (
    SELECT medication_id, MAX(units_week) AS peak_week_units
    FROM weekly GROUP BY medication_id
)
SELECT m.trade_name, m.category, m.dea_schedule,
       m.units_on_hand, m.reorder_point,
       COALESCE(u.units_90d, 0)                            AS units_used_90d,
       ROUND(COALESCE(u.units_90d, 0) / 90, 2)             AS avg_daily_use,
       COALESCE(pk.peak_week_units, 0)                     AS peak_week_units,
       ROUND(m.units_on_hand / NULLIF(COALESCE(u.units_90d, 0) / 90, 0), 1) AS days_of_cover,
       m.units_on_hand <= m.reorder_point                  AS below_reorder_point,
       ROW_NUMBER() OVER (ORDER BY
           m.units_on_hand <= m.reorder_point DESC,
           m.units_on_hand / NULLIF(COALESCE(u.units_90d, 0) / 90, 0) ASC) AS reorder_priority
FROM medication_inventory m
LEFT JOIN use90 u ON u.medication_id = m.medication_id
LEFT JOIN peak pk ON pk.medication_id = m.medication_id;


-- ---------------------------------------------------------------------
-- AQ-7  Monthly revenue trend: billed vs collected, insurer vs client
-- Stakeholder: Owner / Practice Manager. Decision: cash planning,
--              whether insurer delays are growing.
-- Billed = SUM(invoice.total_amount) by issue month (all invoice types).
-- Collected = SUM(payment amount) by payment month (cash basis).
-- Every month in the window appears, even with zero activity.
-- Technique: recursive month calendar, separate CTEs for billed and
--   collected (no join fan-out), LAG() for month-over-month change,
--   AVG() OVER (ROWS 2 PRECEDING) for 3-month moving average.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq7_revenue_trend AS
WITH RECURSIVE months AS (
    SELECT DATE_FORMAT((SELECT MIN(issue_date) FROM invoice), '%Y-%m-01') AS m
    UNION ALL
    SELECT m + INTERVAL 1 MONTH FROM months
    WHERE m + INTERVAL 1 MONTH < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01')
),
billed AS (
    SELECT DATE_FORMAT(issue_date, '%Y-%m-01') AS m,
           SUM(total_amount) AS billed, SUM(insurance_portion) AS billed_insurer,
           SUM(client_portion) AS billed_client
    FROM invoice GROUP BY DATE_FORMAT(issue_date, '%Y-%m-01')
),
collected AS (
    SELECT DATE_FORMAT(paid_at, '%Y-%m-01') AS m,
           SUM(amount) AS collected,
           SUM(CASE WHEN payer = 'INSURER' THEN amount ELSE 0 END) AS collected_insurer
    FROM payment_transaction GROUP BY DATE_FORMAT(paid_at, '%Y-%m-01')
)
SELECT DATE_FORMAT(mo.m, '%Y-%m')                  AS month,
       ROUND(COALESCE(b.billed, 0), 2)             AS billed,
       ROUND(COALESCE(b.billed_insurer, 0), 2)     AS billed_insurer,
       ROUND(COALESCE(b.billed_client, 0), 2)      AS billed_client,
       ROUND(COALESCE(c.collected, 0), 2)          AS collected,
       ROUND(COALESCE(c.collected_insurer, 0), 2)  AS collected_insurer,
       ROUND(100 * (COALESCE(b.billed, 0) - LAG(COALESCE(b.billed, 0)) OVER w)
             / NULLIF(LAG(COALESCE(b.billed, 0)) OVER w, 0), 1)  AS billed_mom_pct,
       ROUND(AVG(COALESCE(b.billed, 0)) OVER (ORDER BY mo.m ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
                                                   AS billed_3m_avg
FROM months mo
LEFT JOIN billed b    ON b.m = mo.m
LEFT JOIN collected c ON c.m = mo.m
WINDOW w AS (ORDER BY mo.m);


-- ---------------------------------------------------------------------
-- AQ-8  Surgical suite turnaround gaps (CH-1)
-- Stakeholder: OR coordinator / surgical tech lead. Decision: enforce a
--              minimum sterilisation buffer, or fill long idle gaps.
-- Gap = next case start - this case end, same suite, same day,
--   non-cancelled cases only.
-- Tight turnaround = gap < 30 min (assumed minimum to clean and
--   re-sterilise a suite). Idle gap = gap > 90 min.
-- Technique: LEAD() OVER (PARTITION BY suite, day ORDER BY start),
--   then monthly aggregation.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_aq8_suite_turnaround AS
WITH cases AS (
    SELECT a.room_id, r.room_code, a.scheduled_start, a.scheduled_end,
           LEAD(a.scheduled_start) OVER (
               PARTITION BY a.room_id, DATE(a.scheduled_start)
               ORDER BY a.scheduled_start) AS next_start
    FROM appointment a
    JOIN facility_room r ON r.room_id = a.room_id
    WHERE r.room_type = 'SURGERY'
      AND a.status <> 'CANCELLED'
      AND a.scheduled_start < CURRENT_DATE
),
gaps AS (
    SELECT room_code, DATE_FORMAT(scheduled_start, '%Y-%m') AS month,
           TIMESTAMPDIFF(MINUTE, scheduled_end, next_start) AS gap_min
    FROM cases
    WHERE next_start IS NOT NULL
)
SELECT month, room_code,
       COUNT(*)                                          AS turnovers,
       ROUND(AVG(gap_min), 0)                            AS avg_gap_min,
       SUM(gap_min < 30)                                 AS tight_turnovers,
       ROUND(100 * SUM(gap_min < 30) / COUNT(*), 1)      AS tight_pct,
       SUM(gap_min > 90)                                 AS idle_gaps,
       ROUND(SUM(CASE WHEN gap_min > 90 THEN gap_min - 90 ELSE 0 END) / 60, 1) AS idle_hours_beyond_90min
FROM gaps
GROUP BY month, room_code;
