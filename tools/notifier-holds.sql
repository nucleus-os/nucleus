-- Load notifier-inspector.sql first. Observe the armed primary slot until
-- the next attempt. Do not infer presentation from a completed ioctl.
CREATE PERFETTO TABLE nucleus_notifier_holds AS
WITH boundaries AS (
  -- Retain failures, disables and out-of-ioctl arms as hard boundaries.
  SELECT r.id, r.gpu, r.head, r.layer, r.slot, r.mono_ns AS arm_ns,
         r.utid, r.attempt, r.phase, r.disposition, r.exit_ns,
         lead(r.mono_ns) OVER w AS next_ns,
         lead(r.utid) OVER w AS next_utid,
         lead(r.attempt) OVER w AS next_attempt,
         lead(r.slot) OVER w AS next_slot,
         lead(r.phase) OVER w AS next_phase,
         lead(r.disposition) OVER w AS next_result,
         lead(r.exit_ns) OVER w AS next_exit_ns,
         lead(r.mono_ns, 2) OVER w AS reuse_ns
  FROM (
    SELECT d.*, a.disposition, a.exit_ns
    FROM nucleus_display_raw d LEFT JOIN nucleus_display_calls a USING (gpu, utid, attempt)
    WHERE d.phase IN (5, 6) AND d.layer = 0
  ) r
  WINDOW w AS (PARTITION BY r.gpu, r.head, r.layer ORDER BY r.ts, r.id)
), arms AS MATERIALIZED (
  SELECT b.*, s.raw_timer AS baseline, s.quality AS baseline_quality
  FROM boundaries b JOIN nucleus_notifier_samples s USING (id)
  WHERE b.phase = 5 AND b.disposition = 'applied' AND b.exit_ns >= b.arm_ns
), finished AS (
  -- Compare only a single later callback before the following attempt.
  -- A delayed callback can still be ambiguous. Never label it with an image.
  SELECT a.id, max(s.raw_timer) AS later_timer
  FROM arms a JOIN nucleus_notifier_samples s USING (gpu, head, layer, slot)
  WHERE a.next_phase = 5 AND a.next_slot != a.slot AND a.next_result = 'applied'
    AND s.phase = 9 AND s.mono_ns >= a.next_exit_ns AND s.mono_ns < a.reuse_ns
  GROUP BY a.id HAVING count(*) = 1 AND min(s.quality) = 'stable_finished'
), rasters AS (
  SELECT gpu, head, raster_timer, count(*) = 2 AND count(DISTINCT slot) = 2
    AND min(slot) = 0 AND max(slot) = 1 AND count(active_raw_ns) = 2
    AND min(active_raw_ns) = max(active_raw_ns) AND min(active_raw_ns) > 0 AS paired
  FROM nucleus_notifier_samples WHERE phase = 11 AND raster_timer > 0
  GROUP BY gpu, head, raster_timer
)
SELECT a.gpu, a.head, a.layer, a.slot, a.id AS arm_id, a.utid, a.attempt,
       a.arm_ns, a.exit_ns, a.next_ns, a.baseline, a.baseline_quality,
       a.next_phase, a.next_result, a.next_slot, s.id AS sample_id, s.mono_ns, s.phase, s.quality, s.status, s.raw_timer,
       s.raster_timer, s.active_raw_ns, r.paired, f.later_timer,
       CASE WHEN s.mono_ns < a.exit_ns THEN 'in_ioctl'
            WHEN s.phase = 9 THEN 'callback'
            WHEN s.phase = 10 AND s.utid = a.next_utid AND s.attempt = a.next_attempt
              THEN CASE WHEN a.next_phase = 6 THEN 'before_disable' ELSE 'before_replacement' END
            WHEN s.phase = 10 THEN 'ambiguous_peer'
            WHEN s.phase = 11 AND r.paired THEN 'raster'
            ELSE 'ambiguous_raster' END AS source,
       CASE WHEN s.quality = 'stable_begun' AND a.baseline_quality = 'stable_finished'
                 AND s.raw_timer > a.baseline
                 AND (s.phase = 9 OR (s.phase = 11 AND r.paired)
                      OR (s.phase = 10 AND s.utid = a.next_utid AND s.attempt = a.next_attempt))
            THEN 1 ELSE 0 END AS advanced_begun
FROM arms a JOIN nucleus_notifier_samples s USING (gpu, head, layer, slot)
LEFT JOIN finished f ON f.id = a.id
LEFT JOIN rasters r ON r.gpu = s.gpu AND r.head = s.head AND r.raster_timer = s.raster_timer
WHERE s.phase IN (9, 10, 11) AND s.mono_ns > a.arm_ns AND s.mono_ns < a.next_ns;

SELECT source, quality, count(*) AS samples, count(DISTINCT arm_id) AS arms,
       sum(raw_timer = baseline) AS unchanged,
       sum(advanced_begun) AS advanced,
       sum(CASE WHEN advanced_begun THEN raw_timer = later_timer END) AS same_as_later,
       sum(CASE WHEN advanced_begun THEN raw_timer != later_timer END) AS differs_from_later
FROM nucleus_notifier_holds GROUP BY source, quality ORDER BY source, quality;
