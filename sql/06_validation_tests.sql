-- ============================================================================
-- MIS 686: ClinicOps Enterprise Database Solution
-- Script: 06_validation_tests.sql
-- Owner: Person C (Analytics & QA Lead)   Verifiers: Person A (schema), Person B (routines)
-- Target: MySQL 8.0+ / AWS RDS
-- Run as admin after 01-05:
--   mysql -h <endpoint> -u admin -p < 06_validation_tests.sql
-- Result table for the report:
--   SELECT * FROM clinicops_qa.test_result ORDER BY test_no;
--
-- T-01..T-15 follow business_rule_matrix_completed.xlsx (A + B).
-- T-16..T-25 are extra boundary, idempotency, reconciliation and analytics
-- checks. Security T-26..T-31 need separate logins: 06c_security_tests.sql.
-- Live rollback demo for the presentation: 06b_rollback_demo.sql.
--
-- How it works
--   * Harness in schema clinicops_qa writes one row per test.
--   * Expected errors are caught with GET DIAGNOSTICS, so the script runs to
--     the end even when the database (correctly) refuses an action.
--   * Each test proves its result with a follow-up query (row counts, stock,
--     status, audit rows), not only "an error happened".
--   * Re-runnable: every run creates a fresh QA client (email qa.run<n>@...)
--     and books a fresh week in 2031 (run n -> 2031-01-06 + 7n days).
--     Test rows stay in the database on purpose: audit rows are immutable
--     (BR-15) and financial rows are FK RESTRICT.
--   * Stable seed IDs from 02_seed_data.sql (B): appointment 1 (COMPLETED,
--     invoice 1), pet 3 / client 2 (invoice 3 in collections -> BR-01),
--     medication 1 Propofol with 2 units on hand (BR-05).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Harness. Statements passed to t_expect_* run inside a procedure of
-- clinicops_qa, so they name clinicops_db objects with the schema prefix.
-- ----------------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS clinicops_qa;
USE clinicops_qa;
DROP TABLE IF EXISTS test_result;
CREATE TABLE test_result (
    test_id     VARCHAR(8)   PRIMARY KEY,
    test_no     DECIMAL(5,1) NOT NULL,
    rule_id     VARCHAR(20)  NOT NULL,
    description VARCHAR(200) NOT NULL,
    expected    VARCHAR(400) NOT NULL,
    actual      VARCHAR(400),
    result      ENUM('PASS','FAIL') NOT NULL,
    run_at      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

DROP PROCEDURE IF EXISTS t_expect_error;
DROP PROCEDURE IF EXISTS t_expect_ok;
DROP PROCEDURE IF EXISTS t_assert;
DROP PROCEDURE IF EXISTS t_free_slot;
DELIMITER //
-- Runs p_stmt; PASS if it fails with a message LIKE p_expect_like.
CREATE PROCEDURE t_expect_error(IN p_id VARCHAR(8), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200),
                                IN p_stmt TEXT, IN p_expect_like VARCHAR(200))
BEGIN
    DECLARE v_msg TEXT DEFAULT NULL;
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
            BEGIN
                IF v_msg IS NULL THEN GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT; END IF;
            END;
        SET @t_stmt = p_stmt;
        PREPARE t_st FROM @t_stmt;
        EXECUTE t_st;
        IF v_msg IS NULL THEN DEALLOCATE PREPARE t_st; END IF;
    END;
    REPLACE INTO test_result(test_id, test_no, rule_id, description, expected, actual, result)
    VALUES (p_id, CAST(REPLACE(SUBSTRING(p_id, 3), '-', '.') AS DECIMAL(5,1)), p_rule, p_desc,
            CONCAT('Error like ', p_expect_like),
            COALESCE(CONCAT('Error: ', v_msg), 'No error (accepted)'),
            IF(v_msg LIKE p_expect_like, 'PASS', 'FAIL'));
END//

-- Runs p_stmt; PASS if it succeeds.
CREATE PROCEDURE t_expect_ok(IN p_id VARCHAR(8), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200), IN p_stmt TEXT)
BEGIN
    DECLARE v_msg TEXT DEFAULT NULL;
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
            BEGIN
                IF v_msg IS NULL THEN GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT; END IF;
            END;
        SET @t_stmt = p_stmt;
        PREPARE t_st FROM @t_stmt;
        EXECUTE t_st;
        IF v_msg IS NULL THEN DEALLOCATE PREPARE t_st; END IF;
    END;
    REPLACE INTO test_result(test_id, test_no, rule_id, description, expected, actual, result)
    VALUES (p_id, CAST(REPLACE(SUBSTRING(p_id, 3), '-', '.') AS DECIMAL(5,1)), p_rule, p_desc,
            'Accepted', COALESCE(CONCAT('Error: ', v_msg), 'Accepted'), IF(v_msg IS NULL, 'PASS', 'FAIL'));
END//

-- Follow-up check; appended to the test row if it exists.
CREATE PROCEDURE t_assert(IN p_id VARCHAR(8), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200),
                          IN p_expected VARCHAR(150), IN p_actual VARCHAR(150))
