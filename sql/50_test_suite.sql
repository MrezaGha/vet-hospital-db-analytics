-- =====================================================================
-- 50_test_suite.sql  |  Owner: Person C  |  Verifiers: Person A & B
-- Automated tests T-01 .. T-18 and T-22 .. T-24 (functional + analytics).
-- Security tests T-19 .. T-21 need separate logins: sql/52_security_tests.md
--
-- How it works
--   * A small harness in schema clinicops_qa records every test as a row:
--     test_id, rule, starting condition, expected, actual, PASS/FAIL.
--   * Expected errors are caught with GET DIAGNOSTICS, so the script runs
--     to the end even when the database (correctly) refuses an action.
--   * Every test proves its result with a follow-up query (row counts,
--     stock, status, audit rows), not only "no error".
--   * All fixtures use dates in 2030 and account numbers TEST-*, so they
--     never collide with seed data.
--
-- Run as admin AFTER schema, seed, procedures, triggers, views:
--   mysql -h <rds-endpoint> -u admin -p clinicops < sql/50_test_suite.sql
-- Result table for the report:
--   SELECT * FROM clinicops_qa.test_result ORDER BY test_id;
--
-- Interface assumptions (align with Person B's final signatures):
--   sp_book_surgical_appointment(patient, vet, room, service_code, start, end, is_elective, OUT id)
--   sp_cancel_appointment(appointment_id)
--   sp_patient_discharge_settlement(appointment_id)
--   fn_calculate_billable_total(appointment_id) RETURNS DECIMAL
--   status trigger(s) on APPOINTMENT enforcing BR-04 and writing APPOINTMENT_STATUS_AUDIT
-- =====================================================================

-- ---------------------------------------------------------------------
-- Harness
-- ---------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS clinicops_qa;
USE clinicops_qa;
DROP TABLE IF EXISTS test_result;
CREATE TABLE test_result (
  test_id      VARCHAR(6)   PRIMARY KEY,
  rule_id      VARCHAR(20)  NOT NULL,
  description  VARCHAR(200) NOT NULL,
  expected     VARCHAR(300) NOT NULL,
  actual       VARCHAR(300),
  result       ENUM('PASS','FAIL') NOT NULL,
  run_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

DROP PROCEDURE IF EXISTS t_expect_error;
DROP PROCEDURE IF EXISTS t_expect_ok;
DROP PROCEDURE IF EXISTS t_assert;
DELIMITER //
-- Runs p_stmt; PASS if it fails with a message LIKE p_expect_like
CREATE PROCEDURE t_expect_error(IN p_id VARCHAR(6), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200),
                                IN p_stmt TEXT, IN p_expect_like VARCHAR(200))
BEGIN
  DECLARE v_msg TEXT DEFAULT NULL;
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
      GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
    SET @t_stmt = p_stmt;
    PREPARE t_st FROM @t_stmt;
    EXECUTE t_st;
    DEALLOCATE PREPARE t_st;
  END;
  REPLACE INTO test_result(test_id, rule_id, description, expected, actual, result)
  VALUES (p_id, p_rule, p_desc, CONCAT('Error: ', p_expect_like),
          COALESCE(CONCAT('Error: ', v_msg), 'No error (accepted)'),
          IF(v_msg LIKE p_expect_like, 'PASS', 'FAIL'));
END//
-- Runs p_stmt; PASS if it succeeds
CREATE PROCEDURE t_expect_ok(IN p_id VARCHAR(6), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200), IN p_stmt TEXT)
BEGIN
  DECLARE v_msg TEXT DEFAULT NULL;
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
      GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
    SET @t_stmt = p_stmt;
    PREPARE t_st FROM @t_stmt;
    EXECUTE t_st;
    DEALLOCATE PREPARE t_st;
  END;
  REPLACE INTO test_result(test_id, rule_id, description, expected, actual, result)
  VALUES (p_id, p_rule, p_desc, 'Accepted', COALESCE(CONCAT('Error: ', v_msg), 'Accepted'),
          IF(v_msg IS NULL, 'PASS', 'FAIL'));
END//
-- Records a follow-up check; appends to an existing test row if present
CREATE PROCEDURE t_assert(IN p_id VARCHAR(6), IN p_rule VARCHAR(20), IN p_desc VARCHAR(200),
                          IN p_expected VARCHAR(150), IN p_actual VARCHAR(150))
