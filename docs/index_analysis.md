# Additional Index: idx_appt_room_start

Owner: Person C. Verifier: Person B. Script: `sql/05_analytics_and_index.sql`, Part 1.

## Decision

`CREATE INDEX idx_appt_room_start ON appointment (room_id, scheduled_start);`

Target operation: the room side of the BR-02 overlap check ("is this suite free between :start and :end?") and the front desk's "what is booked in this suite today" lookup. Both filter one room and a short time window. See the limitation section for how this relates to B's combined vet-or-room check.

Column order: `room_id` is an equality filter and `scheduled_start` a range. Equality first, range second lets MySQL jump to one room and read only the rows inside the window.

A suggested `(status, scheduled_start)` instead. `status` has only six values and most queries exclude one of them (`<> 'CANCELLED'`), so as a leading column it barely narrows the search. `room_id` combined with a time range does.

## The overlap test needs a lower bound

The natural test is `scheduled_start < :end AND scheduled_end > :start`. Only the first part can use the index, and it is open to the left, so MySQL reads every earlier booking of that room. Adding

`AND scheduled_start > :start - INTERVAL 1 DAY`

turns it into a narrow range. This is safe as long as no appointment lasts 24 hours or more (the longest service in the catalog is 180 minutes).

## Execution plans (local run, 3,994 appointments)

| Situation | type | key | rows (estimate) |
|---|---|---|---|
| Before: only A's FK index on room_id | ALL | none (full scan) | 3,973 |
| After, bounded predicate | range | idx_appt_room_start | 4 |
| After, unbounded predicate | range | idx_appt_room_start | 301 |

`ANALYZE` (MariaDB) / `EXPLAIN ANALYZE` (MySQL 8) confirmed 4 rows actually read with the bounded form.

Before the index the optimizer ignored `fk_appt_room` and scanned the table: with only 6 bookable rooms, one room is about a sixth of the table, so a scan looks cheaper than random lookups.

`SHOW INDEX` after creation shows that InnoDB dropped the implicit `fk_appt_room` index, because the new composite index starts with `room_id` and can serve the foreign key. So there is still only one secondary index on `room_id`.

## Write cost

Every INSERT into `appointment`, and every UPDATE that changes `room_id` or `scheduled_start`, has to maintain the index. Because it replaces the FK index, the extra cost is one wider index entry (5 bytes more per row), not a whole new index. At this table size we cannot measure a difference, so we do not claim a time saving for reads either: both plans finish in under a millisecond on 4,000 rows. The argument is the plan: 4 rows instead of a full scan, and that gap grows with every month of history while the check runs on every booking.

## Limitation: B's combined vet-or-room check

B's trigger and procedure check vet and room in one query:
`(a.veterinarian_id = NEW.veterinarian_id OR a.room_id = NEW.room_id) AND NEW.scheduled_start < a.scheduled_end AND NEW.scheduled_end > a.scheduled_start`.

Measured locally, this form is a full scan with or without our index, because of the OR across two columns. Splitting it into a room check and a vet check (same result) lets the room half use `idx_appt_room_start` (3 rows), but the vet half still scans: with two surgeons, each one owns about half of all bookings, and there is no `(veterinarian_id, scheduled_start)` index. The brief asks for one additional index, so we chose the room side, which also serves the daily suite schedule. A second composite index on `(veterinarian_id, scheduled_start)` plus the split query is the documented next step. The rule itself is enforced correctly either way (T-02, T-03, T-22).

## What to redo on RDS

Run Part 1 of `05_analytics_and_index.sql` once on the freshly seeded RDS instance, screenshot steps 1, 3, 4 and 5, and replace the table above with those numbers.
