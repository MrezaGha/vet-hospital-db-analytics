-- ============================================================================
-- MIS 686: ClinicOps Enterprise Database Solution
-- Script: 06c_security_tests.sql
-- Owner: Person C   Verifier: Person A
-- T-26 .. T-32: access control per login. Each block runs in its own session
-- as the named user (users and roles come from A's 04_security.sql).
-- Run block by block, screenshot the result or error, and copy the exact
-- error text into docs/test_plan.md. T-26..T-30 are A's five proofs from 04.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Session 1:  mysql -h <endpoint> -u reception_user -p clinicops_db
-- ----------------------------------------------------------------------------
-- T-26  allowed: register a new client                       -> 1 row inserted
INSERT INTO client (client_type, primary_name, email, phone, address_line, city, postal_code)
VALUES ('INDIVIDUAL', 'Sarah Connor', CONCAT('sconnor', UNIX_TIMESTAMP(), '@example.com'), '555-0199',
        '123 Sky Ln', 'San Diego', '92101');
-- T-27  denied: delete an invoice                            -> ERROR 1142 DELETE command denied ... 'invoice'
DELETE FROM invoice WHERE invoice_id = 1;
-- T-32  allowed after A enables section 3.4 of 04_security.sql:
--       book through the procedure                           -> appointment id, or a BR-xx business error
--       (while 3.4 is commented out: ERROR 1370 execute command denied)
CALL sp_book_surgical_appointment(1, 2, 3, 1, 'ELECTIVE', '2033-01-03 09:00:00', '2033-01-03 09:30:00', @id);
SELECT @id;

-- ----------------------------------------------------------------------------
-- Session 2:  mysql -h <endpoint> -u tech_user -p clinicops_db
-- ----------------------------------------------------------------------------
-- T-28  denied: change a catalog price                       -> ERROR 1142 UPDATE command denied ... 'service_catalog'
UPDATE service_catalog SET standard_fee = 5000.00 WHERE service_id = 1;

-- ----------------------------------------------------------------------------
-- Session 3:  mysql -h <endpoint> -u analyst_user -p clinicops_db   (dashboard login)
-- ----------------------------------------------------------------------------
-- T-29  denied: write a payment                              -> ERROR 1142 INSERT command denied ... 'payment_transaction'
INSERT INTO payment_transaction (invoice_id, payment_date, payment_method, amount_paid,
                                 gateway_reference_code, processed_by_staff_id)
VALUES (1, NOW(), 'CASH', 100.00, 'FAKE_AUTH_123', 6);
-- T-30  denied: read client PII                              -> ERROR 1143 SELECT command denied ... column 'primary_name'
SELECT primary_name, email, phone FROM client LIMIT 5;
-- T-31  allowed: read an analytics view                      -> rows
SELECT * FROM vw_aq5_ar_aging LIMIT 3;
-- T-31b denied: change data through a view                   -> ERROR 1142 UPDATE command denied ... 'vw_aq6_stock_cover'
UPDATE vw_aq6_stock_cover SET units_on_hand = 999;
