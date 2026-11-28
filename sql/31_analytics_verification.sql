-- =====================================================================
-- 31_analytics_verification.sql  |  Owner: Person C
-- Independent checks for the eight analytical views.
-- Each check computes the same figure a second way (different join
-- path or a subquery) and returns PASS/FAIL. Run as admin, not as the
-- dashboard user. Paste the output into the report (Ch. 5, verification).
-- =====================================================================
USE clinicops;

-- V-1 (AQ-7) Billed revenue across all months = raw invoice total
SELECT 'V-1 AQ-7 billed reconciles with INVOICE' AS check_id,
       (SELECT SUM(billed) FROM vw_aq7_revenue_trend)                         AS view_value,
       (SELECT SUM(total_amount) FROM invoice
         WHERE issue_date < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01'))           AS independent_value,
       CASE WHEN ABS((SELECT SUM(billed) FROM vw_aq7_revenue_trend)
                   - (SELECT SUM(total_amount) FROM invoice
                       WHERE issue_date < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01'))) < 0.01
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-2 (AQ-7) Collected = raw payments
SELECT 'V-2 AQ-7 collected reconciles with PAYMENT_TRANSACTION' AS check_id,
       (SELECT SUM(collected) FROM vw_aq7_revenue_trend) AS view_value,
       (SELECT SUM(amount) FROM payment_transaction
         WHERE paid_at < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01')) AS independent_value,
       CASE WHEN ABS((SELECT SUM(collected) FROM vw_aq7_revenue_trend)
                   - (SELECT SUM(amount) FROM payment_transaction
                       WHERE paid_at < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01'))) < 0.01
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-3 (AQ-2) Surgeon revenue sums to discharge revenue of completed cases,
--            computed from INVOICE_LINE instead of INVOICE header
SELECT 'V-3 AQ-2 surgeon revenue = sum of invoice lines' AS check_id,
       (SELECT SUM(revenue) FROM vw_aq2_surgeon_revenue) AS view_value,
       (SELECT SUM(il.line_total)
          FROM invoice_line il
          JOIN invoice i     ON i.invoice_id = il.invoice_id AND i.invoice_type = 'DISCHARGE'
          JOIN appointment a ON a.appointment_id = i.appointment_id AND a.status = 'COMPLETED') AS independent_value,
       CASE WHEN ABS((SELECT SUM(revenue) FROM vw_aq2_surgeon_revenue)
                   - (SELECT SUM(il.line_total) FROM invoice_line il
                        JOIN invoice i ON i.invoice_id = il.invoice_id AND i.invoice_type = 'DISCHARGE'
                        JOIN appointment a ON a.appointment_id = i.appointment_id AND a.status = 'COMPLETED')) < 1
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-4 (AQ-3) Unbilled units via NOT EXISTS instead of LEFT JOIN
SELECT 'V-4 AQ-3 unbilled units via NOT EXISTS' AS check_id,
       (SELECT SUM(units_unbilled) FROM vw_aq3_unbilled_medication) AS view_value,
       (SELECT SUM(dm.quantity)
          FROM dispensed_medication dm
          JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
         WHERE EXISTS (SELECT 1 FROM invoice i
                        WHERE i.appointment_id = pl.appointment_id AND i.invoice_type = 'DISCHARGE')
           AND NOT EXISTS (SELECT 1 FROM invoice_line il WHERE il.dispensed_id = dm.dispensed_id)) AS independent_value,
       CASE WHEN (SELECT SUM(units_unbilled) FROM vw_aq3_unbilled_medication)
               = (SELECT SUM(dm.quantity) FROM dispensed_medication dm
                    JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
                   WHERE EXISTS (SELECT 1 FROM invoice i WHERE i.appointment_id = pl.appointment_id
                                   AND i.invoice_type = 'DISCHARGE')
                     AND NOT EXISTS (SELECT 1 FROM invoice_line il WHERE il.dispensed_id = dm.dispensed_id))
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-5 (AQ-5) Open client A/R via correlated subquery per invoice
SELECT 'V-5 AQ-5 open A/R via correlated subquery' AS check_id,
       (SELECT SUM(open_balance) FROM vw_aq5_ar_aging) AS view_value,
       (SELECT ROUND(SUM(x.bal), 2) FROM (
            SELECT i.client_portion - (SELECT COALESCE(SUM(p.amount), 0) FROM payment_transaction p
                                        WHERE p.invoice_id = i.invoice_id AND p.payer = 'CLIENT') AS bal
            FROM invoice i WHERE i.payment_status <> 'WRITTEN_OFF') x
         WHERE x.bal > 0.005) AS independent_value,
       CASE WHEN ABS((SELECT SUM(open_balance) FROM vw_aq5_ar_aging)
                   - (SELECT SUM(x.bal) FROM (
                        SELECT i.client_portion - (SELECT COALESCE(SUM(p.amount), 0) FROM payment_transaction p
                                                    WHERE p.invoice_id = i.invoice_id AND p.payer = 'CLIENT') AS bal
                        FROM invoice i WHERE i.payment_status <> 'WRITTEN_OFF') x WHERE x.bal > 0.005)) < 0.05
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-6 (AQ-4) Cancellations in cohorts = raw count of cancelled past appointments
SELECT 'V-6 AQ-4 cancellations = raw count' AS check_id,
       (SELECT SUM(cancellations) FROM vw_aq4_cancellation_cohorts) AS view_value,
       (SELECT COUNT(*) FROM appointment
         WHERE status = 'CANCELLED' AND scheduled_start < CURRENT_DATE) AS independent_value,
       CASE WHEN (SELECT SUM(cancellations) FROM vw_aq4_cancellation_cohorts)
               = (SELECT COUNT(*) FROM appointment WHERE status = 'CANCELLED' AND scheduled_start < CURRENT_DATE)
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- V-7 (AQ-1) Hand check: SUITE-1, last complete month, booked hours
SELECT 'V-7 AQ-1 SUITE-1 last month booked hours' AS check_id,
       (SELECT booked_hours FROM vw_aq1_room_utilization
         WHERE room_code = 'SUITE-1'
           AND month = DATE_FORMAT(CURRENT_DATE - INTERVAL 1 MONTH, '%Y-%m')) AS view_value,
       (SELECT ROUND(SUM(TIMESTAMPDIFF(MINUTE, a.scheduled_start, a.scheduled_end)) / 60, 1)
          FROM appointment a JOIN facility_room r ON r.room_id = a.room_id
         WHERE r.room_code = 'SUITE-1' AND a.status <> 'CANCELLED'
           AND a.scheduled_start >= DATE_FORMAT(CURRENT_DATE - INTERVAL 1 MONTH, '%Y-%m-01')
           AND a.scheduled_start <  DATE_FORMAT(CURRENT_DATE, '%Y-%m-01')) AS independent_value,
       NULL AS result;   -- compare by eye; values must be equal

-- V-8 (AQ-6) Every medication appears, used or not (zero-activity trap)
SELECT 'V-8 AQ-6 all medications listed' AS check_id,
       (SELECT COUNT(*) FROM vw_aq6_stock_cover) AS view_value,
       (SELECT COUNT(*) FROM medication_inventory) AS independent_value,
       CASE WHEN (SELECT COUNT(*) FROM vw_aq6_stock_cover) = (SELECT COUNT(*) FROM medication_inventory)
            THEN 'PASS' ELSE 'FAIL' END AS result;

-- ---------------------------------------------------------------------
-- TRAP DEMO for the defense: why AQ-7 / AQ-5 aggregate payments first.
-- Joining invoice -> invoice_line -> payment repeats each payment once
-- per line. The naive figure is inflated; the CTE figure is correct.
-- ---------------------------------------------------------------------
SELECT 'naive join (WRONG)' AS method, ROUND(SUM(p.amount), 2) AS total_collected
FROM invoice i
JOIN invoice_line il       ON il.invoice_id = i.invoice_id
JOIN payment_transaction p ON p.invoice_id = i.invoice_id
UNION ALL
SELECT 'payments table alone (RIGHT)', ROUND(SUM(amount), 2) FROM payment_transaction;