BEGIN
    DECLARE v_ok TINYINT DEFAULT (p_expected <=> p_actual);
    IF EXISTS (SELECT 1 FROM test_result WHERE test_id = p_id) THEN
        UPDATE test_result
           SET expected = LEFT(CONCAT(expected, ' | ', p_expected), 400),
               actual   = LEFT(CONCAT(actual,   ' | ', COALESCE(p_actual, 'NULL')), 400),
               result   = IF(result = 'PASS' AND v_ok, 'PASS', 'FAIL')
         WHERE test_id = p_id;
    ELSE
        INSERT INTO test_result(test_id, test_no, rule_id, description, expected, actual, result)
        VALUES (p_id, CAST(REPLACE(SUBSTRING(p_id, 3), '-', '.') AS DECIMAL(5,1)), p_rule, p_desc,
                p_expected, COALESCE(p_actual, 'NULL'), IF(v_ok, 'PASS', 'FAIL'));
    END IF;
END//

-- First free 1-hour exam slot (vet + exam room) starting p_from_hours..p_to_hours from now.
CREATE PROCEDURE t_free_slot(IN p_from_hours INT, IN p_to_hours INT,
                             OUT o_vet INT, OUT o_room INT, OUT o_start DATETIME)
BEGIN
    DECLARE k INT DEFAULT p_from_hours * 2;
    SET o_vet = NULL;
    WHILE o_vet IS NULL AND k <= p_to_hours * 2 DO
        SET o_start = DATE_FORMAT(NOW(), '%Y-%m-%d %H:00:00') + INTERVAL 30 * k MINUTE;
        SELECT s.staff_id, r.room_id INTO o_vet, o_room
          FROM clinicops_db.staff_member s
          CROSS JOIN clinicops_db.facility_room r
         WHERE s.staff_role = 'VETERINARY_SURGEON' AND s.is_active
           AND r.room_type = 'EXAM_ROOM' AND r.is_operational
           AND NOT EXISTS (SELECT 1 FROM clinicops_db.appointment a
                            WHERE a.status <> 'CANCELLED'
                              AND (a.veterinarian_id = s.staff_id OR a.room_id = r.room_id)
                              AND a.scheduled_start < o_start + INTERVAL 1 HOUR
                              AND a.scheduled_end   > o_start)
         ORDER BY s.staff_id, r.room_id
         LIMIT 1;
        SET k = k + 1;
    END WHILE;
END//
DELIMITER ;

USE clinicops_db;

-- ----------------------------------------------------------------------------
-- Fixtures: fresh insured QA client + pet, one free week in 2031
-- ----------------------------------------------------------------------------
SELECT COUNT(*) INTO @run FROM client WHERE email LIKE 'qa.run%@example.test';
SET @d = DATE('2031-01-06') + INTERVAL 7 * @run DAY;        -- a Monday
SET @d1 = @d + INTERVAL 1 DAY;

INSERT INTO client (client_type, primary_name, email, phone, address_line, city, postal_code)
VALUES ('INDIVIDUAL', 'QA Test Client', CONCAT('qa.run', @run, '@example.test'), '555-0900',
        '1 Test Way', 'San Diego', '92101');
SET @c_qa = LAST_INSERT_ID();
INSERT INTO individual_client (client_id, drivers_license_no, emergency_contact_name, emergency_contact_phone)
VALUES (@c_qa, CONCAT('QA-DL-', @run), 'QA Contact', '555-0901');
INSERT INTO patient_pet (client_id, name, species, breed, date_of_birth, gender, weight_kg, microchip_number,
                         has_insurance, insurance_provider, insurance_policy_no, insurance_coverage_pct)
VALUES (@c_qa, 'QA Rex', 'CANINE', 'Labrador Retriever', '2020-01-01', 'NEUTERED_MALE', 30.0,
        CONCAT('QA-MC-', @run), TRUE, 'HealthyPaws', CONCAT('QA-POL-', @run), 80.00);
SET @p_qa = LAST_INSERT_ID();

SET @svc_surg = 5;        -- Cruciate Repair, requires SURGERY_SUITE
SET @svc_exam = 1;        -- General Wellness Examination
SELECT COALESCE(SUM(billed), 0) INTO @mtd_before
  FROM vw_aq7_revenue_trend WHERE month = DATE_FORMAT(CURRENT_DATE, '%Y-%m');


-- ============================================================================
-- T-12  CH-1 happy path (runs first: T-02, T-03, T-22 need this booking)
-- Vet 1, SURG-1, 09:00-11:00, ELECTIVE, good-standing client -> CONFIRMED
-- ============================================================================
SET @s = @d + INTERVAL 9 HOUR, @e = @d + INTERVAL 11 HOUR, @a12 = NULL;
CALL clinicops_qa.t_expect_ok('T-12', 'CH-1 / BR-02', 'Book free suite for good-standing client',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 1, 1, @svc_surg, ''ELECTIVE'', @s, @e, @a12)');
CALL clinicops_qa.t_assert('T-12', 'CH-1', '', 'status CONFIRMED',
     (SELECT CONCAT('status ', status) FROM appointment WHERE appointment_id = @a12));
CALL clinicops_qa.t_assert('T-12', 'CH-1', '', 'audit rows 1',
     (SELECT CONCAT('audit rows ', COUNT(*)) FROM appointment_status_audit WHERE appointment_id = @a12));

