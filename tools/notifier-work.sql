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

-- One ordinary callback can service multiple controls. Only the refresh,
-- wait and release paths execute inside it. Retain unmatched events so a
-- partial trace cannot silently turn a missing observation into a zero.
CREATE PERFETTO TABLE nucleus_sem_activity AS
WITH events AS (
  SELECT *, max(CASE WHEN phase=21 THEN id END) OVER (
    PARTITION BY utid ORDER BY id ROWS UNBOUNDED PRECEDING
  ) AS dispatch
  FROM nucleus_display_raw WHERE phase IN (21,26)
)
SELECT e.id,e.ts,e.mono_ns,e.gpu,e.head,e.slot,e.value_a AS control_id,
       e.value_b AS opener_pid,e.value_c AS client_type,d.id AS dispatch_id,
       CASE e.result WHEN 1 THEN 'register' WHEN 2 THEN 'refresh'
            WHEN 3 THEN 'wait' WHEN 4 THEN 'release' WHEN 5 THEN 'accelerate'
            WHEN 6 THEN 'remove' ELSE 'unknown' END AS action
FROM events e LEFT JOIN nucleus_worker_dispatch d
  ON e.result IN (2,3,4) AND e.dispatch=d.id AND d.source='ordinary_vblank'
  AND d.source_id<e.id AND d.gpu=e.gpu AND d.head=e.head AND d.slot=e.slot
WHERE e.phase=26;

SELECT gpu,head,slot,control_id,opener_pid,client_type,action,count(*) AS observations,
       count(DISTINCT dispatch_id) AS callbacks
FROM nucleus_sem_activity
GROUP BY gpu,head,slot,control_id,opener_pid,client_type,action;

-- Source 1 is emitted before the active-head check. Keep teardown
-- dispatches with NV_INVALID_HEAD separate from mapped observations.
WITH activity AS (
  SELECT dispatch_id,count(DISTINCT control_id) AS controls,count(*) AS observations
  FROM nucleus_sem_activity WHERE dispatch_id IS NOT NULL GROUP BY dispatch_id
)
SELECT d.gpu,d.head,d.slot,count(*) AS subscribed_callbacks,
       sum(a.dispatch_id IS NULL) AS missing_activity,
       sum(coalesce(a.controls!=a.observations,0)) AS repeated_controls
FROM nucleus_worker_dispatch d LEFT JOIN activity a ON a.dispatch_id=d.id
WHERE d.source='ordinary_vblank' AND d.value_a>0
GROUP BY d.gpu,d.head,d.slot;
