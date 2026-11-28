-- =====================================================================
-- TEST DOUBLES for Person B's objects - LOCAL TESTING ONLY (Person C)
-- ---------------------------------------------------------------------
-- Person B owns the real procedures, function and triggers. These
-- minimal versions use the names from the proposal so the test suite
-- (sql/50_test_suite.sql) and rollback demo (sql/51_rollback_demo.sql)
-- can be executed now. When B's versions are ready, drop this file and
-- align the CALL signatures in 50/51 with B's (see docs/test_plan.md,
-- "Interface assumptions"). B may reuse anything here if useful.
-- =====================================================================
USE clinicops;
DROP TRIGGER   IF EXISTS trg_appointment_insert_audit;
DROP TRIGGER   IF EXISTS trg_appointment_status_guard;
DROP TRIGGER   IF EXISTS trg_appointment_status_audit;
DROP FUNCTION  IF EXISTS fn_calculate_billable_total;
DROP PROCEDURE IF EXISTS sp_book_surgical_appointment;
DROP PROCEDURE IF EXISTS sp_cancel_appointment;
DROP PROCEDURE IF EXISTS sp_patient_discharge_settlement;

DELIMITER //

-- BR-04 guard: only forward transitions in the lifecycle
CREATE TRIGGER trg_appointment_status_guard
BEFORE UPDATE ON appointment FOR EACH ROW
BEGIN
  IF NEW.status <> OLD.status AND NOT (
       (OLD.status = 'CONFIRMED'  AND NEW.status IN ('CHECKED_IN', 'CANCELLED')) OR
       (OLD.status = 'CHECKED_IN' AND NEW.status IN ('IN_SURGERY', 'COMPLETED')) OR
       (OLD.status = 'IN_SURGERY' AND NEW.status = 'RECOVERY') OR
       (OLD.status = 'RECOVERY'   AND NEW.status = 'COMPLETED')) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'BR-04: illegal appointment status transition';
  END IF;
END//

CREATE TRIGGER trg_appointment_status_audit
AFTER UPDATE ON appointment FOR EACH ROW
BEGIN
  IF NEW.status <> OLD.status THEN
    INSERT INTO appointment_status_audit(appointment_id, old_status, new_status, changed_at, changed_by)
    VALUES (NEW.appointment_id, OLD.status, NEW.status, NOW(), CURRENT_USER());
  END IF;
END//

CREATE TRIGGER trg_appointment_insert_audit
AFTER INSERT ON appointment FOR EACH ROW
BEGIN
  INSERT INTO appointment_status_audit(appointment_id, old_status, new_status, changed_at, changed_by)
  VALUES (NEW.appointment_id, NULL, NEW.status, NOW(), CURRENT_USER());
END//

-- Billable total from snapshots only (BR-06): services + medication
CREATE FUNCTION fn_calculate_billable_total(p_appointment_id INT)
RETURNS DECIMAL(10,2) READS SQL DATA
BEGIN
  DECLARE v_services DECIMAL(10,2);
  DECLARE v_meds     DECIMAL(10,2);
  SELECT COALESCE(SUM(fee_snapshot), 0) INTO v_services
    FROM procedure_log WHERE appointment_id = p_appointment_id;
  SELECT COALESCE(SUM(dm.quantity * dm.unit_price_snapshot), 0) INTO v_meds
    FROM dispensed_medication dm
    JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
   WHERE pl.appointment_id = p_appointment_id;
  RETURN v_services + v_meds;
END//

-- P1 booking: BR-01, BR-02, BR-03
CREATE PROCEDURE sp_book_surgical_appointment(
  IN p_patient_id INT, IN p_vet_id INT, IN p_room_id INT, IN p_service_code VARCHAR(12),
  IN p_start DATETIME, IN p_end DATETIME, IN p_is_elective TINYINT, OUT p_appointment_id INT)
BEGIN
  DECLARE v_client INT;
  DECLARE v_needs_suite TINYINT;
  DECLARE v_room_type VARCHAR(10);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

  START TRANSACTION;
  SELECT client_id INTO v_client FROM patient_pet WHERE patient_id = p_patient_id;
  SELECT requires_surgical_suite INTO v_needs_suite FROM service_catalog WHERE service_code = p_service_code;
  SELECT room_type INTO v_room_type FROM facility_room WHERE room_id = p_room_id FOR UPDATE;

  IF p_is_elective = 1 AND EXISTS (
       SELECT 1 FROM invoice i
        WHERE i.client_id = v_client AND i.payment_status IN ('OPEN', 'PARTIAL')
          AND i.due_date < CURRENT_DATE - INTERVAL 30 DAY) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-01: client has an invoice more than 30 days past due';
  END IF;
  IF v_needs_suite = 1 AND v_room_type <> 'SURGERY' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-03: procedure requires a surgical suite';
  END IF;
  IF EXISTS (SELECT 1 FROM appointment
              WHERE status <> 'CANCELLED'
                AND (room_id = p_room_id OR vet_id = p_vet_id)
                AND scheduled_start <  p_end
                AND scheduled_start >  p_start - INTERVAL 1 DAY
                AND scheduled_end   >  p_start
              FOR UPDATE) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-02: surgeon or room already booked in this interval';
  END IF;

  INSERT INTO appointment(patient_id, vet_id, room_id, scheduled_start, scheduled_end, is_elective, status, booked_at)
  VALUES (p_patient_id, p_vet_id, p_room_id, p_start, p_end, p_is_elective, 'CONFIRMED', NOW());
  SET p_appointment_id = LAST_INSERT_ID();
  COMMIT;