-- ============================================================================
-- T-01  BR-01: elective blocked for client with invoice > 30 days past due;
--       emergency for the same pet is allowed (seed: pet 3, client 2, invoice 3)
-- ============================================================================
SELECT COUNT(*) INTO @n_before FROM appointment WHERE pet_id = 3;
SET @s = @d + INTERVAL 14 HOUR, @e = @d + INTERVAL 16 HOUR, @x = NULL;
CALL clinicops_qa.t_expect_error('T-01', 'BR-01', 'Elective booking for overdue client rejected, emergency allowed',
     'CALL clinicops_db.sp_book_surgical_appointment(3, 2, 2, 5, ''ELECTIVE'', @s, @e, @x)', '%BR-01%');
CALL clinicops_qa.t_assert('T-01', 'BR-01', '', 'elective rows added 0',
     (SELECT CONCAT('elective rows added ', COUNT(*) - @n_before) FROM appointment WHERE pet_id = 3));
SET @x = NULL;
CALL sp_book_surgical_appointment(3, 2, 2, 5, 'EMERGENCY', @s, @e, @x);
CALL clinicops_qa.t_assert('T-01', 'BR-01', '', 'EMERGENCY CONFIRMED',
     (SELECT CONCAT(appointment_type, ' ', status) FROM appointment WHERE appointment_id = @x));

-- ============================================================================
-- T-02  BR-02 room clash: vet 2, SURG-1, 10:00-11:30 overlaps T-12
-- ============================================================================
SET @s = @d + INTERVAL 10 HOUR, @e = @d + INTERVAL 690 MINUTE, @x = NULL;
CALL clinicops_qa.t_expect_error('T-02', 'BR-02', 'Room double booking rejected',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 2, 1, @svc_surg, ''ELECTIVE'', @s, @e, @x)', '%BR-02%');

-- ============================================================================
-- T-03  BR-02 surgeon clash: vet 1, SURG-2, 10:30-12:00 while vet 1 operates in SURG-1
-- ============================================================================
SET @s = @d + INTERVAL 630 MINUTE, @e = @d + INTERVAL 12 HOUR, @x = NULL;
CALL clinicops_qa.t_expect_error('T-03', 'BR-02', 'Surgeon double booking rejected',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 1, 2, @svc_surg, ''ELECTIVE'', @s, @e, @x)', '%BR-02%');

-- ============================================================================
-- T-04  BR-03: surgery service in an EXAM_ROOM
-- ============================================================================
SET @s = @d + INTERVAL 13 HOUR, @e = @d + INTERVAL 14 HOUR, @x = NULL;
CALL clinicops_qa.t_expect_error('T-04', 'BR-03', 'Surgery booked into EXAM_ROOM rejected',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 2, 3, @svc_surg, ''ELECTIVE'', @s, @e, @x)', '%BR-03%');

-- ============================================================================
-- T-05  BR-04: COMPLETED -> CHECKED_IN is illegal (seed appointment 1)
-- ============================================================================
SELECT COUNT(*) INTO @aud_before FROM appointment_status_audit WHERE appointment_id = 1;
CALL clinicops_qa.t_expect_error('T-05', 'BR-04', 'Backward status change rejected',
     'UPDATE clinicops_db.appointment SET status = ''CHECKED_IN'' WHERE appointment_id = 1', '%BR-04%');
CALL clinicops_qa.t_assert('T-05', 'BR-04', '', 'status COMPLETED',
     (SELECT CONCAT('status ', status) FROM appointment WHERE appointment_id = 1));
CALL clinicops_qa.t_assert('T-05', 'BR-04', '', 'audit rows unchanged',
     (SELECT IF(COUNT(*) = @aud_before, 'audit rows unchanged', 'audit rows changed')
        FROM appointment_status_audit WHERE appointment_id = 1));

-- ============================================================================
-- T-06  BR-05: dispense 4 vials of Propofol when 2 are on hand -> whole
--       dispatch rolls back (no procedure_log, status stays CHECKED_IN)
-- ============================================================================
SET @s = @d1 + INTERVAL 11 HOUR, @e = @d1 + INTERVAL 12 HOUR, @f3 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 1, 1, @svc_surg, 'ELECTIVE', @s, @e, @f3);
CALL sp_check_in_and_dispatch(@f3, 'CHECKED_IN', NULL, NULL, NULL, NULL, NULL);
SELECT units_on_hand INTO @stock1 FROM medication_inventory WHERE medication_id = 1;
CALL clinicops_qa.t_expect_error('T-06', 'BR-05', 'Dispense more than on hand rejected and rolled back',
     'CALL clinicops_db.sp_check_in_and_dispatch(@f3, ''IN_SURGERY'', @svc_surg, 1, 1, 4.00, 4)', '%BR-05%');
CALL clinicops_qa.t_assert('T-06', 'BR-05', '', CONCAT('stock ', @stock1),
     (SELECT CONCAT('stock ', units_on_hand) FROM medication_inventory WHERE medication_id = 1));
CALL clinicops_qa.t_assert('T-06', 'BR-05', '', 'procedure rows 0 / CHECKED_IN',
     (SELECT CONCAT('procedure rows ', (SELECT COUNT(*) FROM procedure_log WHERE appointment_id = @f3),
                    ' / ', status) FROM appointment WHERE appointment_id = @f3));

-- ============================================================================
-- T-07  BR-06: raise the catalog fee after billing; invoice 1 must not change
-- ============================================================================
SELECT total_gross_amount INTO @inv1_total FROM invoice WHERE invoice_id = 1;
SELECT SUM(line_total) INTO @inv1_lines FROM invoice_line_item WHERE invoice_id = 1;
SELECT standard_fee INTO @fee5 FROM service_catalog WHERE service_id = 5;
CALL clinicops_qa.t_expect_ok('T-07', 'BR-06', 'Catalog fee change does not alter past invoices',
     'UPDATE clinicops_db.service_catalog SET standard_fee = standard_fee + 400 WHERE service_id = 5');
