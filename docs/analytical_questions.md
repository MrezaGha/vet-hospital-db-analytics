# Analytical Questions AQ-1 to AQ-8

Owner: Person C. Verifier: Person A. SQL: `sql/05_analytics_and_index.sql` (Part 2). Independent checks: test T-24 in `sql/06_validation_tests.sql`.

Each question is saved as a view (`vw_aq1_...` to `vw_aq8_...`). Part 3 of the script grants SELECT on the eight views to `analyst_role`, which is the role the dashboard logs in with (`analyst_user`, created in A's `04_security.sql`). No view returns client names, emails, phones or licence numbers.

**About the numbers.** They come from a local run on Person B's seed plus the volume add-on `02b_seed_volume.sql` (about 4,000 appointments, Sep 2025 to Jan 2027). Rerun on RDS and replace the "Result" rows before the report. Some patterns exist because the generator put them there, for example the drop in unbilled drugs after September 2026. Present them as "the query finds this pattern", not as facts about a real hospital.

Coverage: joins, aggregation and filtering (all eight), CTEs (all eight), recursive CTE (AQ-1, AQ-7), window functions RANK, SUM OVER, LAG, LEAD, moving AVG and ROW_NUMBER (AQ-2, 3, 5, 6, 7, 8), anti-join (AQ-3), correlated subquery (T-24 check V-5).

---

## AQ-1 Room utilization by month

| | |
|---|---|
| Question | How much of the available room time was booked in each of the last 12 complete months, per room? |
| Stakeholder & decision | Practice Manager. Add surgeon block time or staff in busy suites; move consults out of idle exam rooms. Links to CH-1. |
| Measure definition | Utilization = booked hours / available hours. Available: `SURGERY_SUITE` 08:00-20:00 every day (12 h); `EXAM_ROOM` 09:00-18:00 Monday to Saturday (9 h). Recovery ward and triage bay excluded. Booked: scheduled duration of every appointment that is not CANCELLED. |
| SQL logic | Recursive CTE builds a day calendar, CROSS JOIN with rooms gives capacity per room-day. Bookings are summed per room-day in their own CTE and LEFT JOINed, so idle days count as 0 %. |
| Result | Surgery suites 25.2 %, exam rooms 10.1 % (12-month average). |
| Interpretation | The suites are far from full, so double bookings (CH-1) come from scheduling conflicts, not from missing capacity. That supports enforcing BR-02 at booking time rather than adding a third suite. |
| Limitations | Opening hours are assumed. Booked time is not the same as time actually spent in the room. |
| Verification | T-24 V-1: SURG-1 booked hours for last month recomputed straight from `appointment`. |

## AQ-2 Surgeon revenue yield and ranking by quarter

| | |
|---|---|
| Question | Which surgeon generates the most billed revenue per quarter, and how much per surgical hour? |
| Stakeholder & decision | Practice Manager / medical director. How to split suite block time between surgeons. |
| Measure definition | Revenue = `invoice.total_gross_amount` of `TREATMENT` invoices for COMPLETED appointments that started before today, credited to `appointment.veterinarian_id`. Penalty and VOID invoices excluded. Revenue per surgical hour uses only cases in `SURGERY_SUITE` rooms. |
| SQL logic | CTE at appointment grain (one TREATMENT invoice per appointment, enforced by A's UNIQUE key, so no fan-out), aggregated per vet and quarter. `RANK()` and `SUM() OVER (PARTITION BY quarter)` for rank and share. |
| Result | 2026-Q3: Marcus Vance $262.6K (50.7 %, $791 per surgical hour), Olivia Bennett $255.7K (49.3 %, $760). |
| Interpretation | The two surgeons are close, so block time can follow case mix rather than revenue rank. |
| Limitations | Billed, not collected. Anesthesia billed on the case is credited to the operating surgeon. The current quarter is partial. |
| Verification | T-24 V-2: total equals a plain join of `invoice` and `appointment` without CTEs. |

## AQ-3 Unbilled medication (drug leakage) by month and drug schedule

| | |
|---|---|
| Question | How much dispensed medication never reached an invoice, and is it worse for controlled substances? |
| Stakeholder & decision | Practice Manager, pharmacy lead. Where to audit charting; whether the new discharge workflow closed the gap. Links to CH-2. |
| Measure definition | Dispensed = `dispensed_medication` rows on appointments that already have a TREATMENT invoice (patients still in RECOVERY are not billable yet). Billed = an `invoice_line_item` of type `MEDICATION_CHARGE` on that invoice has `reference_id = dispense_id`. Leakage % = unbilled value / dispensed value, valued at `billed_unit_price`. |
| SQL logic | LEFT JOIN to `invoice_line_item` as an anti-join, conditional sums, `RANK()` by unbilled value within each month. |
| Result | Controlled drugs: 14.6 % of value unbilled before Sep 2026, 5.4 % after. Non-controlled: 4.4 % and 0.6 %. |
| Interpretation | The query finds the pattern the test data was built with. On real data, a higher rate for controlled drugs is the DEA risk named in CH-2. |
| Limitations | Finds drugs that were recorded but not billed. Drugs used but never recorded need a physical stock count. B's seed has one such row on purpose (dispense 3, Ketamine on appointment 1). |
| Verification | T-24 V-3: unbilled value recomputed with NOT IN instead of a LEFT JOIN. |

## AQ-4 Cancellation cohorts by booking month and lead time

| | |
|---|---|
| Question | Do bookings made far in advance get cancelled more, and how much of the BR-08 late fee is collected? |
| Stakeholder & decision | Front desk lead, Practice Manager. Reminder calls or deposits for long-lead bookings. |
| Measure definition | Cohort = month the booking was made (`appointment.created_at`) x lead-time bucket (<3 days, 3-13, 14+). Elective appointments whose start is in the past. Cancelled at = the `appointment_status_audit` row with `new_status = 'CANCELLED'` (falls back to `updated_at`). Late = cancelled less than 24 h before start. Fee = `CANCELLATION_PENALTY` invoices and their payments. |
| SQL logic | Payments summed per invoice before the join, so a fee paid in two parts is not counted twice. CASE buckets, conditional sums. |
| Result | Cancel rate 8.1 % (<3 days), 7.4 % (3-13), 17.0 % (14+). About 35-42 % of cancellations are late. $11,625 in penalties billed, $11,100 collected (95 %). |
| Interpretation | Bookings made two weeks or more ahead are cancelled about twice as often. A reminder call 48 hours before the appointment targets exactly that group. |
| Limitations | No-shows are not separated from late cancellations. B's 12 seed rows all have `created_at` = load time, so lead time is only meaningful for the volume data. |
| Verification | T-24 V-4: bookings and cancellations across all cohorts equal raw counts from `appointment`. |

## AQ-5 Accounts receivable aging and BR-01 credit holds

| | |
|---|---|
| Question | How much money is outstanding, how old is it, and how many clients are blocked from elective booking by BR-01? |
| Stakeholder & decision | Practice Manager / billing. Collection calls, sending to collections, review of the 30-day rule. |
| Measure definition | Open balance per invoice = `total_gross_amount` minus all payments on it (client and insurer). Days past due = today minus `due_date`. Buckets: current, 1-30, 31-60, 61-90, 90+. VOID invoices excluded. BR-01 hold uses exactly the test in `sp_book_surgical_appointment` (status UNPAID / PARTIALLY_PAID / SENT_TO_COLLECTIONS and due more than 30 days ago), so the dashboard number matches what the booking procedure blocks. |
| SQL logic | Payments aggregated per invoice first (double-count trap), CASE bucket, `COUNT(DISTINCT)`, `SUM() OVER ()` for share. The hold count is one clinic-wide number added by CROSS JOIN, because a client can sit in several buckets. |
| Result | $145.7K open in total, $11.7K of it more than 60 days past due. 39 of 187 clients are on BR-01 hold. |
| Interpretation | About one client in five cannot book elective surgery. Most of the overdue money sits in a few old invoices, so a short list of collection calls would release most holds. |
| Limitations | Snapshot as of today; aging history is not stored. Insurer and client shares are aged together. |
| Verification | T-24 V-5: total open balance recomputed with a correlated subquery per invoice. |

## AQ-6 Medication stock cover and reorder priority

| | |
|---|---|
| Question | Which drugs will run out first at the current rate of use? |
| Stakeholder & decision | Surgical tech lead / pharmacy. What to reorder this week. Links to CH-2 (stockouts mid-surgery). |
| Measure definition | Average daily use = units dispensed in the last 90 days / 90. Days of cover = `units_on_hand` / average daily use. Every inventory item is listed, used or not. |
| SQL logic | LEFT JOIN from `medication_inventory` to usage CTEs with COALESCE; a second CTE finds the peak week; `ROW_NUMBER()` orders by "at or below `reorder_threshold`" first, then days of cover. |
| Result | Propofol: 2 vials on hand, threshold 5, 1.5 days of cover. Isoflurane is above its threshold but has only 5.7 days of cover. |
| Interpretation | The fixed threshold catches Propofol but misses Isoflurane. Days of cover is the better reorder trigger. |
| Limitations | B's design takes stock off at discharge, so drugs for patients still in RECOVERY are not deducted yet. The volume data does not reduce stock for historical cases. |
| Verification | T-24 V-6: one row per inventory item. |

## AQ-7 Monthly revenue: billed vs collected

| | |
|---|---|
| Question | Is monthly billing growing, and is cash keeping up with it? |
| Stakeholder & decision | Owner / Practice Manager. Cash planning; chasing insurers. |
| Measure definition | Billed = `total_gross_amount` by issue month (non-VOID), split into `insurance_claim_amount` and `client_copay_amount`. Collected = `amount_paid` by payment month; insurer = `payment_method = 'INSURANCE_DIRECT_DEPOSIT'`. Includes the running month (month-to-date). |
| SQL logic | Recursive month calendar; billed and collected each aggregated in their own CTE and LEFT JOINed (no fan-out). `LAG()` for month-over-month %, `AVG() OVER (ROWS 2 PRECEDING)` for a 3-month moving average. |
| Result | $149K to $194K billed per month (Oct 2025 to Nov 2026). Collections average 96 % of the same month's billing. |
| Interpretation | Cash follows billing with a short lag that fits 30-day terms and insurer payment times. |
| Limitations | Billing and cash basis are shown together on purpose; the gap is not bad debt by itself. |
| Verification | T-24 V-7: totals equal raw sums of `invoice` and `payment_transaction`. T-25: a new discharge invoice raises month-to-date billed by exactly its amount. |

## AQ-8 Surgery suite turnaround gaps

| | |
|---|---|
| Question | How often is a suite turned over in less than 30 minutes, and how much time sits idle between cases? |
| Stakeholder & decision | OR coordinator. Enforce a minimum cleaning buffer at booking; fill long gaps. Links to CH-1. |
| Measure definition | Gap = next case start minus this case end, same suite, same day, cases not cancelled. Tight = under 30 minutes (assumed minimum to clean and sterilise). Idle = over 90 minutes; idle hours count only the time beyond 90 minutes. |
| SQL logic | `LEAD()` over each suite-day ordered by start time, then monthly aggregation with conditional sums. |
| Result | 30.7 % (SURG-1) and 28.8 % (SURG-2) of turnovers are tight; 30 h and 35 h idle beyond 90 minutes over the period. |
| Interpretation | Tight turnovers and long idle gaps happen in the same suites, so better sequencing could remove most tight slots without losing cases. Possible new rule: a minimum 30-minute buffer between suite bookings. |
| Limitations | Scheduled, not actual, times. The 30-minute threshold is an assumption. |
| Verification | T-24 V-8: turnovers = past suite cases minus the number of suite-days. |
