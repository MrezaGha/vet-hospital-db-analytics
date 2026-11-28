-- =====================================================================
-- 52_security_tests.sql  |  Owner: Person C  |  Verifier: Person A
-- T-19 .. T-21: access restrictions. These need a login per role, so
-- they are run by hand (one session per user), not inside 50_test_suite.
-- Record the exact error text in docs/test_plan.md and screenshot each.
-- User names follow the division of work; adjust to A's final names.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Session 1: log in as dashboard_user (analyst_role)
--   mysql -h <endpoint> -u dashboard_user -p clinicops
-- ---------------------------------------------------------------------
-- T-20a  allowed: read an analytical view          -> rows returned
SELECT * FROM vw_aq5_ar_aging LIMIT 3;
-- T-20b  denied: read client personal data         -> ERROR 1142 SELECT command denied ... table 'client'
SELECT display_name, email FROM client LIMIT 1;
-- T-19   denied: delete payments                   -> ERROR 1142 DELETE command denied ... 'payment_transaction'
DELETE FROM payment_transaction WHERE payment_id = 1;
-- T-19b  denied: change data through a view        -> ERROR 1142 UPDATE command denied
UPDATE vw_aq6_stock_cover SET units_on_hand = 999;

-- ---------------------------------------------------------------------
-- Session 2: log in as reception_user (reception_role)
-- ---------------------------------------------------------------------
-- T-21a  allowed: booking through the procedure    -> succeeds or BR-xx business error
-- CALL sp_book_surgical_appointment(...);
-- T-21b  denied: direct stock change               -> ERROR 1142 UPDATE command denied ... 'medication_inventory'
UPDATE medication_inventory SET units_on_hand = units_on_hand + 10 WHERE medication_id = 1;
-- T-21c  denied: direct insert bypassing BR-02     -> ERROR 1142 INSERT command denied ... 'appointment'
INSERT INTO appointment(patient_id, vet_id, room_id, scheduled_start, scheduled_end, booked_at)
VALUES (1, 1, 1, '2030-05-01 09:00', '2030-05-01 10:00', NOW());

-- ---------------------------------------------------------------------
-- Session 3: log in as technician_user (technician_role)
-- ---------------------------------------------------------------------
-- T-21d  denied: read invoices / payments          -> ERROR 1142 SELECT command denied
SELECT * FROM invoice LIMIT 1;