CALL clinicops_qa.t_assert('T-07', 'BR-06', '', CONCAT('invoice 1 total ', @inv1_total),
     (SELECT CONCAT('invoice 1 total ', total_gross_amount) FROM invoice WHERE invoice_id = 1));
CALL clinicops_qa.t_assert('T-07', 'BR-06', '', CONCAT('invoice 1 lines ', @inv1_lines),
     (SELECT CONCAT('invoice 1 lines ', SUM(line_total)) FROM invoice_line_item WHERE invoice_id = 1));
CALL clinicops_qa.t_assert('T-07', 'BR-06', '', 'procedure snapshot 2400.00',
     (SELECT CONCAT('procedure snapshot ', billed_fee_snapshot) FROM procedure_log WHERE procedure_log_id = 1));
UPDATE service_catalog SET standard_fee = @fee5 WHERE service_id = 5;  -- restore

-- ============================================================================
-- Fixture F1 for T-16, T-19, T-20, T-25: insured pet through the whole lifecycle
-- vet 1, SURG-1, day+1 08:00-10:00; 1 procedure + 3 drug lines
-- ============================================================================
SET @s = @d1 + INTERVAL 8 HOUR, @e = @d1 + INTERVAL 10 HOUR, @f1 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 1, 1, @svc_surg, 'ELECTIVE', @s, @e, @f1);

-- T-16 lifecycle + audit trail (BR-04 forward path)
CALL clinicops_qa.t_expect_ok('T-16', 'BR-04', 'Forward lifecycle accepted and audited',
     'CALL clinicops_db.sp_check_in_and_dispatch(@f1, ''CHECKED_IN'', NULL, NULL, NULL, NULL, NULL)');
CALL sp_check_in_and_dispatch(@f1, 'IN_SURGERY', @svc_surg, 1, 4, 2.00, 4);     -- Carprofen x2
SELECT procedure_log_id INTO @pl1 FROM procedure_log WHERE appointment_id = @f1 LIMIT 1;
INSERT INTO dispensed_medication (procedure_log_id, medication_id, quantity_administered, billed_unit_price,
                                  administered_at, administered_by_staff_id)
SELECT @pl1, medication_id, q, current_unit_price, NOW(), 5
  FROM medication_inventory JOIN (SELECT 7 AS mid, 1.00 AS q UNION ALL SELECT 8, 3.00) x ON x.mid = medication_id;
CALL sp_check_in_and_dispatch(@f1, 'RECOVERY', NULL, NULL, NULL, NULL, NULL);
CALL clinicops_qa.t_assert('T-16', 'BR-04', '', 'status RECOVERY / audit rows 4',
     (SELECT CONCAT('status ', status, ' / audit rows ',
                    (SELECT COUNT(*) FROM appointment_status_audit WHERE appointment_id = @f1))
        FROM appointment WHERE appointment_id = @f1));

-- T-19 discharge happy path: invoice = fn_calculate_billable_total = hand sum; 80/20 split; stock drops
SELECT ROUND(SUM(fee), 2) INTO @hand_total FROM (
    SELECT billed_fee_snapshot AS fee FROM procedure_log WHERE appointment_id = @f1
    UNION ALL
    SELECT dm.quantity_administered * dm.billed_unit_price FROM dispensed_medication dm
      JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id WHERE pl.appointment_id = @f1) t;
SELECT units_on_hand INTO @s4 FROM medication_inventory WHERE medication_id = 4;
SELECT units_on_hand INTO @s7 FROM medication_inventory WHERE medication_id = 7;
SELECT units_on_hand INTO @s8 FROM medication_inventory WHERE medication_id = 8;
CALL clinicops_qa.t_expect_ok('T-19', 'CH-3 / BR-10', 'Discharge: invoice, function and 80/20 split agree',
     'CALL clinicops_db.sp_patient_discharge_settlement(@f1, 6, FALSE)');
CALL clinicops_qa.t_assert('T-19', 'BR-10', '', CONCAT('total ', @hand_total, ' = fn ', @hand_total),
     (SELECT CONCAT('total ', total_gross_amount, ' = fn ', fn_calculate_billable_total(@f1))
        FROM invoice WHERE appointment_id = @f1 AND invoice_type = 'TREATMENT'));
CALL clinicops_qa.t_assert('T-19', 'BR-10', '',
     CONCAT('split ', ROUND(@hand_total * 0.8, 2), ' / ', ROUND(@hand_total - ROUND(@hand_total * 0.8, 2), 2)),
     (SELECT CONCAT('split ', insurance_claim_amount, ' / ', client_copay_amount)
        FROM invoice WHERE appointment_id = @f1 AND invoice_type = 'TREATMENT'));
CALL clinicops_qa.t_assert('T-19', 'BR-07', '', 'COMPLETED / stock -2 -1 -3',
     (SELECT CONCAT(a.status, ' / stock ',
                    (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 4) - @s4, ' ',
                    (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 7) - @s7, ' ',
                    (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 8) - @s8)
        FROM appointment a WHERE a.appointment_id = @f1));

