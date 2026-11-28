-- =====================================================================
-- 40_index_benchmark.sql  |  Owner: Person C  |  Verifier: Person B
-- Additional index: idx_appt_room_start ON appointment(room_id, scheduled_start)
--
-- Target query: the BR-02 room-overlap check that the booking procedure
-- (Person B, sp_book_surgical_appointment) runs on every booking, and the
-- daily suite schedule (front desk, vw_open_surgeries).
--
-- IMPORTANT for Person B: the overlap predicate must carry a lower bound
-- on scheduled_start, otherwise the optimizer cannot use the range:
--     scheduled_start <  p_new_end
-- AND scheduled_start >  p_new_start - INTERVAL 1 DAY   -- sargable bound
-- AND scheduled_end   >  p_new_start
-- The extra bound is safe because no appointment is longer than 24 h
-- (enforce with CHECK (scheduled_end <= scheduled_start + INTERVAL 1 DAY)
-- or in the booking SP; 30-minute blocks per proposal scope).
--
-- Run each block separately and screenshot the output for the report.
-- MySQL 8.0.18+: EXPLAIN ANALYZE.  MariaDB equivalent: ANALYZE SELECT ...
-- =====================================================================
USE clinicops;

-- Sample booking request: SUITE-1 (room_id 1), 2026-12-03 09:00-11:00
SET @room  = 1;
SET @start = '2026-12-03 09:00:00';
SET @end   = '2026-12-03 11:00:00';

-- ---------------------------------------------------------------------
-- Step 1  BEFORE: only the index MySQL created for the room_id FK
-- Observed locally (10,343 appointments):
--   type=ref  key=room_id  rows=1187  Extra=Using where
--   -> reads every appointment that room ever had, then filters on time.
-- ---------------------------------------------------------------------
EXPLAIN
SELECT appointment_id FROM appointment
WHERE room_id = @room AND status <> 'CANCELLED'
  AND scheduled_start <  @end
  AND scheduled_start >  @start - INTERVAL 1 DAY
  AND scheduled_end   >  @start;

-- ---------------------------------------------------------------------
-- Step 2  CREATE the composite index
-- Note: if the room_id FK index was created implicitly by MySQL (no
-- explicit INDEX in A's DDL), InnoDB drops it now, because the new index
-- starts with room_id and can serve the FK. If A declared it explicitly,
-- both stay. Check with SHOW INDEX FROM appointment and say which in the report.
-- ---------------------------------------------------------------------
CREATE INDEX idx_appt_room_start ON appointment (room_id, scheduled_start);

-- ---------------------------------------------------------------------
-- Step 3  AFTER: same query
-- Observed locally:
--   type=range  key=idx_appt_room_start  rows=3
--   Extra=Using index condition; Using where
-- ---------------------------------------------------------------------
EXPLAIN
SELECT appointment_id FROM appointment
WHERE room_id = @room AND status <> 'CANCELLED'
  AND scheduled_start <  @end
  AND scheduled_start >  @start - INTERVAL 1 DAY
  AND scheduled_end   >  @start;

EXPLAIN ANALYZE           -- MySQL 8 only; shows actual rows and time
SELECT appointment_id FROM appointment
WHERE room_id = @room AND status <> 'CANCELLED'
  AND scheduled_start <  @end
  AND scheduled_start >  @start - INTERVAL 1 DAY
  AND scheduled_end   >  @start;

-- ---------------------------------------------------------------------
-- Step 4  Forced comparison with the index ignored
-- Observed locally:
--   FK index dropped by InnoDB: type=ALL  key=NULL     rows=10308 (full scan)
--   FK index kept:              type=ref  key=room_id  rows=1187
-- ---------------------------------------------------------------------
EXPLAIN
SELECT appointment_id FROM appointment IGNORE INDEX (idx_appt_room_start)
WHERE room_id = @room AND status <> 'CANCELLED'
  AND scheduled_start <  @end
  AND scheduled_start >  @start - INTERVAL 1 DAY
  AND scheduled_end   >  @start;

-- ---------------------------------------------------------------------
-- Step 5  Why the lower bound matters: without it the index can only
-- bound one side, so it scans every earlier appointment of that room.
-- Observed locally: type=range key=idx_appt_room_start rows=1173
-- (index used, but almost no better than the FK index: 1173 vs 3 rows).
-- ---------------------------------------------------------------------
EXPLAIN
SELECT appointment_id FROM appointment
WHERE room_id = @room AND status <> 'CANCELLED'
  AND scheduled_start < @end
  AND scheduled_end   > @start;

-- ---------------------------------------------------------------------
-- Write-cost note (measured locally, see docs/index_analysis.md):
-- 20,000 inserts in one transaction, best of 3, rolled back:
--   with composite index 0.438 s, with FK index only 0.442 s.
-- No measurable difference at this data size. The index replaces the
-- FK index instead of adding a second one, so the extra cost per INSERT
-- is one slightly wider B-tree entry (4-byte INT + 5-byte DATETIME).
-- An UPDATE that moves an appointment (new start time) must also
-- rewrite the index entry.
-- ---------------------------------------------------------------------
SELECT index_name, stat_value AS pages
FROM mysql.innodb_index_stats
WHERE database_name = 'clinicops' AND table_name = 'appointment'
  AND stat_name = 'size';
