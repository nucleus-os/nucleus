-- Run after notifier-inspector.sql. Pair only unique timer cookies.
-- KAPI notifications can coalesce. A dispatch need not wake a sleeping CPU.
CREATE PERFETTO TABLE nucleus_worker_dispatch AS
WITH work AS (
  SELECT *, lead(id) OVER (PARTITION BY utid ORDER BY ts,id) AS following,
         count(*) OVER (PARTITION BY phase,value_b) AS uses
  FROM nucleus_display_raw WHERE phase IN (21,22)
), queued AS (
  SELECT value_b AS cookie, min(value_a) AS kind, min(ts) AS ts,
         min(value_c) AS irq
  FROM nucleus_display_raw WHERE phase=20 AND value_b!=0
  GROUP BY value_b HAVING count(*)=1
)
SELECT d.id, d.ts, d.utid, d.value_a AS kind, d.value_b AS cookie,
       q.ts AS queued_ts, q.irq AS queued_in_interrupt,
       s.id AS source_id, s.gpu, s.head, s.slot, s.value_a, s.value_b, s.value_c,
       CASE WHEN d.result!=0 THEN 'cancelled'
            WHEN d.value_a=0 THEN 'kapi'
            WHEN s.layer=1 THEN 'ordinary_vblank'
            WHEN s.layer=2 THEN 'raster_semaphore'
            WHEN s.layer=3 THEN 'raster_line'
            WHEN s.layer=4 THEN 'nonstall'
            WHEN s.layer=5 THEN 'flip'
            ELSE 'unclassified' END AS source
FROM work d
LEFT JOIN work s ON s.id=d.following AND s.phase=22 AND d.result=0 AND d.value_a!=0
LEFT JOIN queued q ON d.uses=1 AND q.cookie=d.value_b AND q.kind=d.value_a AND q.ts<=d.ts
WHERE d.phase=21;

SELECT source, kind, count(*) AS dispatches, count(queued_ts) AS paired,
       sum(queued_in_interrupt) AS from_interrupt
FROM nucleus_worker_dispatch GROUP BY source,kind ORDER BY dispatches DESC;