-- T-25 dashboard reactivity: month-to-date billed in AQ-7 grows by the new invoice
CALL clinicops_qa.t_assert('T-25', 'Dashboard', 'New discharge invoice appears in month-to-date revenue (AQ-7)',
     CONCAT('MTD +', @hand_total),
     (SELECT CONCAT('MTD +', ROUND(billed - @mtd_before, 2)) FROM vw_aq7_revenue_trend
       WHERE month = DATE_FORMAT(CURRENT_DATE, '%Y-%m')));

-- T-20 idempotency: second discharge rejected, still exactly one invoice
CALL clinicops_qa.t_expect_error('T-20', 'BR-07', 'Second discharge of the same case rejected',
     'CALL clinicops_db.sp_patient_discharge_settlement(@f1, 6, FALSE)', '%BR-07%');
CALL clinicops_qa.t_assert('T-20', 'BR-07', '', 'treatment invoices 1',
     (SELECT CONCAT('treatment invoices ', COUNT(*)) FROM invoice
       WHERE appointment_id = @f1 AND invoice_type = 'TREATMENT'));

-- ============================================================================
-- T-08  BR-07: inject a failure on the 3rd invoice line -> full rollback
-- Fixture F2: vet 2, SURG-2, day+1 08:00-10:00; 1 procedure + 2 drug lines
-- ============================================================================
SET @s = @d1 + INTERVAL 8 HOUR, @e = @d1 + INTERVAL 10 HOUR, @f2 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 2, 2, @svc_surg, 'ELECTIVE', @s, @e, @f2);
CALL sp_check_in_and_dispatch(@f2, 'CHECKED_IN', NULL, NULL, NULL, NULL, NULL);
CALL sp_check_in_and_dispatch(@f2, 'IN_SURGERY', @svc_surg, 2, 4, 1.00, 5);
SELECT procedure_log_id INTO @pl2 FROM procedure_log WHERE appointment_id = @f2 LIMIT 1;
INSERT INTO dispensed_medication (procedure_log_id, medication_id, quantity_administered, billed_unit_price,
                                  administered_at, administered_by_staff_id)
SELECT @pl2, 7, 1.00, current_unit_price, NOW(), 5 FROM medication_inventory WHERE medication_id = 7;
CALL sp_check_in_and_dispatch(@f2, 'RECOVERY', NULL, NULL, NULL, NULL, NULL);

SELECT COUNT(*) INTO @inv_n FROM invoice;
SELECT COUNT(*) INTO @line_n FROM invoice_line_item;
SELECT units_on_hand INTO @s4 FROM medication_inventory WHERE medication_id = 4;
SELECT outstanding_balance INTO @bal FROM client WHERE client_id = @c_qa;
CALL clinicops_qa.t_expect_error('T-08', 'BR-07', 'Failure on 3rd line rolls back the whole settlement',
     'CALL clinicops_db.sp_patient_discharge_settlement(@f2, 6, TRUE)', '%T-08 injected failure%');
CALL clinicops_qa.t_assert('T-08', 'BR-07', '', 'invoices +0 / lines +0',
     CONCAT('invoices +', (SELECT COUNT(*) FROM invoice) - @inv_n,
            ' / lines +', (SELECT COUNT(*) FROM invoice_line_item) - @line_n));
CALL clinicops_qa.t_assert('T-08', 'BR-07', '', 'stock change 0 / balance change 0.00 / RECOVERY',
     CONCAT('stock change ', (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 4) - @s4,
            ' / balance change ', CAST((SELECT outstanding_balance FROM client WHERE client_id = @c_qa) - @bal AS DECIMAL(10,2)),
            ' / ', (SELECT status FROM appointment WHERE appointment_id = @f2)));

-- ============================================================================
-- T-09  BR-08: cancel a booking that starts in about 4 hours -> $75 penalty
-- T-18  cancel the same booking again -> rejected, still one penalty invoice
-- ============================================================================
CALL clinicops_qa.t_free_slot(3, 20, @v9, @r9, @s9);
SET @e9 = @s9 + INTERVAL 1 HOUR, @a9 = NULL;
CALL sp_book_surgical_appointment(@p_qa, @v9, @r9, @svc_exam, 'ELECTIVE', @s9, @e9, @a9);
CALL clinicops_qa.t_expect_ok('T-09', 'BR-08', 'Late cancellation (<24 h) creates $75 penalty invoice',
     'CALL clinicops_db.sp_cancel_appointment(@a9, ''QA late cancel'')');
CALL clinicops_qa.t_assert('T-09', 'BR-08', '', 'CANCELLED / penalty 75.00',
     (SELECT CONCAT(a.status, ' / penalty ', COALESCE(i.total_gross_amount, 'none'))
        FROM appointment a
        LEFT JOIN invoice i ON i.appointment_id = a.appointment_id AND i.invoice_type = 'CANCELLATION_PENALTY'
       WHERE a.appointment_id = @a9));
CALL clinicops_qa.t_assert('T-09', 'BR-08', '', 'hours before start < 24',
     IF(TIMESTAMPDIFF(HOUR, NOW(), @s9) < 24, 'hours before start < 24', 'slot too far'));

CALL clinicops_qa.t_expect_error('T-18', 'BR-08', 'Cancelling an already cancelled booking rejected',
     'CALL clinicops_db.sp_cancel_appointment(@a9, ''QA second cancel'')', '%BR-08%');
