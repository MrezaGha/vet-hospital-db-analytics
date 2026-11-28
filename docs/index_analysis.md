# Additional Index: idx_appt_room_start

Owner: Person C. Verifier: Person B. Script: `sql/40_index_benchmark.sql`.

## Decision

`CREATE INDEX idx_appt_room_start ON appointment (room_id, scheduled_start);`

Target operation: the BR-02 room-overlap check run inside the booking procedure on every booking, and the front desk's daily suite schedule. Both filter one room and a short time window.

Why this column order: `room_id` is an equality filter, `scheduled_start` a range. Equality first, range second lets MySQL jump to one room and read only the rows in the window.

## The overlap predicate needs a lower bound

The natural overlap test is `scheduled_start < :end AND scheduled_end > :start`. With the index above, only the first condition can use the index, and it has no lower bound, so MySQL reads every earlier appointment of that room. Adding

`AND scheduled_start > :start - INTERVAL 1 DAY`

turns it into a narrow range. This is safe because no appointment may be longer than 24 hours (CHECK constraint; proposal assumes 30-minute blocks). Person B's booking procedure must use the bounded form.

## Execution plans (local, 10,343 appointments)

| Situation | type | key | rows examined (est.) |
|---|---|---|---|
| Only the FK index on room_id | ref | room_id | 1,187 |
| Composite index, bounded predicate | range | idx_appt_room_start | 3 |
| Composite index, unbounded predicate | range | idx_appt_room_start | 1,173 |
| Index ignored, FK index dropped by InnoDB | ALL | none | 10,308 |

`ANALYZE` (MariaDB) / `EXPLAIN ANALYZE` (MySQL 8) confirmed 3 actual rows read with the composite index.

## Write cost, reported honestly

20,000 inserts in one rolled-back transaction, best of three: 0.438 s with the composite index, 0.442 s with only the FK index. No measurable difference at this size. Reasons: the composite index replaces the single-column FK index when MySQL created that one implicitly, so there is still one secondary index on room_id, just 5 bytes wider. Every INSERT, and every UPDATE that moves an appointment's start time, has to maintain it. The index occupies 13 pages against 97 for the table.

Speed: on 10k rows both plans finish in under a millisecond, so we do not claim a time saving. The argument is the plan: 3 rows instead of 1,187 or 10,308, and that gap grows linearly with history while the booking check runs on every booking.

## What to redo on RDS

Run `40_index_benchmark.sql` against the seeded RDS instance, screenshot steps 1, 3, 4 and 5, and replace the table above with those numbers. Check with `SHOW INDEX FROM appointment` whether the FK index was dropped and say which case applies.
