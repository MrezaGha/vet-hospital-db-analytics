# Notes for Person A and Person B (4 Dec)

I ran A's 01 and 04 and B's 02 and 03 unchanged, then my 05 and 06. Everything loads in the guide's order. Below is what I found.

## Person A

1. **Please uncomment section 3.4 of `04_security.sql`.** The comment says "uncomment after 03", and in the run order 04 already runs after 03. Without it `reception_user` gets ERROR 1370 when calling `sp_book_surgical_appointment` (test T-32), so the procedures cannot be shown from the role logins.
2. I need the RDS endpoint and the `analyst_user` password by private message (not in the repo) for the dashboard.
3. Index: I kept `(room_id, scheduled_start)` rather than `(status, scheduled_start)`. Reasoning is in `docs/index_analysis.md`. InnoDB drops your implicit `fk_appt_room` index when mine is created; this is expected.
4. `05` grants SELECT on the eight `vw_aq*` views to `analyst_role` itself, because the views do not exist yet when 04 runs. Nothing to change on your side.

## Person B

1. **Test T-11 fails on two seed rows:**
   - Invoice 1: `paid_amount` = 2,817.00, but payment 1 is 2,804.00. Make the payment 2,817.00, or set the invoice to PARTIALLY_PAID with 2,804.00.
   - Invoice 4 is billed to client 4, but appointment 4 is for pet 4, owned by client 3. The 144.00 insurance claim also does not fit, because pet 4 has no insurance.
2. Other seed points (not failing a test, but visible in the demo):
   - Invoice 8 is a TREATMENT invoice for the cancelled appointment 8 with a "Cancellation Penalty" line, next to the real penalty invoice 9, so the client pays twice.
   - Appointment 9 is in RECOVERY but already has invoice 10, so `sp_patient_discharge_settlement(9, ...)` can never succeed (UNIQUE appointment + invoice type). My rollback demo builds its own case for that reason.
   - Appointments 10 and 11 are CONFIRMED with dates in the past.
   - Seeded appointments have no audit rows and `created_at` = load time (the triggers are created after the seed). Fine for the tests; AQ-4 lead times only work with the volume data.
3. **Volume data.** 12 appointments are enough for the tests but give one point per month on the dashboard. `sql/02b_seed_volume.sql` adds about 4,000 appointments over 15 months. It reuses your rooms, staff, services and drugs and starts all IDs at 1001, so your rows and test IDs do not change. If you agree, run it between 02 and 03 on RDS.
4. Optional: the BR-13 message is the only one without the rule id ("Dispatch error: performing staff ..."). `BR-13: ...` would match the others.
5. Your overlap check `(vet = x OR room = y)` scans the whole table even with my index. That is fine at this size; details and the fix are in `docs/index_analysis.md`.

## All of us

- Run 05 and 06 on RDS after 01-04, then screenshot: the index EXPLAINs (05 Part 1), the test result table, the rollback demo steps, and the 1142/1143 errors.
- Replace the local numbers in `docs/` with the RDS numbers.