CALL clinicops_qa.t_assert('T-18', 'BR-08', '', 'penalty invoices 1',
     (SELECT CONCAT('penalty invoices ', COUNT(*)) FROM invoice
       WHERE appointment_id = @a9 AND invoice_type = 'CANCELLATION_PENALTY'));

-- ============================================================================
-- T-10  BR-09: reversed start/end
--   (a) direct INSERT bypassing the SP -> CHECK chk_scheduled_window
--   (b) through the booking SP -> BR-09 message
-- ============================================================================
SET @s = @d + INTERVAL 2 DAY + INTERVAL 10 HOUR, @e = @d + INTERVAL 2 DAY + INTERVAL 9 HOUR, @x = NULL;
CALL clinicops_qa.t_expect_error('T-10', 'BR-09', 'End before start rejected by CHECK constraint',
     'INSERT INTO clinicops_db.appointment (pet_id, veterinarian_id, room_id, planned_service_id, appointment_type, scheduled_start, scheduled_end, status) VALUES (@p_qa, 1, 3, 1, ''ELECTIVE'', @s, @e, ''CONFIRMED'')',
     '%chk_scheduled_window%');
CALL clinicops_qa.t_expect_error('T-10-1', 'BR-09', 'End before start rejected by booking SP',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 1, 3, 1, ''ELECTIVE'', @s, @e, @x)', '%BR-09%');

-- ============================================================================
-- T-11  BR-10: financial reconciliation over ALL invoices
--   a) gross = insurance + copay      b) TREATMENT gross = sum of line_total
--   c) paid_amount = sum of payments  d) invoice client = owner of the pet
-- ============================================================================
CALL clinicops_qa.t_assert('T-11', 'BR-10', 'Invoices reconcile: split, lines, payments, client',
     'split mismatches 0',
     (SELECT CONCAT('split mismatches ', COUNT(*)) FROM invoice
       WHERE status <> 'VOID' AND ABS(total_gross_amount - insurance_claim_amount - client_copay_amount) > 0.005));
CALL clinicops_qa.t_assert('T-11', 'BR-10', '', 'line mismatches 0',
     (SELECT CONCAT('line mismatches ', COUNT(*)) FROM invoice i
       WHERE i.status <> 'VOID'
         AND ABS(i.total_gross_amount - (SELECT COALESCE(SUM(line_total), 0) FROM invoice_line_item l
                                          WHERE l.invoice_id = i.invoice_id)) > 0.005));
CALL clinicops_qa.t_assert('T-11', 'BR-10', '', 'payment mismatches 0',
     (SELECT CONCAT('payment mismatches ', COUNT(*),
                    IF(COUNT(*) > 0, CONCAT(' (invoice ', GROUP_CONCAT(invoice_id ORDER BY invoice_id), ')'), ''))
        FROM invoice i
       WHERE ABS(i.paid_amount - (SELECT COALESCE(SUM(amount_paid), 0) FROM payment_transaction p
                                   WHERE p.invoice_id = i.invoice_id)) > 0.005));
CALL clinicops_qa.t_assert('T-11', 'BR-10', '', 'client mismatches 0',
     (SELECT CONCAT('client mismatches ', COUNT(*),
                    IF(COUNT(*) > 0, CONCAT(' (invoice ', GROUP_CONCAT(i.invoice_id ORDER BY i.invoice_id), ')'), ''))
        FROM invoice i JOIN appointment a ON a.appointment_id = i.appointment_id
        JOIN patient_pet pp ON pp.pet_id = a.pet_id
       WHERE i.client_id <> pp.client_id));

-- ============================================================================
-- T-13  BR-13: receptionist as performing staff -> rejected, nothing written
-- T-14  BR-14: receptionist administers a drug -> rejected, no stock change
-- Fixture F4: vet 2, SURG-2, day+1 11:00-12:00, CHECKED_IN
-- ============================================================================
SET @s = @d1 + INTERVAL 11 HOUR, @e = @d1 + INTERVAL 12 HOUR, @f4 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 2, 2, @svc_surg, 'ELECTIVE', @s, @e, @f4);
CALL sp_check_in_and_dispatch(@f4, 'CHECKED_IN', NULL, NULL, NULL, NULL, NULL);
CALL clinicops_qa.t_expect_error('T-13', 'BR-13', 'Non-clinical staff cannot perform a procedure',
     'CALL clinicops_db.sp_check_in_and_dispatch(@f4, ''IN_SURGERY'', @svc_surg, 6, NULL, NULL, NULL)',
     '%performing staff must be active clinical staff%');
CALL clinicops_qa.t_assert('T-13', 'BR-13', '', 'procedure rows 0 / CHECKED_IN',
     (SELECT CONCAT('procedure rows ', (SELECT COUNT(*) FROM procedure_log WHERE appointment_id = @f4),
                    ' / ', status) FROM appointment WHERE appointment_id = @f4));

SELECT units_on_hand INTO @s4 FROM medication_inventory WHERE medication_id = 4;
CALL clinicops_qa.t_expect_error('T-14', 'BR-14', 'Receptionist cannot administer medication',
     'CALL clinicops_db.sp_check_in_and_dispatch(@f4, ''IN_SURGERY'', @svc_surg, 2, 4, 1.00, 6)', '%BR-14%');
CALL clinicops_qa.t_assert('T-14', 'BR-14', '', 'stock change 0 / procedure rows 0 / CHECKED_IN',
     (SELECT CONCAT('stock change ', (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 4) - @s4,
                    ' / procedure rows ', (SELECT COUNT(*) FROM procedure_log WHERE appointment_id = @f4),
                    ' / ', status) FROM appointment WHERE appointment_id = @f4));

