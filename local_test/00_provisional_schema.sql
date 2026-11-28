-- =====================================================================
-- PROVISIONAL SCHEMA - LOCAL TESTING ONLY (Person C)
-- ---------------------------------------------------------------------
-- Person A owns the real DDL. This file exists so the analytics,
-- index and test scripts can be run before A's schema is final.
-- Table/column names follow the proposal (Phase 2, 11 core entities).
-- When A's DDL lands, diff the names below against it and update the
-- queries in sql/30_analytics_views.sql (see docs/schema_assumptions.md).
-- Target DBMS: MySQL 8.0 on AWS RDS (also runs on MariaDB 10.6+).
-- =====================================================================
DROP DATABASE IF EXISTS clinicops;
CREATE DATABASE clinicops CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE clinicops;

CREATE TABLE client (
  client_id           INT AUTO_INCREMENT PRIMARY KEY,
  account_no          VARCHAR(12)  NOT NULL UNIQUE,
  client_type         ENUM('INDIVIDUAL','RESCUE') NOT NULL,
  display_name        VARCHAR(120) NOT NULL,
  email               VARCHAR(120),
  phone               VARCHAR(30),
  credit_rating       ENUM('A','B','C','HOLD') NOT NULL DEFAULT 'A',
  created_at          DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE individual_client (
  client_id      INT PRIMARY KEY,
  license_no     VARCHAR(30) NOT NULL,
  date_of_birth  DATE NOT NULL,
  FOREIGN KEY (client_id) REFERENCES client(client_id) ON DELETE CASCADE
);

CREATE TABLE commercial_rescue (
  client_id          INT PRIMARY KEY,
  tax_id             VARCHAR(20) NOT NULL,
  billing_terms_days INT NOT NULL DEFAULT 30,
  FOREIGN KEY (client_id) REFERENCES client(client_id) ON DELETE CASCADE
);

CREATE TABLE patient_pet (
  patient_id     INT AUTO_INCREMENT PRIMARY KEY,
  client_id      INT NOT NULL,
  microchip_no   VARCHAR(20) UNIQUE,
  pet_name       VARCHAR(60) NOT NULL,
  species        VARCHAR(30) NOT NULL,
  breed          VARCHAR(60),
  birth_date     DATE,
  medical_alert  VARCHAR(200),
  insurance_policy_no VARCHAR(30) NULL,   -- NULL = uninsured; insured pets split 80/20 (CH-3)
  FOREIGN KEY (client_id) REFERENCES client(client_id) ON DELETE RESTRICT
);

CREATE TABLE staff_member (
  staff_id     INT AUTO_INCREMENT PRIMARY KEY,
  full_name    VARCHAR(100) NOT NULL,
  staff_role   ENUM('SURGEON','ANESTHETIST','TECH','RECEPTION','MANAGER') NOT NULL,
  hourly_rate  DECIMAL(8,2) NOT NULL CHECK (hourly_rate >= 0),
  is_active    TINYINT(1) NOT NULL DEFAULT 1
);

CREATE TABLE facility_room (
  room_id     INT AUTO_INCREMENT PRIMARY KEY,
  room_code   VARCHAR(10) NOT NULL UNIQUE,
  room_type   ENUM('SURGERY','EXAM','RECOVERY') NOT NULL,
  equipment   VARCHAR(200)
);

CREATE TABLE appointment (
  appointment_id   INT AUTO_INCREMENT PRIMARY KEY,
  patient_id       INT NOT NULL,
  vet_id           INT NOT NULL,
  room_id          INT NOT NULL,
  scheduled_start  DATETIME NOT NULL,
  scheduled_end    DATETIME NOT NULL,
  is_elective      TINYINT(1) NOT NULL DEFAULT 1,
  status           ENUM('CONFIRMED','CHECKED_IN','IN_SURGERY','RECOVERY','COMPLETED','CANCELLED')
                   NOT NULL DEFAULT 'CONFIRMED',
  booked_at        DATETIME NOT NULL,
  cancelled_at     DATETIME NULL,
  CHECK (scheduled_end > scheduled_start),
  CHECK (scheduled_end <= scheduled_start + INTERVAL 1 DAY),
  FOREIGN KEY (patient_id) REFERENCES patient_pet(patient_id) ON DELETE RESTRICT,
  FOREIGN KEY (vet_id)     REFERENCES staff_member(staff_id)  ON DELETE RESTRICT,
  FOREIGN KEY (room_id)    REFERENCES facility_room(room_id)  ON DELETE RESTRICT
);

CREATE TABLE appointment_status_audit (
  audit_id        BIGINT AUTO_INCREMENT PRIMARY KEY,
  appointment_id  INT NOT NULL,
  old_status      VARCHAR(20),
  new_status      VARCHAR(20) NOT NULL,
  changed_at      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  changed_by      VARCHAR(80),
  FOREIGN KEY (appointment_id) REFERENCES appointment(appointment_id) ON DELETE RESTRICT
);

CREATE TABLE service_catalog (
  service_code            VARCHAR(12) PRIMARY KEY,
  description             VARCHAR(120) NOT NULL,
  standard_fee            DECIMAL(10,2) NOT NULL CHECK (standard_fee >= 0),
  requires_surgical_suite TINYINT(1) NOT NULL DEFAULT 0
);

CREATE TABLE procedure_log (
  procedure_log_id  INT AUTO_INCREMENT PRIMARY KEY,
  appointment_id    INT NOT NULL,
  service_code      VARCHAR(12) NOT NULL,
  tech_id           INT,
  fee_snapshot      DECIMAL(10,2) NOT NULL CHECK (fee_snapshot >= 0),
  performed_at      DATETIME NOT NULL,
  notes             VARCHAR(255),
  FOREIGN KEY (appointment_id) REFERENCES appointment(appointment_id) ON DELETE RESTRICT,
  FOREIGN KEY (service_code)   REFERENCES service_catalog(service_code) ON DELETE RESTRICT,
  FOREIGN KEY (tech_id)        REFERENCES staff_member(staff_id) ON DELETE SET NULL
);

CREATE TABLE medication_inventory (
  medication_id   INT AUTO_INCREMENT PRIMARY KEY,
  din             VARCHAR(20) NOT NULL UNIQUE,
  trade_name      VARCHAR(80) NOT NULL,
  category        VARCHAR(40) NOT NULL,
  dea_schedule    ENUM('NONE','II','III','IV','V') NOT NULL DEFAULT 'NONE',
  units_on_hand   DECIMAL(10,2) NOT NULL CHECK (units_on_hand >= 0),
  reorder_point   DECIMAL(10,2) NOT NULL,
  unit_price      DECIMAL(10,2) NOT NULL CHECK (unit_price >= 0)
);

CREATE TABLE dispensed_medication (
  dispensed_id         INT AUTO_INCREMENT PRIMARY KEY,
  procedure_log_id     INT NOT NULL,
  medication_id        INT NOT NULL,
  dosage               VARCHAR(40),
  quantity             DECIMAL(10,2) NOT NULL CHECK (quantity > 0),
  unit_price_snapshot  DECIMAL(10,2) NOT NULL,
  dispensed_at         DATETIME NOT NULL,
  FOREIGN KEY (procedure_log_id) REFERENCES procedure_log(procedure_log_id) ON DELETE RESTRICT,
  FOREIGN KEY (medication_id)    REFERENCES medication_inventory(medication_id) ON DELETE RESTRICT
);

CREATE TABLE invoice (
  invoice_id         INT AUTO_INCREMENT PRIMARY KEY,
  appointment_id     INT NULL,
  client_id          INT NOT NULL,
  invoice_type       ENUM('DISCHARGE','CANCELLATION_FEE') NOT NULL,
  issue_date         DATE NOT NULL,
  due_date           DATE NOT NULL,
  total_amount       DECIMAL(10,2) NOT NULL DEFAULT 0,
  insurance_portion  DECIMAL(10,2) NOT NULL DEFAULT 0,
  client_portion     DECIMAL(10,2) NOT NULL DEFAULT 0,
  payment_status     ENUM('OPEN','PARTIAL','PAID','WRITTEN_OFF') NOT NULL DEFAULT 'OPEN',
  FOREIGN KEY (appointment_id) REFERENCES appointment(appointment_id) ON DELETE RESTRICT,
  FOREIGN KEY (client_id)      REFERENCES client(client_id) ON DELETE RESTRICT
);

CREATE TABLE invoice_line (
  invoice_line_id   INT AUTO_INCREMENT PRIMARY KEY,
  invoice_id        INT NOT NULL,
  line_type         ENUM('SERVICE','MEDICATION','PENALTY') NOT NULL,
  procedure_log_id  INT NULL,
  dispensed_id      INT NULL,
  description       VARCHAR(120) NOT NULL,
  quantity          DECIMAL(10,2) NOT NULL DEFAULT 1,
  rate_snapshot     DECIMAL(10,2) NOT NULL,
  line_total        DECIMAL(10,2) NOT NULL,
  FOREIGN KEY (invoice_id)       REFERENCES invoice(invoice_id) ON DELETE CASCADE,
  FOREIGN KEY (procedure_log_id) REFERENCES procedure_log(procedure_log_id) ON DELETE RESTRICT,
  FOREIGN KEY (dispensed_id)     REFERENCES dispensed_medication(dispensed_id) ON DELETE RESTRICT
);

CREATE TABLE payment_transaction (
  payment_id   INT AUTO_INCREMENT PRIMARY KEY,
  invoice_id   INT NOT NULL,
  payer        ENUM('CLIENT','INSURER') NOT NULL,
  method       ENUM('CARD','CASH','ACH','INSURANCE_EFT') NOT NULL,
  amount       DECIMAL(10,2) NOT NULL CHECK (amount > 0),
  paid_at      DATETIME NOT NULL,
  auth_token   VARCHAR(40),
  FOREIGN KEY (invoice_id) REFERENCES invoice(invoice_id) ON DELETE RESTRICT
);
