# Test Plan and Evidence (T-01 to T-24)

Owner: Person C. Verifiers: Person A (schema, security) and Person B (procedures, triggers).
Automated: `sql/50_test_suite.sql` writes every result to `clinicops_qa.test_result`.
Manual (separate logins): `sql/52_security_tests.sql`. Live rollback demo: `sql/51_rollback_demo.sql`.

Status column: result of the local run against the provisional schema and test doubles (28 Nov). **Rerun on RDS with B's real objects before the report and replace this column.**

Numbering: the proposal used T-01 for both the BR-01 rejection and the CH-1 happy path. This plan keeps T-01 = BR-01 (as in the rule matrix) and moves the CH-1 happy path to T-10. Update the CH-1 card in the report to match.

| ID | Rule | Starting condition | Action | Expected | Actual (local) | Pass |
|---|---|---|---|---|---|---|
| T-01 | BR-01 | Client has a $450 invoice 45 days past due | Book elective surgery | Rejected "BR-01 ..."; no appointment row added | Error BR-01; rows for client 0 -> 0 | PASS |
| T-02 | BR-02 | Suite 1 booked 09:00-11:00 (T-10) | Surgeon B, Suite 1, 10:00-11:30 | Rejected "BR-02 ..." | Error BR-02 | PASS |
| T-03 | BR-02 | Surgeon A operating 09:00-11:00 | Surgeon A, Suite 2, 10:30 | Rejected "BR-02 ..." | Error BR-02 | PASS |
| T-04 | BR-03 | Service requires surgical suite | Book it in an EXAM room | Rejected "BR-03 ..." | Error BR-03 | PASS |
| T-05 | BR-04 | Appointment COMPLETED | Direct UPDATE to CHECKED_IN | Rejected by trigger; status stays COMPLETED | Error BR-04; status COMPLETED | PASS |
| T-06 | BR-05 | Drug has 2 units, case needs 3 | Discharge | Rejected; stock stays 2 | Stock 2.00 | PASS |
| T-07 | BR-06 | Invoice issued | Raise catalog fee by $400 | Invoice total and lines unchanged | 2,820.00 before and after | PASS |
| T-08 | BR-07 | 3 drug lines, line 3 short of stock | Discharge | Whole transaction rolled back: 0 invoices, line count unchanged, stock of drugs 1-2 unchanged, status RECOVERY | All unchanged | PASS |
| T-09 | BR-08 | Booking starts in ~4 h | Cancel | CANCELLED + $75 fee invoice | CANCELLED, fee 75.00 | PASS |
| T-10 | CH-1 | Suite 1 free | Surgeon A, Suite 1, 09:00-11:00 | Accepted, status CONFIRMED | Accepted | PASS |
| T-11 | BR-02 boundary | Suite 1 booked until 11:00 | Book 11:00-12:00 | Accepted (touching is not overlapping) | Accepted | PASS |
| T-12 | BR-08 boundary | Booking starts in ~30 h | Cancel | CANCELLED, no fee | 0 fee invoices | PASS |
| T-13 | BR-04 + trigger | CONFIRMED | Move through CHECKED_IN, IN_SURGERY, RECOVERY | Accepted; 4 audit rows (insert + 3 changes) | 4 audit rows | PASS |
| T-14 | BR-04 | CANCELLED | Direct UPDATE to CONFIRMED | Rejected (terminal state) | Error BR-04 | PASS |
| T-15 | Idempotency | Already cancelled | Cancel again | Rejected; still exactly 1 fee invoice | 1 fee invoice | PASS |
| T-16 | Idempotency | Already discharged | Discharge again | Rejected; still 1 invoice | 1 invoice | PASS |
| T-17 | BR-05 boundary | Stock exactly equals quantity (3 = 3) | Discharge | Accepted; stock 0 | Stock 0.00 | PASS |
| T-18 | CH-3 / function | Insured pet, surgery + 3 drugs | Discharge | Invoice total = `fn_calculate_billable_total` = hand sum; split 80/20 | 2,820.00 = 2,820.00; 2,256.00 / 564.00 | PASS |
| T-19 | Security | Logged in as dashboard_user | DELETE FROM payment_transaction | ERROR 1142 | ERROR 1142 DELETE command denied | PASS |
| T-20 | Security | Logged in as dashboard_user | SELECT view / SELECT client | View allowed; client table ERROR 1142 | 10 rows / ERROR 1142 | PASS |
| T-21 | Security | Logged in as reception_user | Direct UPDATE stock, direct INSERT appointment | ERROR 1142 both | Run on RDS after A's roles exist | OPEN |
| T-22 | Dashboard | New discharge invoice issued today | Refresh dashboard | Month-to-date billed includes it; KPI changes on reload | Included; stock KPI 3 -> 4 -> 3 on live reload | PASS |
| T-23 | Schema CHECK | none | INSERT with end before start, bypassing SP | Rejected by CHECK constraint | Constraint error | PASS |
| T-24 | Analytics | Seeded DB | Run V-1 to V-8 | All reconciliations match | All PASS | PASS |

## Negative control

To show the suite catches real faults, the BR-04 guard trigger was dropped and the suite rerun: T-05 and T-14 turned FAIL, everything else stayed PASS. Trigger restored, suite PASS again. Mention this in the report; it answers "how do you know your tests can fail?".

## Interface assumptions (check against Person B)

```
sp_book_surgical_appointment(patient, vet, room, service_code, start, end, is_elective, OUT appointment_id)
sp_cancel_appointment(appointment_id)
sp_patient_discharge_settlement(appointment_id)
fn_calculate_billable_total(appointment_id) RETURNS DECIMAL(10,2)
Trigger(s) on APPOINTMENT: BR-04 guard (BEFORE UPDATE) + audit row per status change
Error messages start with the rule id, e.g. 'BR-02: ...' (tests match on '%BR-02%')
```

If B's names or parameters differ, only the CALL strings in `50_test_suite.sql` change.
