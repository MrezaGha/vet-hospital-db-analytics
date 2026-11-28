# Analytical Questions AQ-1 to AQ-8

Owner: Person C. Verifier: Person A. SQL: `sql/30_analytics_views.sql`. Checks: `sql/31_analytics_verification.sql`.

Each question is implemented as a view so the dashboard account only needs SELECT on eight views (see `sql/53_dashboard_grants.sql`).

**Note on the numbers below.** They come from Person C's local test data, not from the final seed. Rerun every query after Person B's data is loaded and replace the "Result" lines. Some patterns are there because the test generator put them there (for example the drop in unbilled drugs after September 2026). Do not present them as findings about a real hospital.

Coverage across the set: joins (all), aggregation (all), filtering (all), CTEs (all), recursive CTE (AQ-1, AQ-7), window functions RANK / SUM OVER / LAG / LEAD / moving AVG / ROW_NUMBER (AQ-2, 3, 5, 6, 7, 8), anti-join (AQ-3), correlated subquery used for verification (V-5).

---

## AQ-1 Room utilization by month

| | |
|---|---|
| Question | How much of the available room time was booked in each of the last 12 complete months, per room? |
| Stakeholder & decision | Practice Manager. Add surgeon block time or staff in busy suites; move consults out of idle exam rooms. Links to CH-1. |
| Measure definition | Utilization = booked hours / available hours. Available: surgical suites 08:00-20:00 every day (12 h); exam rooms 09:00-18:00 Monday to Saturday (9 h). Recovery ward excluded. Booked: scheduled duration of every appointment that is not CANCELLED. Window: 12 complete calendar months before the current month. |
| SQL logic | Recursive CTE builds a day calendar, CROSS JOIN with rooms gives capacity per room-day. Bookings are summed per room-day in their own CTE, then LEFT JOINed, so rooms with no bookings show 0 %. |
| Result | Suites 38.0 %, exam rooms 16.6 % (12-month average). |
| Interpretation | Suite time is far from full, so double bookings (CH-1) come from scheduling conflicts, not from missing capacity. That supports enforcing BR-02 in the booking procedure rather than adding a third suite. |
| Limitations | Assumed opening hours. Emergency cases outside those hours raise utilization above what a fixed window shows. Booked time is not the same as actual time in the room. |
| Verification | V-7: SUITE-1 booked hours for last month recomputed directly from APPOINTMENT (131.5 h both ways). |

## AQ-2 Surgeon revenue yield and ranking by quarter

| | |
|---|---|
| Question | Which surgeons generate the most billed revenue per quarter, and how much per surgical hour? |
| Stakeholder & decision | Practice Manager / medical director. How to split suite block time between surgeons. |
| Measure definition | Revenue = `invoice.total_amount` of DISCHARGE invoices for COMPLETED appointments, credited to the appointment's vet. Cancellation-fee invoices excluded. Revenue per surgical hour uses only cases in SURGERY rooms. |
| SQL logic | One CTE at appointment grain (one invoice per appointment, so no fan-out), aggregated per vet and quarter. `RANK() OVER (PARTITION BY quarter)` and `SUM() OVER (PARTITION BY quarter)` for share. |
| Result | Four surgeons between 22 % and 27 % of quarterly revenue each; spread in revenue per surgical hour about $1,060-1,215 in 2026-Q4. |
| Interpretation | No surgeon dominates, so block time can follow case mix rather than revenue rank. |
| Limitations | Revenue is billed, not collected. Anesthetist work is credited to the operating surgeon. Current quarter is partial. |
| Verification | V-3: total equals the sum of INVOICE_LINE amounts for the same invoices (different table, same total). |

## AQ-3 Unbilled medication (drug leakage) by month and DEA schedule

| | |
|---|---|
| Question | How much dispensed medication never reached an invoice, and is it worse for controlled substances? |
| Stakeholder & decision | Practice Manager, pharmacy lead. Where to audit charting; whether the new discharge workflow closed the gap. Links to CH-2. |
| Measure definition | Dispensed = DISPENSED_MEDICATION rows on appointments that already have a DISCHARGE invoice (patients still in recovery are not billable yet). Unbilled = no INVOICE_LINE references the dispensed row. Leakage % = unbilled value / dispensed value, value at the price snapshot. |
| SQL logic | LEFT JOIN to INVOICE_LINE as an anti-join, conditional sums, `RANK()` by unbilled value within each month. |
| Result | Controlled: 6.2 % unbilled before Sep 2026, 1.3 % after. Non-controlled: 3.0 % and 0.3 %. |
| Interpretation | (Test data built this pattern in on purpose, to check the query detects it.) With real data, a higher rate for controlled drugs is the DEA risk named in CH-2. |
| Limitations | Does not catch drugs that were used but never recorded at all; only recorded-but-unbilled. Physical stock counts would be needed for true shrinkage. |
| Verification | V-4: unbilled units recomputed with NOT EXISTS (400 units both ways). |

## AQ-4 Cancellation cohorts by booking month and lead time

