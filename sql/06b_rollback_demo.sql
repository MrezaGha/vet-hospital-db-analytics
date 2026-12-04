-- ============================================================================
-- MIS 686: ClinicOps Enterprise Database Solution
-- Script: 06b_rollback_demo.sql
-- Owner: Person C   Verifier: Person B
-- Live rollback proof for the presentation (BR-07, CH-2, "zero orphan rows").
-- Follows the brief's four steps:
--   1. show BEFORE   2. run the multistep operation that fails partway
--   3. show the error   4. show AFTER, identical to BEFORE
-- Run block by block in Workbench / DBeaver and talk through each result.
-- Screenshot steps 1, 3 and 4 for the report.
--
-- Two ways to make it fail on the 3rd line of the discharge:
--   Demo A  B's built-in switch p_inject_failure = TRUE (same as T-08)
--   Demo B  a real business error: the 2nd drug (3rd line) is short of stock
-- ============================================================================
USE clinicops_db;

-- ----------------------------------------------------------------------------
-- Step 0  Set up one surgical patient in RECOVERY with 1 procedure + 2 drugs
--         (uses B's procedures, so this also shows the normal lifecycle)
-- ----------------------------------------------------------------------------
SELECT COUNT(*) INTO @demo_n FROM client WHERE email LIKE 'demo.run%@example.test';
INSERT INTO client (client_type, primary_name, email, phone, address_line, city, postal_code)
VALUES ('INDIVIDUAL', 'Demo Client', CONCAT('demo.run', @demo_n, '@example.test'), '555-0950',
        '2 Demo Way', 'San Diego', '92101');
SET @demo_client = LAST_INSERT_ID();
INSERT INTO individual_client (client_id, drivers_license_no, emergency_contact_name, emergency_contact_phone)
VALUES (@demo_client, CONCAT('DEMO-DL-', @demo_n), 'Demo Contact', '555-0951');
INSERT INTO patient_pet (client_id, name, species, breed, date_of_birth, gender, weight_kg, microchip_number,
                         has_insurance, insurance_provider, insurance_policy_no, insurance_coverage_pct)
VALUES (@demo_client, 'Demo Bella', 'CANINE', 'Golden Retriever', '2019-05-01', 'SPAYED_FEMALE', 27.5,
        CONCAT('DEMO-MC-', @demo_n), TRUE, 'HealthyPaws', CONCAT('DEMO-POL-', @demo_n), 80.00);
SET @demo_pet = LAST_INSERT_ID();

SET @s = DATE('2032-03-01') + INTERVAL 7 * @demo_n DAY + INTERVAL 9 HOUR;
SET @e = @s + INTERVAL 2 HOUR, @appt = NULL;
CALL sp_book_surgical_appointment(@demo_pet, 1, 1, 5, 'ELECTIVE', @s, @e, @appt);
CALL sp_check_in_and_dispatch(@appt, 'CHECKED_IN', NULL, NULL, NULL, NULL, NULL);
CALL sp_check_in_and_dispatch(@appt, 'IN_SURGERY', 5, 1, 4, 2.00, 4);          -- Carprofen x2
INSERT INTO dispensed_medication (procedure_log_id, medication_id, quantity_administered, billed_unit_price,
                                  administered_at, administered_by_staff_id)
SELECT pl.procedure_log_id, 7, 2.00, mi.current_unit_price, NOW(), 5            -- Meloxicam x2
  FROM procedure_log pl JOIN medication_inventory mi ON mi.medication_id = 7
 WHERE pl.appointment_id = @appt;
CALL sp_check_in_and_dispatch(@appt, 'RECOVERY', NULL, NULL, NULL, NULL, NULL);

-- What the discharge will write, in B's processing order
-- (line 1 procedure fee, line 2 Carprofen, line 3 Meloxicam)
SELECT 'procedure' AS line_kind, pl.procedure_log_id AS ref, sc.service_name AS item, 1 AS qty, NULL AS stock
  FROM procedure_log pl JOIN service_catalog sc ON sc.service_id = pl.service_id
 WHERE pl.appointment_id = @appt
UNION ALL
SELECT 'drug', dm.dispense_id, mi.trade_name, dm.quantity_administered, mi.units_on_hand
  FROM dispensed_medication dm
  JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
  JOIN medication_inventory mi ON mi.medication_id = dm.medication_id
 WHERE pl.appointment_id = @appt;

-- ----------------------------------------------------------------------------
-- Snapshot query (used for BEFORE and AFTER)
-- ----------------------------------------------------------------------------
-- Step 1  BEFORE
SELECT 'BEFORE' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

-- ============================================================================
-- Demo A  Step 2 + 3: B's failure switch on the 3rd line.
-- Expected: ERROR 1644 (45000): T-08 injected failure: discharge transaction must roll back.
-- At that moment the invoice header, line 1, line 2 and the Carprofen stock
-- decrement were already written inside the transaction.
-- ============================================================================
CALL sp_patient_discharge_settlement(@appt, 6, TRUE);

-- Step 4  AFTER: every column equals BEFORE
SELECT 'AFTER A' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

-- ============================================================================
-- Demo B  A real business error instead of a switch: Meloxicam (3rd line)
-- has only 1 unit left but the case needs 2 -> BR-05 inside the settlement.
-- Expected: ERROR 1644 (45000): BR-05: Insufficient medication stock; settlement rolled back.
-- ============================================================================
SELECT units_on_hand INTO @saved_stock FROM medication_inventory WHERE medication_id = 7;
UPDATE medication_inventory SET units_on_hand = 1 WHERE medication_id = 7;      -- set up the shortage

SELECT 'BEFORE B' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

CALL sp_patient_discharge_settlement(@appt, 6, FALSE);

SELECT 'AFTER B' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

-- ----------------------------------------------------------------------------
-- Step 5  Restore stock and show the same call succeeds when nothing fails
-- ----------------------------------------------------------------------------
UPDATE medication_inventory SET units_on_hand = @saved_stock WHERE medication_id = 7;
CALL sp_patient_discharge_settlement(@appt, 6, FALSE);

SELECT 'SUCCESS' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;
