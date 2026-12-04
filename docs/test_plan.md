# Test Plan and Evidence (T-01 to T-32)

Owner: Person C. Verifiers: Person A (schema, security) and Person B (procedures, triggers).

| Script | What | How to run |
|---|---|---|
| `sql/06_validation_tests.sql` | T-01 to T-25, automated | as admin, results in `clinicops_qa.test_result` |
| `sql/06b_rollback_demo.sql` | live rollback proof (BR-07) | block by block in Workbench, for the presentation |
| `sql/06c_security_tests.sql` | T-26 to T-32 | one session per login (reception_user, tech_user, analyst_user) |

T-01 to T-15 use the IDs in `business_rule_matrix_completed.xlsx` (A + B). T-16 onwards are extra boundary, idempotency, reconciliation, analytics and security tests.

"Actual" = local run on MariaDB 10.11 with A's 01 and 04 and B's 02 and 03 unchanged (4 Dec). It was run on B's seed alone and on B's seed + `02b_seed_volume.sql`; the results are the same except for T-24 numbers. The suite was run twice in a row to confirm it can be repeated. **Rerun on RDS and replace this column before the report.**

## Functional tests (06_validation_tests.sql)

| ID | Rule | Starting condition | Action | Expected | Actual (local) | Pass |
|---|---|---|---|---|---|---|
| T-01 | BR-01 | Pet 3, client 2 has invoice 3 in collections, due Jan 2026 | Book ELECTIVE, then EMERGENCY, same slot | Elective rejected "BR-01 ..." with no row added; emergency accepted | BR-01 error, 0 rows added; EMERGENCY CONFIRMED | PASS |
| T-02 | BR-02 | SURG-1 booked 09:00-11:00 (T-12) | Vet 2, SURG-1, 10:00-11:30 | Rejected "BR-02 ..." | BR-02 error | PASS |
| T-03 | BR-02 | Vet 1 operating 09:00-11:00 | Vet 1, SURG-2, 10:30-12:00 | Rejected "BR-02 ..." | BR-02 error | PASS |
| T-04 | BR-03 | Cruciate repair requires a suite | Book it in EXAM-1 | Rejected "BR-03 ..." | BR-03 error (from B's insert trigger) | PASS |
| T-05 | BR-04 | Appointment 1 COMPLETED | Direct UPDATE to CHECKED_IN | Rejected; status and audit rows unchanged | BR-04 error; COMPLETED; audit unchanged | PASS |
| T-06 | BR-05 | Propofol: 2 vials on hand | Dispatch IN_SURGERY with 4 vials | Rejected; no procedure row, stock 2, still CHECKED_IN | BR-05 error; 0 rows; stock 2; CHECKED_IN | PASS |
| T-07 | BR-06 | Invoice 1 issued (2,817.00) | Raise Cruciate Repair fee by $400 | Invoice total, line sum and procedure snapshot unchanged | 2,817.00 / 2,817.00 / 2,400.00 | PASS |
| T-08 | BR-07 | RECOVERY case: 1 procedure + 2 drugs | Discharge with B's failure switch on line 3 | Full rollback: +0 invoices, +0 lines, stock and balance unchanged, still RECOVERY | All unchanged | PASS |
| T-09 | BR-08 | Booking starts in about 4 h | Cancel | CANCELLED + $75 penalty invoice | CANCELLED, penalty 75.00 | PASS |
| T-10 | BR-09 | none | Direct INSERT with end before start (bypassing the SP) | Rejected by CHECK `chk_scheduled_window` | Constraint error | PASS |
| T-10-1 | BR-09 | none | Same through `sp_book_surgical_appointment` | Rejected "BR-09 ..." | BR-09 error | PASS |
| T-11 | BR-10 | All invoices | Check gross = insurance + copay; gross = line sum; `paid_amount` = sum of payments; invoice client = pet owner | 0 mismatches each | Split 0, lines 0, **payments 1 (invoice 1), client 1 (invoice 4)** | **FAIL** |
| T-12 | CH-1 | SURG-1 free | Vet 1, SURG-1, 09:00-11:00 | CONFIRMED, 1 audit row | CONFIRMED, 1 audit row | PASS |
| T-13 | BR-13 | CHECKED_IN case | Dispatch with receptionist as performing staff | Rejected; no procedure row | Error; 0 rows; CHECKED_IN | PASS |
| T-14 | BR-14 | CHECKED_IN case | Dispatch with receptionist administering a drug | Rejected; stock and procedure rows unchanged | BR-14 error; all unchanged | PASS |
| T-15 | BR-15 | Audit row exists | UPDATE it; DELETE it (T-15-1) | Both rejected; row unchanged | BR-15 errors; row unchanged | PASS |
| T-16 | BR-04 | CONFIRMED | CHECKED_IN, IN_SURGERY, RECOVERY via `sp_check_in_and_dispatch` | Accepted; 4 audit rows | RECOVERY, 4 audit rows | PASS |
| T-17 | BR-04 | CANCELLED | Direct UPDATE to CONFIRMED | Rejected (terminal) | BR-04 error | PASS |
| T-18 | BR-08 | Already cancelled with fee | Cancel again | Rejected; still 1 penalty invoice | BR-08 error; 1 invoice | PASS |
| T-19 | CH-3 / BR-10 | Insured pet (80 %), 1 procedure + 3 drugs | Discharge | Invoice = `fn_calculate_billable_total` = hand sum; 80/20 split; COMPLETED; stock down by exact quantities | 2,415.65 three ways; 1,932.52 / 483.13; stock -2 -1 -3 | PASS |
| T-20 | BR-07 | Already discharged | Discharge again | Rejected; still 1 invoice | BR-07 error; 1 invoice | PASS |
| T-21 | BR-08 boundary | Booking starts in about 30 h | Cancel | CANCELLED, no penalty | 0 penalty invoices | PASS |
| T-22 | BR-02 boundary | SURG-1 booked until 11:00 | Book 11:00-12:00 | Accepted (touching is not overlapping) | Accepted | PASS |
| T-23 | BR-05 boundary | Stock exactly 3, case needs 3 | Discharge | Accepted; stock 0 | Stock 0, COMPLETED | PASS |
| T-24 | AQ-1..8 | Seeded DB | Recompute each view with an independent query (V-1 to V-8) | All 8 match | All match | PASS |
| T-25 | Dashboard | New discharge invoice today | Read AQ-7 month-to-date | MTD billed rises by the invoice total | +2,415.65 | PASS |

## Security tests (06c_security_tests.sql, one login each)

| ID | Login | Action | Expected | Actual (local) | Pass |
|---|---|---|---|---|---|
| T-26 | reception_user | INSERT client | 1 row | 1 row | PASS |
| T-27 | reception_user | DELETE invoice | ERROR 1142 | ERROR 1142 DELETE command denied ... `invoice` | PASS |
| T-28 | tech_user | UPDATE service_catalog fee | ERROR 1142 | ERROR 1142 UPDATE command denied ... `service_catalog` | PASS |
| T-29 | analyst_user | INSERT payment | ERROR 1142 | ERROR 1142 INSERT command denied ... `payment_transaction` | PASS |
| T-30 | analyst_user | SELECT primary_name, email, phone FROM client | ERROR 1143 | ERROR 1143 ... column `primary_name` | PASS |
| T-31 | analyst_user | SELECT a vw_aq view; UPDATE a vw_aq view | rows; ERROR 1142 | 9 rows; ERROR 1142 | PASS |
| T-32 | reception_user | CALL `sp_book_surgical_appointment` | appointment id or a BR-xx error | ERROR 1370 execute denied | **OPEN**: needs section 3.4 of 04 enabled |

## Open findings for the team

1. **T-11 (Person B, seed data).** Invoice 1: `paid_amount` 2,817.00 but the only payment is 2,804.00. Either change payment 1 to 2,817.00 or set the invoice to PARTIALLY_PAID with `paid_amount` 2,804.00. Invoice 4 is billed to client 4, but appointment 4 is for pet 4, owned by client 3. Its insurance claim (144.00) also does not fit pet 4, which has no insurance.
2. **T-32 (Person A).** Section 3.4 of `04_security.sql` is commented out "until after 03". In the run order 04 already runs after 03, so it can be uncommented. Without it reception and technicians cannot call B's procedures.
3. **Error text (Person B, optional).** BR-13 is the only rule whose message does not start with the rule id ("Dispatch error: performing staff ..."). Starting it with `BR-13:` keeps the pattern consistent; T-13 would then match on `%BR-13%`.
4. **Seed data (Person B, optional).** Invoice 8 is a TREATMENT invoice for the cancelled appointment 8 with a "Cancellation Penalty" line, next to the real penalty invoice 9, so the client is charged twice. Appointment 9 is in RECOVERY but already has invoice 10, so it can never be discharged (UNIQUE appointment + type). Appointments 10 and 11 are CONFIRMED with dates in the past.

## Negative control

To show the suite can fail: drop B's `trg_appointment_before_update_guard` and rerun 06. Locally T-05 and T-17 turned FAIL (the illegal updates went through) and everything else stayed as before. The illegal update leaves appointment 1 in CHECKED_IN, so do this only on a scratch copy, or reload 01 to 05 afterwards. T-11 already shows the suite catches real data errors.

## How the suite stays repeatable

Every run creates a new QA client (`qa.run<n>@example.test`) and books a new week in 2031. Test rows stay in the database on purpose: audit rows are immutable (BR-15) and financial rows are protected by FK RESTRICT. The analytics views ignore them (AQ-1 looks at the last 12 months, AQ-2/4/8 only at past dates). T-07 and T-23 change a catalog fee and a stock level for the test and restore them afterwards.