| | |
|---|---|
| Question | Do bookings made far in advance get cancelled more, and how much of the BR-08 late fee is collected? |
| Stakeholder & decision | Front desk lead, Practice Manager. Reminder calls or deposits for long-lead bookings. |
| Measure definition | Cohort = month the booking was made x lead-time bucket (<3 days, 3-13, 14+). Only appointments whose start is in the past. Late = cancelled less than 24 h before start. Fee collected = client payments on the CANCELLATION_FEE invoice. |
| SQL logic | Payments are summed per invoice in a subquery before the join (prevents counting a fee twice when it has two payments). CASE buckets, conditional sums. |
| Result | Cancel rate 10.7 % / 11.5 % / 9.5 % by bucket. Late share rises with lead time (29 % to 40 %). About 92 % of late fees collected. |
| Interpretation | Long-lead bookings are not cancelled more often, but when they are, it is more often at the last minute. Reminder calls 48 h ahead target that. |
| Limitations | No-shows are not modelled separately from late cancellations. |
| Verification | V-6: cancellations across all cohorts = raw count of CANCELLED past appointments (1,078). |

## AQ-5 Accounts receivable aging and BR-01 credit holds

| | |
|---|---|
| Question | How much client money is outstanding, how old is it, and how many clients are blocked from elective booking by BR-01? |
| Stakeholder & decision | Practice Manager / billing. Collection calls, write-offs, review of the 30-day rule. |
| Measure definition | Open balance per invoice = `client_portion` minus client payments. Days past due = today minus `due_date`. Buckets: current, 1-30, 31-60, 61-90, 90+. WRITTEN_OFF excluded. BR-01 hold = client has any invoice more than 30 days past due with an open balance. |
| SQL logic | Client payments aggregated per invoice first (double-count trap), CASE bucket, `COUNT(DISTINCT)`, window total for share. Hold count is one clinic-wide figure, joined in by CROSS JOIN, because a client can sit in several buckets. |
| Result | About $65.7K of client A/R is over 60 days; 194 clients currently on BR-01 hold. |
| Interpretation | With this many holds BR-01 would block a large share of elective work. Either the test data is too pessimistic or the clinic needs a payment-plan exception. Check again with B's data. |
| Limitations | Insurer share not aged here. Snapshot as of today; history of aging is not stored. |
| Verification | V-5: total open balance recomputed with a correlated subquery per invoice (exact match). |

## AQ-6 Medication stock cover and reorder priority

| | |
|---|---|
| Question | Which drugs will run out first at the current rate of use? |
| Stakeholder & decision | Surgical tech lead / pharmacy. What to reorder this week. Links to CH-2 (stockouts mid-surgery). |
| Measure definition | Average daily use = units dispensed in the last 90 days / 90. Days of cover = units on hand / average daily use. Every inventory item is listed, used or not. |
| SQL logic | LEFT JOIN from MEDICATION_INVENTORY to usage CTEs with COALESCE; second CTE finds the peak week; `ROW_NUMBER()` orders by "below reorder point" first, then days of cover. |
| Result | 3 of 10 items at or below reorder point; Hydromorphone (Schedule II) has 3.4 days of cover. |
| Interpretation | Reorder points alone miss items like Ketamine that are above the point but have only ~6 days of cover. Days of cover is the better trigger. |
| Limitations | Stock on hand is decremented at discharge (P3), so drugs for patients still in recovery are not yet deducted. |
| Verification | V-8: row count equals inventory row count (no item dropped by a join). |

## AQ-7 Monthly revenue trend: billed vs collected

| | |
|---|---|
| Question | Is monthly billing growing, and is cash keeping up with it? |
| Stakeholder & decision | Owner / Practice Manager. Cash planning; chasing insurers. |
| Measure definition | Billed = sum of `invoice.total_amount` by issue month (all invoice types). Collected = payments by payment month. Complete months only; months with no activity show 0. |
| SQL logic | Recursive month calendar, billed and collected each aggregated in their own CTE and LEFT JOINed (no fan-out). `LAG()` for month-over-month %, `AVG() OVER (ROWS 2 PRECEDING)` for a 3-month moving average. |
| Result | Billed about $360K-435K per month; 3-month average rising from ~$390K to ~$425K over 2026. |
| Interpretation | Collections trail billing by roughly one month, consistent with 30-day terms. |
| Limitations | Cash basis vs billing basis mixed in one chart on purpose; the gap is not bad debt by itself. |
| Verification | V-1 and V-2: totals equal raw INVOICE and PAYMENT_TRANSACTION sums. Trap demo in 31: joining invoice lines and payments inflates collected from $5.5M to $24.1M. |

## AQ-8 Surgical suite turnaround gaps

| | |
|---|---|
| Question | How often is a suite turned over in less than 30 minutes, and how much time sits idle between cases? |
| Stakeholder & decision | OR coordinator. Enforce a minimum sterilisation buffer in booking; fill long gaps. Links to CH-1. |
| Measure definition | Gap = next case start minus this case end, same suite, same day, non-cancelled. Tight = under 30 minutes (assumed minimum to clean and sterilise). Idle = over 90 minutes; idle hours count only the time beyond 90 minutes. |
| SQL logic | `LEAD()` over each suite-day ordered by start time, then monthly aggregation with conditional sums. |
| Result | 15 % (SUITE-1) and 18 % (SUITE-2) of turnovers are tight; 59 h and 80 h idle beyond 90 minutes over the period. |
| Interpretation | Tight turnovers and long idle gaps happen in the same suites, so better sequencing could remove most tight slots without losing cases. A possible new rule: BR-16 minimum 30-minute buffer between suite bookings. |
| Limitations | Uses scheduled, not actual, times. The 30-minute threshold is an assumption. |
| Verification | Hand-check one suite-day: list its cases ordered by start and compute gaps manually (do this for one day in the report). |
