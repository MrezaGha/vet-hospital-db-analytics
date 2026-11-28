# Handoff notes from Person C (28 Nov)

Short list of what A and B need to know so the analytics and tests fit their parts.

## For Person A (schema, RDS, RBAC)

1. My queries assume the table and column names in `local_test/00_provisional_schema.sql` (taken from the proposal's entity list). Please send me your DDL as soon as it is stable; I will rename columns in my views, it takes about 30 minutes.
2. Columns I rely on that the proposal does not list explicitly:
   - `appointment.booked_at`, `appointment.cancelled_at`, `appointment.is_elective`
   - `invoice.invoice_type` ('DISCHARGE' / 'CANCELLATION_FEE'), `invoice.due_date`, `insurance_portion`, `client_portion`, `payment_status`
   - an `INVOICE_LINE` table with `dispensed_id` / `procedure_log_id` references (needed for BR-06 snapshots and the drug-leakage query)
   - `payment_transaction.payer` ('CLIENT' / 'INSURER')
   - `patient_pet.insurance_policy_no` (or any flag that says the 80/20 split applies)
3. Suggested CHECK: `scheduled_end <= scheduled_start + INTERVAL 1 DAY`. It makes the index work for the overlap check (see `docs/index_analysis.md`).
4. Dashboard access: please merge `sql/53_dashboard_grants.sql` into your RBAC script. The analyst role gets SELECT on the eight `vw_aq*` views only, no base tables.
5. I need the RDS endpoint and a `dashboard_user` password (via a private message, not in the repo).

## For Person B (procedures, data)

1. Error messages: please start each with the rule id, e.g. `SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BR-02: ...'`. The test suite matches on that.
2. Overlap check in the booking SP: use the bounded predicate
   `scheduled_start < p_end AND scheduled_start > p_start - INTERVAL 1 DAY AND scheduled_end > p_start`
   otherwise the new index barely helps.
3. Discharge SP: process drug lines in a fixed order (ORDER BY dispensed_id) so the rollback demo can make the third line fail.
4. Second calls must fail cleanly: cancel on a CANCELLED appointment, discharge on a COMPLETED one (tests T-15, T-16).
5. Seed data I need so the analytics show something: 12-18 months; some invoices >30 and >90 days overdue; ~10 % cancellations, a third of them under 24 h; a few dispensed drugs that never reach an invoice; a few drugs near or under reorder point; some patients still in RECOVERY with 3+ drug lines.
6. My signature assumptions are listed in `docs/test_plan.md`. If yours differ, tell me and I adjust the CALLs.
7. `local_test/01_stub_person_b_objects.sql` is my throwaway test double of your objects. Use anything from it if it saves you time, or ignore it.
