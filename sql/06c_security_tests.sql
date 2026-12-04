-- 06c_security_tests.sql
-- ClinicOps (MIS 686) - Person C
-- Security tests T-26 to T-32. Run each block logged in as the user named above it.

-- Session 1: mysql -h <endpoint> -u reception_user -p clinicops_db
-- T-26 allowed: register a new client -> 1 row inserted
INSERT INTO client (client_type, primary_name, email, phone, address_line, city, postal_code)
VALUES ('INDIVIDUAL', 'Sarah Connor', CONCAT('sconnor', UNIX_TIMESTAMP(), '@example.com'), '555-0199',
        '123 Sky Ln', 'San Diego', '92101');
-- T-27 denied: delete an invoice -> ERROR 1142 DELETE command denied ... 'invoice'
DELETE FROM invoice WHERE invoice_id = 1;
-- T-32 allowed once section 3.4 of 04 is enabled
CALL sp_book_surgical_appointment(1, 2, 3, 1, 'ELECTIVE', '2033-01-03 09:00:00', '2033-01-03 09:30:00', @id);
SELECT @id;

-- Session 2: mysql -h <endpoint> -u tech_user -p clinicops_db
-- T-28 denied: change a catalog price -> ERROR 1142 UPDATE command denied ... 'service_catalog'
UPDATE service_catalog SET standard_fee = 5000.00 WHERE service_id = 1;

-- Session 3: mysql -h <endpoint> -u analyst_user -p clinicops_db
-- T-29 denied: write a payment -> ERROR 1142 INSERT command denied ... 'payment_transaction'
INSERT INTO payment_transaction (invoice_id, payment_date, payment_method, amount_paid,
                                 gateway_reference_code, processed_by_staff_id)
VALUES (1, NOW(), 'CASH', 100.00, 'FAKE_AUTH_123', 6);
-- T-30 denied: read client PII -> ERROR 1143 SELECT command denied ... column 'primary_name'
SELECT primary_name, email, phone FROM client LIMIT 5;
-- T-31 allowed: read an analytics view -> rows
SELECT * FROM vw_aq5_ar_aging LIMIT 3;
-- T-31b denied: change data through a view -> ERROR 1142 UPDATE command denied ... 'vw_aq6_stock_cover'
UPDATE vw_aq6_stock_cover SET units_on_hand = 999;