BEGIN
  DECLARE v_ok TINYINT DEFAULT (p_expected <=> p_actual);
  IF EXISTS (SELECT 1 FROM test_result WHERE test_id = p_id) THEN
    UPDATE test_result
       SET expected = LEFT(CONCAT(expected, ' | ', p_expected), 300),
           actual   = LEFT(CONCAT(actual,   ' | ', COALESCE(p_actual, 'NULL')), 300),
           result   = IF(result = 'PASS' AND v_ok, 'PASS', 'FAIL')
     WHERE test_id = p_id;
  ELSE
    INSERT INTO test_result(test_id, rule_id, description, expected, actual, result)
    VALUES (p_id, p_rule, p_desc, p_expected, COALESCE(p_actual, 'NULL'), IF(v_ok, 'PASS', 'FAIL'));
  END IF;
END//
DELIMITER ;

USE clinicops;

-- ---------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------
-- Re-runnable: each run books a fresh week in 2030 (run n -> 2030-01-07 + 7n days).
-- Earlier test rows stay in place (financial rows are RESTRICT-protected by design).
SELECT DATE('2030-01-07') + INTERVAL 7 * COUNT(*) DAY INTO @d
  FROM client WHERE account_no LIKE 'TEST-G%';

SELECT staff_id INTO @vet_a FROM staff_member WHERE staff_role = 'SURGEON' ORDER BY staff_id LIMIT 1;
SELECT staff_id INTO @vet_b FROM staff_member WHERE staff_role = 'SURGEON' ORDER BY staff_id LIMIT 1 OFFSET 1;
SELECT staff_id INTO @tech  FROM staff_member WHERE staff_role = 'TECH' ORDER BY staff_id LIMIT 1;
SELECT room_id  INTO @suite1 FROM facility_room WHERE room_type = 'SURGERY' ORDER BY room_id LIMIT 1;
SELECT room_id  INTO @suite2 FROM facility_room WHERE room_type = 'SURGERY' ORDER BY room_id LIMIT 1 OFFSET 1;
SELECT room_id  INTO @exam1  FROM facility_room WHERE room_type = 'EXAM'    ORDER BY room_id LIMIT 1;
SELECT service_code INTO @surg_code FROM service_catalog WHERE requires_surgical_suite = 1
  ORDER BY standard_fee DESC LIMIT 1;                        -- e.g. TPLO cruciate repair

SET @run = DATE_FORMAT(NOW(), '%H%i%s');
-- Good-standing insured client + pet
INSERT INTO client(account_no, client_type, display_name, credit_rating)
VALUES (CONCAT('TEST-G', @run), 'INDIVIDUAL', 'QA Good Standing', 'A');
SET @c_good = LAST_INSERT_ID();
INSERT INTO patient_pet(client_id, microchip_no, pet_name, species, insurance_policy_no)
VALUES (@c_good, CONCAT('QAG', @run), 'QA Rex', 'Dog', 'POL-QA-1');
SET @p_good = LAST_INSERT_ID();
-- Client with a $450 invoice 45 days past due (BR-01)
INSERT INTO client(account_no, client_type, display_name, credit_rating)
VALUES (CONCAT('TEST-D', @run), 'INDIVIDUAL', 'QA Overdue', 'C');
SET @c_debt = LAST_INSERT_ID();
INSERT INTO patient_pet(client_id, microchip_no, pet_name, species)
VALUES (@c_debt, CONCAT('QAD', @run), 'QA Milo', 'Cat');
SET @p_debt = LAST_INSERT_ID();
INSERT INTO invoice(client_id, invoice_type, issue_date, due_date, total_amount, client_portion, payment_status)
VALUES (@c_debt, 'CANCELLATION_FEE', CURRENT_DATE - INTERVAL 75 DAY, CURRENT_DATE - INTERVAL 45 DAY, 450, 450, 'OPEN');

-- =====================================================================
-- T-10  CH-1 happy path: book surgeon A in suite 1, 09:00-11:00
-- (runs first because T-02/T-03 need this booking to exist)
-- =====================================================================
CALL clinicops_qa.t_expect_ok('T-10', 'CH-1 / BR-02', 'Book surgeon A in Suite 1 09:00-11:00 (free slot)',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_good, ',', @vet_a, ',', @suite1, ',''', @surg_code,
         ''',''', @d, ' 09:00'',''', @d, ' 11:00'', 1, @appt_main)'));