-- ============================================================================
-- T-15  BR-15: audit rows cannot be edited or deleted
-- ============================================================================
SELECT audit_id, new_status INTO @aud_id, @aud_status
  FROM appointment_status_audit WHERE appointment_id = @a12 ORDER BY audit_id LIMIT 1;
CALL clinicops_qa.t_expect_error('T-15', 'BR-15', 'Audit row UPDATE and DELETE rejected',
     'UPDATE clinicops_db.appointment_status_audit SET new_status = ''COMPLETED'' WHERE audit_id = @aud_id', '%BR-15%');
CALL clinicops_qa.t_expect_error('T-15-1', 'BR-15', 'Audit row DELETE rejected',
     'DELETE FROM clinicops_db.appointment_status_audit WHERE audit_id = @aud_id', '%BR-15%');
CALL clinicops_qa.t_assert('T-15', 'BR-15', '', CONCAT('row unchanged ', @aud_status),
     (SELECT CONCAT('row unchanged ', new_status) FROM appointment_status_audit WHERE audit_id = @aud_id));

-- ============================================================================
-- T-17  BR-04: CANCELLED is terminal (cancelled > 24 h ahead, so no fee)
-- T-21  BR-08 boundary: cancel about 30 h ahead -> no penalty invoice
-- ============================================================================
SET @s = @d1 + INTERVAL 13 HOUR, @e = @d1 + INTERVAL 14 HOUR, @f7 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 2, 2, @svc_surg, 'ELECTIVE', @s, @e, @f7);
CALL sp_cancel_appointment(@f7, 'QA early cancel');
CALL clinicops_qa.t_expect_error('T-17', 'BR-04', 'CANCELLED -> CONFIRMED rejected (terminal state)',
     'UPDATE clinicops_db.appointment SET status = ''CONFIRMED'' WHERE appointment_id = @f7', '%BR-04%');

CALL clinicops_qa.t_free_slot(30, 40, @v21, @r21, @s21);
SET @e21 = @s21 + INTERVAL 1 HOUR, @a21 = NULL;
CALL sp_book_surgical_appointment(@p_qa, @v21, @r21, @svc_exam, 'ELECTIVE', @s21, @e21, @a21);
CALL clinicops_qa.t_expect_ok('T-21', 'BR-08', 'Cancellation >= 24 h ahead: no penalty',
     'CALL clinicops_db.sp_cancel_appointment(@a21, ''QA early cancel'')');
CALL clinicops_qa.t_assert('T-21', 'BR-08', '', 'CANCELLED / penalty invoices 0',
     (SELECT CONCAT(status, ' / penalty invoices ',
                    (SELECT COUNT(*) FROM invoice WHERE appointment_id = @a21 AND invoice_type = 'CANCELLATION_PENALTY'))
        FROM appointment WHERE appointment_id = @a21));

-- ============================================================================
-- T-22  BR-02 boundary: 11:00-12:00 right after T-12 (09:00-11:00) is allowed
-- ============================================================================
SET @s = @d + INTERVAL 11 HOUR, @e = @d + INTERVAL 12 HOUR, @x = NULL;
CALL clinicops_qa.t_expect_ok('T-22', 'BR-02', 'Back-to-back booking (touching, not overlapping) accepted',
     'CALL clinicops_db.sp_book_surgical_appointment(@p_qa, 1, 1, @svc_surg, ''ELECTIVE'', @s, @e, @x)');

-- ============================================================================
-- T-23  BR-05 boundary: stock exactly equals the quantity -> accepted, stock 0
-- Fixture F6: vet 1, SURG-1, day+1 13:00-14:00, 3 mL Dextrose (med 8).
-- Stock of med 8 is set to 3 for the test and restored afterwards.
-- ============================================================================
SET @s = @d1 + INTERVAL 13 HOUR, @e = @d1 + INTERVAL 14 HOUR, @f6 = NULL;
CALL sp_book_surgical_appointment(@p_qa, 1, 1, @svc_surg, 'ELECTIVE', @s, @e, @f6);
CALL sp_check_in_and_dispatch(@f6, 'CHECKED_IN', NULL, NULL, NULL, NULL, NULL);
CALL sp_check_in_and_dispatch(@f6, 'IN_SURGERY', @svc_surg, 1, 8, 3.00, 4);
CALL sp_check_in_and_dispatch(@f6, 'RECOVERY', NULL, NULL, NULL, NULL, NULL);
SELECT units_on_hand INTO @s8_orig FROM medication_inventory WHERE medication_id = 8;
UPDATE medication_inventory SET units_on_hand = 3 WHERE medication_id = 8;
CALL clinicops_qa.t_expect_ok('T-23', 'BR-05', 'Dispense exactly the units on hand (3 of 3) accepted',
     'CALL clinicops_db.sp_patient_discharge_settlement(@f6, 6, FALSE)');
CALL clinicops_qa.t_assert('T-23', 'BR-05', '', 'stock 0 / COMPLETED',
     (SELECT CONCAT('stock ', (SELECT units_on_hand FROM medication_inventory WHERE medication_id = 8),
                    ' / ', status) FROM appointment WHERE appointment_id = @f6));
