-- Fixed 120 Hz, single primary layer. Load frame-inspector.sql and
-- notifier-inspector.sql first. Compare changes within observation windows,
-- without assigning callbacks to images. Historical display.commit records
-- lack generation, so require a unique output/submission key across the process.
WITH commits AS MATERIALIZED (
  SELECT upid, output, submission, min(id) AS id
  FROM nucleus_events WHERE name = 'display.commit'
  GROUP BY upid, output, submission HAVING count(*) = 1
), windows AS MATERIALIZED (
  SELECT d.*, n.gpu, n.head, n.layer, n.slot AS armed, n.mono_ns AS arm_ns,
         c.enter_ns, c.exit_ns, p.fb, p.plane, p.fence_context, p.fence_seqno
  FROM nucleus_refresh d
  JOIN commits e USING (upid, output, submission)
  JOIN nucleus_spans s ON s.id = e.id
  JOIN nucleus_notifier_samples n ON n.utid = s.utid AND n.phase = 5
    AND n.ts BETWEEN s.ts AND s.ts + s.dur
  JOIN nucleus_display_calls c ON c.gpu = n.gpu AND c.utid = n.utid AND c.attempt = n.attempt
  JOIN (SELECT * FROM nucleus_display_raw WHERE phase = 4) p ON p.gpu = n.gpu AND p.utid = n.utid AND p.attempt = n.attempt
    AND p.head = n.head AND p.layer = n.layer AND p.crtc = d.crtc
  WHERE c.disposition = 'applied' AND c.planes = 1 AND c.arms = 1 AND c.disables = 0
    AND c.exit_ns <= d.accepted_ns AND d.vrr = 0 AND d.period_ns = 8333333
), samples AS (
  SELECT w.*, b.id AS observation, b.slot AS observed, b.raw_timer, b.quality,
         b.timer_delta, b.present_count, b.mono_ns AS callback_ns,
         count(*) OVER (PARTITION BY b.id) AS windows_seen
  FROM windows w JOIN nucleus_notifier_samples b USING (gpu, head, layer)
  WHERE b.phase = 9 AND b.mono_ns BETWEEN w.arm_ns AND w.received_ns
), paired AS (
  SELECT upid, output, generation, submission, gpu, head, layer, plane,
         flip_order, armed, timing, raw_ns, enter_ns, arm_ns, received_ns,
         max(CASE WHEN timer_delta > 0 THEN raw_timer END) AS timer,
         max(CASE WHEN timer_delta > 0 THEN present_count END) AS pc,
         max(CASE WHEN timer_delta > 0 THEN observed END) AS changed
  FROM samples
  GROUP BY upid, output, generation, submission, gpu, head, layer, plane,
           flip_order, armed, timing, raw_ns, enter_ns, arm_ns, received_ns
  HAVING count(*) = 2 AND count(DISTINCT observed) = 2 AND max(windows_seen) = 1
    AND sum(quality = 'stable_finished') = 2
    AND sum(timer_delta > 0) = 1 AND sum(timer_delta = 0) = 1
), intervals AS (
  SELECT *,
         CASE WHEN lead(flip_order) OVER w = flip_order + 1
              AND lead(arm_ns) OVER w > received_ns AND lead(armed) OVER w = changed
              THEN lead(timer) OVER w - timer END AS forward_ns,
         CASE WHEN lag(flip_order) OVER w = flip_order - 1
              THEN timer - lag(timer) OVER w END AS backward_ns
  FROM paired
  WINDOW w AS (PARTITION BY upid, output, generation, gpu, head, layer, plane ORDER BY flip_order)
)
SELECT count(*) AS flips, sum(changed != armed) AS opposite,
       sum(raw_ns < enter_ns) AS before_ioctl, count(forward_ns) AS comparisons,
       sum(pc = min(255, round(forward_ns * 120 / 1e9))) AS forward_matches,
       sum(pc = min(255, round(backward_ns * 120 / 1e9))) AS backward_matches,
       sum(pc = 255 AND forward_ns > 255 * 1e9 / 120) AS saturated,
       max(abs(3 * forward_ns - round(forward_ns * 120 / 1e9) * 25000000)) / 3.0 AS max_residual_ns
FROM intervals;