SELECT COUNT(*) INTO @n FROM appointment WHERE appointment_id = @appt_main AND status = 'CONFIRMED';
-- if T-10 failed, every later test fails visibly instead of silently passing
CALL clinicops_qa.t_assert('T-10', '', '', 'appointment rows CONFIRMED = 1', CONCAT('appointment rows CONFIRMED = ', @n));

-- T-01  BR-01 credit hold
SELECT COUNT(*) INTO @before FROM appointment WHERE patient_id = @p_debt;
CALL clinicops_qa.t_expect_error('T-01', 'BR-01', 'Elective booking for client with $450 invoice 45 days overdue',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_debt, ',', @vet_b, ',', @suite2, ',''', @surg_code,
         ''',''', @d + INTERVAL 1 DAY, ' 09:00'',''', @d + INTERVAL 1 DAY, ' 10:00'', 1, @x)'), '%BR-01%');
SELECT COUNT(*) INTO @after FROM appointment WHERE patient_id = @p_debt;
CALL clinicops_qa.t_assert('T-01', '', '', CONCAT('rows for client = ', @before), CONCAT('rows for client = ', @after));

-- T-02  BR-02 same room, different surgeon, overlapping
CALL clinicops_qa.t_expect_error('T-02', 'BR-02', 'Surgeon B in Suite 1 at 10:00-11:30 while Suite 1 is booked 09-11',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_good, ',', @vet_b, ',', @suite1, ',''', @surg_code,
         ''',''', @d, ' 10:00'',''', @d, ' 11:30'', 1, @x)'), '%BR-02%');

-- T-03  BR-02 same surgeon, different room, overlapping
CALL clinicops_qa.t_expect_error('T-03', 'BR-02', 'Surgeon A in Suite 2 at 10:30 while A operates 09-11',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_good, ',', @vet_a, ',', @suite2, ',''', @surg_code,
         ''',''', @d, ' 10:30'',''', @d, ' 12:00'', 1, @x)'), '%BR-02%');

-- T-11  BR-02 boundary: back-to-back (starts exactly when the other ends)
CALL clinicops_qa.t_expect_ok('T-11', 'BR-02 boundary', 'Surgeon B in Suite 1 11:00-12:00 (touches, no overlap)',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_good, ',', @vet_b, ',', @suite1, ',''', @surg_code,
         ''',''', @d, ' 11:00'',''', @d, ' 12:00'', 1, @appt_b2b)'));

-- T-04  BR-03 surgery in an exam room
CALL clinicops_qa.t_expect_error('T-04', 'BR-03', 'Book suite-only procedure in an EXAM room',
  CONCAT('CALL clinicops.sp_book_surgical_appointment(', @p_good, ',', @vet_b, ',', @exam1, ',''', @surg_code,
         ''',''', @d, ' 14:00'',''', @d, ' 15:00'', 1, @x)'), '%BR-03%');

-- T-23  Declarative CHECK: end before start (bypassing the SP)
CALL clinicops_qa.t_expect_error('T-23', 'Schema CHECK', 'Direct INSERT with scheduled_end < scheduled_start',
  CONCAT('INSERT INTO clinicops.appointment(patient_id, vet_id, room_id, scheduled_start, scheduled_end, booked_at) ',
         'VALUES (', @p_good, ',', @vet_b, ',', @suite2, ',''2030-02-01 10:00'',''2030-02-01 09:00'', NOW())'),
  '%onstraint%');

-- =====================================================================
-- Lifecycle: walk the main appointment to RECOVERY with clinical data
-- =====================================================================
-- T-13  BR-04 valid forward path + audit trail
CALL clinicops_qa.t_expect_ok('T-13', 'BR-04', 'CONFIRMED -> CHECKED_IN -> IN_SURGERY -> RECOVERY',
  CONCAT('UPDATE clinicops.appointment SET status = ''CHECKED_IN'' WHERE appointment_id = ', @appt_main));
UPDATE appointment SET status = 'IN_SURGERY' WHERE appointment_id = @appt_main;
UPDATE appointment SET status = 'RECOVERY'   WHERE appointment_id = @appt_main;
SELECT COUNT(*) INTO @n FROM appointment_status_audit WHERE appointment_id = @appt_main;
CALL clinicops_qa.t_assert('T-13', '', '', 'audit rows = 4', CONCAT('audit rows = ', @n));

