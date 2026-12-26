-- After notifier-crc.sql. One armedCursorTransitions window on one output.
-- Supply cursor_references(x,y,crc) from the held log, including the origin.
-- Check the initial CRC separately. Each subsequent run needs an ordered
-- move to the same position. Scan from both ends so repeated positions
-- cannot turn an ambiguous match into evidence for a particular commit.
CREATE PERFETTO TABLE nucleus_cursor_moves AS
SELECT row_number() OVER (ORDER BY flip_order) AS move,c.*
FROM nucleus_cursor c CROSS JOIN nucleus_crc_windows w
WHERE c.cursor_start_ns BETWEEN w.armed_ns AND w.stop_ns;

CREATE PERFETTO TABLE nucleus_cursor_changes AS
WITH refs AS (
  SELECT DISTINCT x,y,crc FROM cursor_references
), unique_refs AS (
  SELECT *,count(*) OVER (PARTITION BY crc) AS positions,
         count(*) OVER (PARTITION BY x,y) AS checksums FROM refs
)
SELECT r.segment-1 AS change,r.first_entry,r.entries,r.crc,u.x,u.y
FROM nucleus_crc_runs r LEFT JOIN unique_refs u
  ON u.crc=r.crc AND u.positions=1 AND u.checksums=1;

CREATE PERFETTO TABLE nucleus_cursor_alignment AS
WITH RECURSIVE scan(direction,move,change,matched) AS (
  SELECT 1,0,0,0
  UNION ALL
  SELECT -1,(SELECT count(*)+1 FROM nucleus_cursor_moves),
         (SELECT count(*) FROM nucleus_cursor_changes),0
  UNION ALL
  SELECT s.direction,m.move,coalesce(c.change,s.change),c.change IS NOT NULL
  FROM scan s JOIN nucleus_cursor_moves m ON m.move=s.move+s.direction
  LEFT JOIN nucleus_cursor_changes c ON c.change=s.change+s.direction
    AND c.change>0 AND c.x=m.cursor_x AND c.y=m.cursor_y
), bounds AS (
  SELECT c.*,max(CASE WHEN s.direction=1 THEN s.move END) AS earliest,
         max(CASE WHEN s.direction=-1 THEN s.move END) AS latest
  FROM nucleus_cursor_changes c LEFT JOIN scan s ON s.change=c.change AND s.matched
  WHERE c.change>0 GROUP BY c.change
)
SELECT *,CASE WHEN count(earliest) OVER ()<>count(*) OVER ()
                OR count(latest) OVER ()<>count(*) OVER () THEN 'incomplete'
              WHEN earliest<>latest THEN 'ambiguous'
              ELSE 'unique' END AS attribution
FROM bounds;

-- Compare order only after validating the live CRC prefix and tick
-- continuity. The first active line after the CPU store is a hypothesis,
-- not a hardware latch observation. Leave unobserved writes in the stream.
CREATE PERFETTO VIEW nucleus_cursor_intervals AS
WITH writes AS (
  SELECT m.move,m.cursor_x,m.cursor_y,c.position_match,a.first_entry,
         d.cal_after_ns AS store_end_ns,
         (SELECT min(t.tick_sequence) FROM nucleus_raster_ticks t
          JOIN nucleus_raster_calibration k ON k.id=t.id
          WHERE t.gpu=d.gpu AND t.repetitions=1
            AND t.head=(SELECT min(l.value_c) FROM nucleus_crc_live l
                        WHERE l.gpu=d.gpu AND l.head=d.head AND l.errors=0
                        HAVING count(DISTINCT l.value_c)=1)
            AND k.diagnosis='tracking' AND t.active_raw_ns>d.cal_after_ns
            AND t.active_raw_ns-d.cal_after_ns<2*m.period_ns) AS following_tick
  FROM nucleus_cursor_moves m JOIN nucleus_cursor_calls c USING(flip_id)
  LEFT JOIN nucleus_call_steps d ON c.position_match='matched' AND c.gpu=d.gpu
    AND c.utid=d.utid AND c.attempt=d.attempt AND d.phase=33
  LEFT JOIN nucleus_cursor_alignment a ON a.attribution='unique' AND a.earliest=m.move
)
SELECT *,lead(following_tick) OVER (ORDER BY move) AS next_move_tick FROM writes;

SELECT attribution,count(*) AS changes FROM nucleus_cursor_alignment GROUP BY attribution;
SELECT m.move,m.cursor_x,m.cursor_y,m.received_ns-m.cursor_start_ns AS elapsed_ns,
       a.first_entry,a.entries
FROM nucleus_cursor_moves m LEFT JOIN nucleus_cursor_alignment a
  ON a.attribution='unique' AND a.earliest=m.move
ORDER BY m.move;