END//

-- BR-08 cancellation with late fee
CREATE PROCEDURE sp_cancel_appointment(IN p_appointment_id INT)
BEGIN
  DECLARE v_status VARCHAR(20);
  DECLARE v_start DATETIME;
  DECLARE v_client INT;
  DECLARE v_inv INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

  START TRANSACTION;
  SELECT a.status, a.scheduled_start, p.client_id INTO v_status, v_start, v_client
    FROM appointment a JOIN patient_pet p ON p.patient_id = a.patient_id
   WHERE a.appointment_id = p_appointment_id FOR UPDATE;
  IF v_status IS NULL OR v_status <> 'CONFIRMED' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-04: only CONFIRMED appointments can be cancelled';
  END IF;
  UPDATE appointment SET status = 'CANCELLED', cancelled_at = NOW() WHERE appointment_id = p_appointment_id;
  IF TIMESTAMPDIFF(MINUTE, NOW(), v_start) < 24 * 60 THEN
    INSERT INTO invoice(appointment_id, client_id, invoice_type, issue_date, due_date,
                        total_amount, insurance_portion, client_portion)
    VALUES (p_appointment_id, v_client, 'CANCELLATION_FEE', CURRENT_DATE, CURRENT_DATE + INTERVAL 30 DAY, 75, 0, 75);
    SET v_inv = LAST_INSERT_ID();
    INSERT INTO invoice_line(invoice_id, line_type, description, quantity, rate_snapshot, line_total)
    VALUES (v_inv, 'PENALTY', 'Late cancellation (<24h) BR-08', 1, 75, 75);
  END IF;
  COMMIT;
END//

-- P3 discharge: BR-05, BR-06, BR-07 in one atomic transaction
CREATE PROCEDURE sp_patient_discharge_settlement(IN p_appointment_id INT)
BEGIN
  DECLARE v_status VARCHAR(20);
  DECLARE v_client INT;
  DECLARE v_policy VARCHAR(30);
  DECLARE v_inv INT;
  DECLARE v_total DECIMAL(10,2);
  DECLARE v_done INT DEFAULT 0;
  DECLARE v_dm INT;
  DECLARE v_med INT;
  DECLARE v_qty DECIMAL(10,2);
  DECLARE v_price DECIMAL(10,2);
  DECLARE v_onhand DECIMAL(10,2);
  DECLARE v_name VARCHAR(80);
  DECLARE cur_meds CURSOR FOR
    SELECT dm.dispensed_id, dm.medication_id, dm.quantity, dm.unit_price_snapshot
      FROM dispensed_medication dm
      JOIN procedure_log pl ON pl.procedure_log_id = dm.procedure_log_id
     WHERE pl.appointment_id = p_appointment_id
     ORDER BY dm.dispensed_id;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

  START TRANSACTION;
  SELECT a.status, p.client_id, p.insurance_policy_no INTO v_status, v_client, v_policy
    FROM appointment a JOIN patient_pet p ON p.patient_id = a.patient_id
   WHERE a.appointment_id = p_appointment_id FOR UPDATE;
  IF v_status IS NULL OR v_status <> 'RECOVERY' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-04: discharge requires status RECOVERY';
  END IF;

  INSERT INTO invoice(appointment_id, client_id, invoice_type, issue_date, due_date)
  VALUES (p_appointment_id, v_client, 'DISCHARGE', CURRENT_DATE, CURRENT_DATE + INTERVAL 30 DAY);
  SET v_inv = LAST_INSERT_ID();

  INSERT INTO invoice_line(invoice_id, line_type, procedure_log_id, description, quantity, rate_snapshot, line_total)
  SELECT v_inv, 'SERVICE', pl.procedure_log_id, sc.description, 1, pl.fee_snapshot, pl.fee_snapshot
    FROM procedure_log pl JOIN service_catalog sc ON sc.service_code = pl.service_code
   WHERE pl.appointment_id = p_appointment_id;

  OPEN cur_meds;
  med_loop: LOOP
    FETCH cur_meds INTO v_dm, v_med, v_qty, v_price;
    IF v_done = 1 THEN LEAVE med_loop; END IF;
    SELECT units_on_hand, trade_name INTO v_onhand, v_name
      FROM medication_inventory WHERE medication_id = v_med FOR UPDATE;
    IF v_onhand < v_qty THEN
      SET @br05 = CONCAT('BR-05: insufficient stock for ', v_name);
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = @br05;
    END IF;
    UPDATE medication_inventory SET units_on_hand = units_on_hand - v_qty WHERE medication_id = v_med;
    INSERT INTO invoice_line(invoice_id, line_type, dispensed_id, description, quantity, rate_snapshot, line_total)
    VALUES (v_inv, 'MEDICATION', v_dm, v_name, v_qty, v_price, v_qty * v_price);
  END LOOP;
  CLOSE cur_meds;

  SET v_total = fn_calculate_billable_total(p_appointment_id);
  UPDATE invoice
     SET total_amount      = v_total,
         insurance_portion = IF(v_policy IS NULL, 0, ROUND(v_total * 0.80, 2)),
         client_portion    = v_total - IF(v_policy IS NULL, 0, ROUND(v_total * 0.80, 2))
   WHERE invoice_id = v_inv;
  UPDATE appointment SET status = 'COMPLETED' WHERE appointment_id = p_appointment_id;
  COMMIT;
END//

DELIMITER ;