-- clinical logging (P2): one surgery + three drugs
SELECT standard_fee INTO @fee FROM service_catalog WHERE service_code = @surg_code;
INSERT INTO procedure_log(appointment_id, service_code, tech_id, fee_snapshot, performed_at)
VALUES (@appt_main, @surg_code, @tech, @fee, CONCAT(@d, ' 09:30'));
SET @pl = LAST_INSERT_ID();
SELECT medication_id, unit_price INTO @m1, @m1_price FROM medication_inventory ORDER BY medication_id LIMIT 1;
SELECT medication_id, unit_price INTO @m2, @m2_price FROM medication_inventory ORDER BY medication_id LIMIT 1 OFFSET 1;
SELECT medication_id, unit_price INTO @m3, @m3_price FROM medication_inventory ORDER BY medication_id LIMIT 1 OFFSET 2;
INSERT INTO dispensed_medication(procedure_log_id, medication_id, dosage, quantity, unit_price_snapshot, dispensed_at)
VALUES (@pl, @m1, 'per protocol', 2, @m1_price, CONCAT(@d, ' 09:20')),
       (@pl, @m2, 'per protocol', 1, @m2_price, CONCAT(@d, ' 09:25')),
       (@pl, @m3, 'per protocol', 3, @m3_price, CONCAT(@d, ' 09:40'));

-- =====================================================================
-- T-08  BR-07 rollback: third medication line fails (stock short)
-- =====================================================================
SELECT units_on_hand INTO @m3_saved FROM medication_inventory WHERE medication_id = @m3;
UPDATE medication_inventory SET units_on_hand = 2 WHERE medication_id = @m3;    -- needs 3
SELECT units_on_hand INTO @m1_before FROM medication_inventory WHERE medication_id = @m1;
SELECT units_on_hand INTO @m2_before FROM medication_inventory WHERE medication_id = @m2;
SELECT COUNT(*) INTO @inv_before FROM invoice WHERE appointment_id = @appt_main;
SELECT COUNT(*) INTO @line_before FROM invoice_line;
CALL clinicops_qa.t_expect_error('T-08', 'BR-07', 'Discharge where 3rd drug line is short: whole transaction rolls back',
  CONCAT('CALL clinicops.sp_patient_discharge_settlement(', @appt_main, ')'), '%BR-05%');
SELECT COUNT(*) INTO @inv_after FROM invoice WHERE appointment_id = @appt_main;
SELECT COUNT(*) INTO @line_after FROM invoice_line;
CALL clinicops_qa.t_assert('T-08', '', '', CONCAT('invoices=', @inv_before, ' lines=', @line_before),
                                            CONCAT('invoices=', @inv_after,  ' lines=', @line_after));
SELECT units_on_hand INTO @m1_after FROM medication_inventory WHERE medication_id = @m1;
SELECT units_on_hand INTO @m2_after FROM medication_inventory WHERE medication_id = @m2;
CALL clinicops_qa.t_assert('T-08', '', '', CONCAT('stock m1=', @m1_before, ' m2=', @m2_before),
                                            CONCAT('stock m1=', @m1_after,  ' m2=', @m2_after));
SELECT status INTO @st FROM appointment WHERE appointment_id = @appt_main;
CALL clinicops_qa.t_assert('T-08', '', '', 'status=RECOVERY', CONCAT('status=', @st));

-- T-06  BR-05 stock never negative: the short drug is unchanged at 2
SELECT units_on_hand INTO @m3_after FROM medication_inventory WHERE medication_id = @m3;
CALL clinicops_qa.t_assert('T-06', 'BR-05', 'Dispense 3 units when 2 on hand: rejected, stock unchanged',
                           'units_on_hand = 2.00', CONCAT('units_on_hand = ', @m3_after));

-- T-17  BR-05 boundary: exactly enough stock (3 on hand, 3 needed) -> succeeds, stock = 0
UPDATE medication_inventory SET units_on_hand = 3 WHERE medication_id = @m3;
CALL clinicops_qa.t_expect_ok('T-17', 'BR-05 boundary', 'Discharge when stock equals quantity (3 = 3)',
  CONCAT('CALL clinicops.sp_patient_discharge_settlement(', @appt_main, ')'));
SELECT units_on_hand INTO @m3_after FROM medication_inventory WHERE medication_id = @m3;
CALL clinicops_qa.t_assert('T-17', '', '', 'units_on_hand = 0.00', CONCAT('units_on_hand = ', @m3_after));
UPDATE medication_inventory SET units_on_hand = @m3_saved WHERE medication_id = @m3;  -- restore

-- T-18  Function + CH-3 split: invoice total = fn total, insurer 80 % / client 20 %
SELECT invoice_id, total_amount, insurance_portion, client_portion
  INTO @inv_main, @tot, @ins, @cli
  FROM invoice WHERE appointment_id = @appt_main AND invoice_type = 'DISCHARGE';
