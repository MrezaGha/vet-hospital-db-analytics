-- =====================================================================
-- 51_rollback_demo.sql  |  Owner: Person C  |  Verifier: Person B
-- Live rollback proof for the client review (BR-07, CH-2, acceptance
-- criterion 2 "zero orphan records"). Follows the brief's four steps:
--   1. show BEFORE   2. run the multistep operation that fails partway
--   3. show the error   4. show AFTER is identical to BEFORE
-- Run block by block in Workbench/DBeaver and talk through each result.
-- Screenshot steps 1, 3 and 4 for the report (evidence/rollback_*.png).
-- =====================================================================
USE clinicops;

-- ---------------------------------------------------------------------
-- Step 0  Pick a patient in RECOVERY with at least 3 drug lines
-- ---------------------------------------------------------------------
SELECT pl.appointment_id INTO @appt
FROM procedure_log pl
JOIN dispensed_medication dm ON dm.procedure_log_id = pl.procedure_log_id
JOIN appointment a ON a.appointment_id = pl.appointment_id
WHERE a.status = 'RECOVERY'
GROUP BY pl.appointment_id
HAVING COUNT(*) >= 3
ORDER BY pl.appointment_id DESC
LIMIT 1;

-- The drug lines the discharge will process, in processing order
SELECT dm.dispensed_id, m.medication_id, m.trade_name, dm.quantity AS qty_to_bill,
       m.units_on_hand
FROM dispensed_medication dm
JOIN procedure_log pl        ON pl.procedure_log_id = dm.procedure_log_id
JOIN medication_inventory m  ON m.medication_id = dm.medication_id
WHERE pl.appointment_id = @appt
ORDER BY dm.dispensed_id;

-- Inject the failure: the THIRD drug line gets less stock than it needs.
-- Lines 1 and 2 will already be written when line 3 fails.
SELECT dm.medication_id, dm.quantity INTO @fail_med, @fail_qty
FROM dispensed_medication dm
JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
WHERE pl.appointment_id = @appt
ORDER BY dm.dispensed_id LIMIT 1 OFFSET 2;
SELECT units_on_hand INTO @saved_stock FROM medication_inventory WHERE medication_id = @fail_med;
UPDATE medication_inventory SET units_on_hand = @fail_qty - 1 WHERE medication_id = @fail_med;

-- ---------------------------------------------------------------------
-- Step 1  BEFORE snapshot
-- ---------------------------------------------------------------------
SELECT 'BEFORE' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                    AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                      AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line)                                              AS invoice_lines_total,
       (SELECT GROUP_CONCAT(CONCAT(m.medication_id, ':', m.units_on_hand) ORDER BY dm.dispensed_id)
          FROM dispensed_medication dm
          JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
          JOIN medication_inventory m ON m.medication_id = dm.medication_id
         WHERE pl.appointment_id = @appt)                                               AS stock_by_med,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt)     AS audit_rows;

-- ---------------------------------------------------------------------
-- Step 2 + 3  Run the discharge. Expected:
--   ERROR 1644 (45000): BR-05: insufficient stock for <drug>
-- ---------------------------------------------------------------------
CALL sp_patient_discharge_settlement(@appt);

-- ---------------------------------------------------------------------
-- Step 4  AFTER snapshot - every column must equal BEFORE
-- (no invoice header, no lines 1-2, stock of drugs 1-2 not decremented,
--  status still RECOVERY, no audit row for COMPLETED)
-- ---------------------------------------------------------------------
SELECT 'AFTER' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                    AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                      AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line)                                              AS invoice_lines_total,
       (SELECT GROUP_CONCAT(CONCAT(m.medication_id, ':', m.units_on_hand) ORDER BY dm.dispensed_id)
          FROM dispensed_medication dm
          JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
          JOIN medication_inventory m ON m.medication_id = dm.medication_id
         WHERE pl.appointment_id = @appt)                                               AS stock_by_med,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt)     AS audit_rows;

-- ---------------------------------------------------------------------
-- Step 5  Positive follow-up: restock, run again, it succeeds
-- (shows the procedure itself is fine; only the bad input was refused)
-- ---------------------------------------------------------------------
UPDATE medication_inventory SET units_on_hand = @saved_stock WHERE medication_id = @fail_med;
CALL sp_patient_discharge_settlement(@appt);

SELECT a.status, i.invoice_id, i.total_amount, i.insurance_portion, i.client_portion,
       (SELECT COUNT(*) FROM invoice_line il WHERE il.invoice_id = i.invoice_id) AS line_count
FROM appointment a JOIN invoice i ON i.appointment_id = a.appointment_id
WHERE a.appointment_id = @appt;