UPDATE medication_inventory SET units_on_hand = @s8_orig WHERE medication_id = 8;   -- restore fixture

-- ============================================================================
-- T-24  Analytics verification: each view checked against an independent
--       query written a different way (no CTEs, no shared logic)
-- ============================================================================
-- V-1 AQ-1: booked hours of SURG-1 last month
CALL clinicops_qa.t_assert('T-24', 'AQ-1..AQ-8', 'Analytics views match independent recomputation',
     CONCAT('V1 ', (SELECT ROUND(COALESCE(SUM(TIMESTAMPDIFF(MINUTE, scheduled_start, scheduled_end)), 0) / 60, 1)
                      FROM appointment WHERE room_id = 1 AND status <> 'CANCELLED'
                       AND scheduled_start >= DATE_FORMAT(CURRENT_DATE - INTERVAL 1 MONTH, '%Y-%m-01')
                       AND scheduled_start <  DATE_FORMAT(CURRENT_DATE, '%Y-%m-01'))),
     CONCAT('V1 ', (SELECT booked_hours FROM vw_aq1_room_utilization
                     WHERE room_number = 'SURG-1' AND month = DATE_FORMAT(CURRENT_DATE - INTERVAL 1 MONTH, '%Y-%m'))));
-- V-2 AQ-2: total surgeon revenue
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V2 ', (SELECT ROUND(SUM(i.total_gross_amount), 2) FROM invoice i, appointment a
                     WHERE i.appointment_id = a.appointment_id AND i.invoice_type = 'TREATMENT'
                       AND i.status <> 'VOID' AND a.status = 'COMPLETED' AND a.scheduled_start < CURRENT_DATE)),
     CONCAT('V2 ', (SELECT ROUND(SUM(revenue), 2) FROM vw_aq2_surgeon_revenue)));
-- V-3 AQ-3: total unbilled drug value
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V3 ', (SELECT ROUND(SUM(dm.quantity_administered * dm.billed_unit_price), 2)
                      FROM dispensed_medication dm, procedure_log pl, invoice i
                     WHERE pl.procedure_log_id = dm.procedure_log_id AND i.appointment_id = pl.appointment_id
                       AND i.invoice_type = 'TREATMENT' AND i.status <> 'VOID'
                       AND dm.dispense_id NOT IN (SELECT reference_id FROM invoice_line_item
                                                   WHERE item_type = 'MEDICATION_CHARGE' AND invoice_id = i.invoice_id
                                                     AND reference_id IS NOT NULL))),
     CONCAT('V3 ', (SELECT ROUND(SUM(value_unbilled), 2) FROM vw_aq3_unbilled_medication)));
-- V-4 AQ-4: number of past elective bookings and cancellations
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V4 ', (SELECT CONCAT(COUNT(*), '/', SUM(status = 'CANCELLED')) FROM appointment
                     WHERE appointment_type = 'ELECTIVE' AND scheduled_start < CURRENT_DATE)),
     CONCAT('V4 ', (SELECT CONCAT(SUM(bookings), '/', SUM(cancellations)) FROM vw_aq4_cancellation_cohorts)));
-- V-5 AQ-5: total open A/R
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V5 ', (SELECT ROUND(SUM(open_amt), 2) FROM (
                     SELECT i.total_gross_amount - (SELECT COALESCE(SUM(p.amount_paid), 0) FROM payment_transaction p
                                                     WHERE p.invoice_id = i.invoice_id) AS open_amt
                       FROM invoice i WHERE i.status <> 'VOID') t WHERE open_amt > 0.005)),
     CONCAT('V5 ', (SELECT ROUND(SUM(open_balance), 2) FROM vw_aq5_ar_aging)));
-- V-6 AQ-6: every drug listed once
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V6 ', (SELECT COUNT(*) FROM medication_inventory)),
     CONCAT('V6 ', (SELECT COUNT(DISTINCT trade_name) FROM vw_aq6_stock_cover)));
-- V-7 AQ-7: billed and collected totals
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V7 ', (SELECT ROUND(SUM(total_gross_amount), 2) FROM invoice WHERE status <> 'VOID'), '/',
                   (SELECT ROUND(SUM(amount_paid), 2) FROM payment_transaction)),
     CONCAT('V7 ', (SELECT ROUND(SUM(billed), 2) FROM vw_aq7_revenue_trend), '/',
                   (SELECT ROUND(SUM(collected), 2) FROM vw_aq7_revenue_trend)));
-- V-8 AQ-8: turnovers = past suite cases minus number of (suite, day) groups
CALL clinicops_qa.t_assert('T-24', '', '',
     CONCAT('V8 ', (SELECT COUNT(*) - COUNT(DISTINCT a.room_id, DATE(a.scheduled_start))
                      FROM appointment a JOIN facility_room r ON r.room_id = a.room_id
                     WHERE r.room_type = 'SURGERY_SUITE' AND a.status <> 'CANCELLED'
                       AND a.scheduled_start < CURRENT_DATE)),
     CONCAT('V8 ', (SELECT COALESCE(SUM(turnovers), 0) FROM vw_aq8_suite_turnaround)));

-- ----------------------------------------------------------------------------
-- Results
-- ----------------------------------------------------------------------------
SELECT test_id, rule_id, description, expected, actual, result
FROM clinicops_qa.test_result
ORDER BY test_no, test_id;

SELECT result, COUNT(*) AS tests FROM clinicops_qa.test_result GROUP BY result;