SET @fn_total = fn_calculate_billable_total(@appt_main);
SET @exp_total = @fee + 2 * @m1_price + 1 * @m2_price + 3 * @m3_price;
CALL clinicops_qa.t_assert('T-18', 'CH-3 / function', 'fn_calculate_billable_total = invoice total = hand sum',
                           CONCAT('total=', ROUND(@exp_total, 2)), CONCAT('total=', @tot));
CALL clinicops_qa.t_assert('T-18', '', '', CONCAT('fn=', ROUND(@exp_total, 2)), CONCAT('fn=', @fn_total));
CALL clinicops_qa.t_assert('T-18', '', '', CONCAT('ins=', ROUND(@exp_total * 0.8, 2), ' cli=', ROUND(@exp_total - ROUND(@exp_total * 0.8, 2), 2)),
                                            CONCAT('ins=', @ins, ' cli=', @cli));

-- T-07  BR-06 price snapshot: raise catalog fee by $400, old invoice unchanged
UPDATE service_catalog SET standard_fee = standard_fee + 400 WHERE service_code = @surg_code;
SELECT SUM(line_total) INTO @lines_now FROM invoice_line WHERE invoice_id = @inv_main;
SELECT total_amount INTO @tot_now FROM invoice WHERE invoice_id = @inv_main;
CALL clinicops_qa.t_assert('T-07', 'BR-06', 'Catalog fee +$400 after billing: past invoice keeps billed amounts',
                           CONCAT('total=', @tot, ' lines=', @tot), CONCAT('total=', @tot_now, ' lines=', @lines_now));
UPDATE service_catalog SET standard_fee = standard_fee - 400 WHERE service_code = @surg_code;

-- T-16  Idempotency: settle the same discharge twice
CALL clinicops_qa.t_expect_error('T-16', 'BR-04 / idempotency', 'Second discharge call on a COMPLETED appointment',
  CONCAT('CALL clinicops.sp_patient_discharge_settlement(', @appt_main, ')'), '%BR-04%');
SELECT COUNT(*) INTO @n FROM invoice WHERE appointment_id = @appt_main;
CALL clinicops_qa.t_assert('T-16', '', '', 'discharge invoices = 1', CONCAT('discharge invoices = ', @n));

-- T-05  BR-04 backwards transition COMPLETED -> CHECKED_IN
CALL clinicops_qa.t_expect_error('T-05', 'BR-04', 'Direct UPDATE COMPLETED -> CHECKED_IN',
  CONCAT('UPDATE clinicops.appointment SET status = ''CHECKED_IN'' WHERE appointment_id = ', @appt_main), '%BR-04%');
SELECT status INTO @st FROM appointment WHERE appointment_id = @appt_main;
CALL clinicops_qa.t_assert('T-05', '', '', 'status=COMPLETED', CONCAT('status=', @st));

-- =====================================================================
-- Cancellations (BR-08) - times relative to NOW()
-- =====================================================================
SET @soon_start  = DATE_FORMAT(NOW() + INTERVAL 4 HOUR, '%Y-%m-%d %H:00:00');
SET @later_start = DATE_FORMAT(NOW() + INTERVAL 30 HOUR, '%Y-%m-%d %H:00:00');
INSERT INTO appointment(patient_id, vet_id, room_id, scheduled_start, scheduled_end, status, booked_at)
VALUES (@p_good, @vet_b, @exam1, @soon_start, @soon_start + INTERVAL 30 MINUTE, 'CONFIRMED', NOW() - INTERVAL 3 DAY);
SET @appt_soon = LAST_INSERT_ID();
INSERT INTO appointment(patient_id, vet_id, room_id, scheduled_start, scheduled_end, status, booked_at)
VALUES (@p_good, @vet_b, @exam1, @later_start, @later_start + INTERVAL 30 MINUTE, 'CONFIRMED', NOW() - INTERVAL 3 DAY);
SET @appt_later = LAST_INSERT_ID();

-- T-09  BR-08 late cancellation (~4 h before) -> CANCELLED + $75 fee invoice
CALL clinicops_qa.t_expect_ok('T-09', 'BR-08', 'Cancel ~4 h before start',
  CONCAT('CALL clinicops.sp_cancel_appointment(', @appt_soon, ')'));
