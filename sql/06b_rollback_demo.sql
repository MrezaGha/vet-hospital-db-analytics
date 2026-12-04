-- 06b_rollback_demo.sql
-- ClinicOps (MIS 686) - Person C
-- Rollback demo for BR-07: BEFORE snapshot, discharge fails on line 3, AFTER snapshot.
-- Run block by block.
USE clinicops_db;

-- Step 0 Patient in RECOVERY with 1 procedure and 2 drugs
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

SELECT 'procedure' AS line_kind, pl.procedure_log_id AS ref, sc.service_name AS item, 1 AS qty, NULL AS stock
  FROM procedure_log pl JOIN service_catalog sc ON sc.service_id = pl.service_id
 WHERE pl.appointment_id = @appt
UNION ALL
SELECT 'drug', dm.dispense_id, mi.trade_name, dm.quantity_administered, mi.units_on_hand
  FROM dispensed_medication dm
  JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
  JOIN medication_inventory mi ON mi.medication_id = dm.medication_id
 WHERE pl.appointment_id = @appt;

-- Step 1 BEFORE
SELECT 'BEFORE' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

-- Step 2/3 (A) Discharge with failure on line 3
CALL sp_patient_discharge_settlement(@appt, 6, TRUE);

-- Step 4 AFTER
SELECT 'AFTER A' AS moment,
       (SELECT status FROM appointment WHERE appointment_id = @appt)                AS appt_status,
       (SELECT COUNT(*) FROM invoice WHERE appointment_id = @appt)                  AS invoices_for_appt,
       (SELECT COUNT(*) FROM invoice_line_item)                                     AS invoice_lines_total,
       (SELECT CONCAT('Carprofen ', units_on_hand) FROM medication_inventory WHERE medication_id = 4) AS stock_drug_1,
       (SELECT CONCAT('Meloxicam ', units_on_hand) FROM medication_inventory WHERE medication_id = 7) AS stock_drug_2,
       (SELECT outstanding_balance FROM client WHERE client_id = @demo_client)      AS client_balance,
       (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @appt) AS audit_rows;

-- (B) Same with a real error: not enough Meloxicam for line 3
SELECT units_on_hand INTO @saved_stock FROM medication_inventory WHERE medication_id = 7;
UPDATE medication_inventory SET units_on_hand = 1 WHERE medication_id = 7;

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

-- Step 5 Restore stock, discharge succeeds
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
