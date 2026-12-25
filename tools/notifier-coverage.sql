-- Load frame-inspector.sql, notifier-inspector.sql and notifier-holds.sql.
-- Single active CRTC at DRM index 0. Count observation opportunities
-- independently of whether the notifier provider actually captured them.
CREATE PERFETTO TABLE nucleus_primary_intervals AS
WITH commits AS MATERIALIZED (
  SELECT s.upid, e.output, e.submission, a.id AS arm_id, a.gpu, a.head,
         a.mono_ns AS arm_ns, c.exit_ns,
         lead(a.mono_ns) OVER (PARTITION BY s.upid, e.output, a.gpu, a.head ORDER BY s.ts) AS next_ns
  FROM nucleus_events e JOIN nucleus_spans s USING (id, upid)
  JOIN nucleus_notifier_samples a ON a.phase = 5 AND a.layer = 0 AND a.utid = s.utid
    AND a.ts BETWEEN s.ts AND s.ts + s.dur
  JOIN nucleus_display_calls c ON c.gpu = a.gpu AND c.utid = a.utid AND c.attempt = a.attempt
  WHERE e.name = 'display.commit' AND c.disposition = 'applied' AND c.arms = 1
), receipts AS (
  SELECT upid, output, submission, min(received_ns) AS received_ns
  FROM nucleus_refresh GROUP BY upid, output, submission HAVING count(*) = 1
), ticks AS MATERIALIZED (
  SELECT to_monotonic(ts) AS tick FROM ftrace_event
  WHERE name = 'drm_vblank_event' AND extract_arg(arg_set_id, 'crtc') = 0
)
SELECT c.*, received_ns, next_ns - arm_ns AS duration_ns,
       count(tick) AS ticks, count(CASE WHEN tick > received_ns THEN 1 END) AS after_receipt,
       max(tick) - exit_ns AS last_tick_ns
FROM commits c JOIN receipts USING (upid, output, submission)
LEFT JOIN ticks ON tick BETWEEN exit_ns AND next_ns
WHERE next_ns IS NOT NULL GROUP BY arm_id;

WITH seen AS (
  SELECT arm_id, next_ns,
         max(source = 'raster') AS raster,
         max(source = 'before_replacement') AS peer,
         max(advanced_begun) AS advanced,
         max(advanced_begun AND raw_timer = later_timer) AS corroborated
  FROM nucleus_notifier_holds GROUP BY arm_id, next_ns
)
SELECT CASE WHEN duration_ns > 7000000000 THEN 'over 7 s'
            WHEN duration_ns > 100000000 THEN '100 ms to 7 s'
            ELSE 'up to 100 ms' END AS duration,
       count(*) AS intervals, sum(ticks > 0) AS tick_coverage,
       sum(after_receipt > 0) AS after_receipt_coverage,
       min(last_tick_ns) AS earliest_last_tick_ns, max(last_tick_ns) AS latest_last_tick_ns,
       sum(coalesce(raster, 0)) AS raster_coverage, sum(coalesce(peer, 0)) AS peer_coverage,
       sum(coalesce(advanced, 0)) AS advanced_begun, sum(coalesce(corroborated, 0)) AS later_match
FROM nucleus_primary_intervals LEFT JOIN seen USING (arm_id, next_ns)
GROUP BY 1 ORDER BY min(duration_ns);
