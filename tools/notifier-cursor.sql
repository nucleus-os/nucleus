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

SELECT attribution,count(*) AS changes FROM nucleus_cursor_alignment GROUP BY attribution;
SELECT m.move,m.cursor_x,m.cursor_y,m.received_ns-m.cursor_start_ns AS elapsed_ns,
       a.first_entry,a.entries
FROM nucleus_cursor_moves m LEFT JOIN nucleus_cursor_alignment a
  ON a.attribution='unique' AND a.earliest=m.move
ORDER BY m.move;