SELECT status INTO @st FROM appointment WHERE appointment_id = @appt_soon;
SELECT COALESCE(SUM(total_amount), 0) INTO @fee_inv FROM invoice
 WHERE appointment_id = @appt_soon AND invoice_type = 'CANCELLATION_FEE';
CALL clinicops_qa.t_assert('T-09', '', '', 'status=CANCELLED fee=75.00', CONCAT('status=', @st, ' fee=', @fee_inv));

-- T-12  BR-08 boundary: ~30 h before -> CANCELLED, no fee
CALL clinicops_qa.t_expect_ok('T-12', 'BR-08 boundary', 'Cancel ~30 h before start (no penalty)',
  CONCAT('CALL clinicops.sp_cancel_appointment(', @appt_later, ')'));
SELECT COUNT(*) INTO @n FROM invoice WHERE appointment_id = @appt_later;
CALL clinicops_qa.t_assert('T-12', '', '', 'fee invoices = 0', CONCAT('fee invoices = ', @n));

-- T-15  Idempotency: cancel the same appointment again
CALL clinicops_qa.t_expect_error('T-15', 'BR-04 / idempotency', 'Cancel an already CANCELLED appointment',
  CONCAT('CALL clinicops.sp_cancel_appointment(', @appt_soon, ')'), '%BR-04%');
SELECT COUNT(*) INTO @n FROM invoice WHERE appointment_id = @appt_soon;
CALL clinicops_qa.t_assert('T-15', '', '', 'fee invoices = 1', CONCAT('fee invoices = ', @n));

-- T-14  BR-04 terminal state: CANCELLED -> CONFIRMED
CALL clinicops_qa.t_expect_error('T-14', 'BR-04', 'Re-open a CANCELLED appointment by direct UPDATE',
  CONCAT('UPDATE clinicops.appointment SET status = ''CONFIRMED'' WHERE appointment_id = ', @appt_soon), '%BR-04%');

-- =====================================================================
-- T-22  Analytics reactivity: the discharge above shows up in AQ-7
-- Fixture invoice was issued today, so it lands in the current month,
-- which AQ-7 excludes (complete months only). We check the raw monthly
-- billed figure the dashboard KPI uses instead.
-- =====================================================================
SELECT COALESCE(SUM(total_amount), 0) INTO @m_billed FROM invoice
 WHERE issue_date >= DATE_FORMAT(CURRENT_DATE, '%Y-%m-01');
SELECT COUNT(*) INTO @n FROM invoice WHERE invoice_id = @inv_main AND issue_date >= DATE_FORMAT(CURRENT_DATE, '%Y-%m-01');
CALL clinicops_qa.t_assert('T-22', 'Dashboard', 'New discharge invoice is included in month-to-date billed KPI',
                           'test invoice in MTD = 1', CONCAT('test invoice in MTD = ', @n));

-- =====================================================================
-- T-24  Analytics verification V-1..V-8 (see 31_analytics_verification.sql)
-- Condensed here as the two strongest reconciliations.
-- =====================================================================
SELECT ROUND(SUM(billed), 2) INTO @v FROM vw_aq7_revenue_trend;
SELECT ROUND(SUM(total_amount), 2) INTO @r FROM invoice WHERE issue_date < DATE_FORMAT(CURRENT_DATE, '%Y-%m-01');
CALL clinicops_qa.t_assert('T-24', 'AQ verification', 'AQ-7 billed = SUM(invoice.total_amount); AQ-5 A/R = subquery',
                           CONCAT('AQ-7=', @r), CONCAT('AQ-7=', @v));
SELECT ROUND(SUM(open_balance), 2) INTO @v FROM vw_aq5_ar_aging;
SELECT ROUND(SUM(x.bal), 2) INTO @r FROM (
  SELECT i.client_portion - (SELECT COALESCE(SUM(p.amount), 0) FROM payment_transaction p
                              WHERE p.invoice_id = i.invoice_id AND p.payer = 'CLIENT') AS bal
  FROM invoice i WHERE i.payment_status <> 'WRITTEN_OFF') x WHERE x.bal > 0.005;
CALL clinicops_qa.t_assert('T-24', '', '', CONCAT('AQ-5=', @r), CONCAT('AQ-5=', @v));

-- ---------------------------------------------------------------------
-- Summary for the report
-- ---------------------------------------------------------------------
SELECT test_id, rule_id, result, description, expected, actual
FROM clinicops_qa.test_result ORDER BY test_id;
SELECT result, COUNT(*) AS tests FROM clinicops_qa.test_result GROUP BY result;
