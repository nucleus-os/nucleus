-- Inspect observations from nucleus/nucleus_display. No callback is assigned
-- to a framebuffer. ts is trace time, mono_ns is kernel monotonic time and
-- the notifier timer stays in its own clock domain.
CREATE PERFETTO TABLE nucleus_display_raw AS
WITH decoded AS (
SELECT id, ts, utid,
       extract_arg(arg_set_id, 'mono_ns') AS mono_ns,
       extract_arg(arg_set_id, 'phase') AS phase,
       extract_arg(arg_set_id, 'gpu') AS gpu,
       extract_arg(arg_set_id, 'head') AS head,
       extract_arg(arg_set_id, 'layer') AS layer,
       extract_arg(arg_set_id, 'crtc') AS crtc,
       extract_arg(arg_set_id, 'plane') AS plane,
       extract_arg(arg_set_id, 'fb') AS fb,
       extract_arg(arg_set_id, 'slot') AS slot,
       extract_arg(arg_set_id, 'result') AS result,
       extract_arg(arg_set_id, 'fence_context') AS fence_context,
       extract_arg(arg_set_id, 'fence_seqno') AS fence_seqno,
       extract_arg(arg_set_id, 'apply_id') AS apply_id,
       extract_arg(arg_set_id, 'layer_timer') AS layer_timer,
       extract_arg(arg_set_id, 'raster_timer') AS raster_timer,
       extract_arg(arg_set_id, 'active_raw_ns') AS active_raw_ns,
       extract_arg(arg_set_id, 'sample_raw_ns') AS sample_raw_ns,
       extract_arg(arg_set_id, 'trigger_line') AS trigger_line,
       extract_arg(arg_set_id, 'blank_start') AS blank_start,
       extract_arg(arg_set_id, 'blank_end') AS blank_end,
       extract_arg(arg_set_id, 'htotal') AS htotal,
       extract_arg(arg_set_id, 'vtotal') AS vtotal,
       extract_arg(arg_set_id, 'pixel_hz') AS pixel_hz,
       extract_arg(arg_set_id, 'to_active_ns') AS to_active_ns,
       extract_arg(arg_set_id, 'cal_gpu_ns') AS cal_gpu_ns,
       extract_arg(arg_set_id, 'cal_cpu_raw_ns') AS cal_cpu_raw_ns,
       extract_arg(arg_set_id, 'cal_before_ns') AS cal_before_ns,
       extract_arg(arg_set_id, 'cal_after_ns') AS cal_after_ns,
       extract_arg(arg_set_id, 'gpu_span_ns') AS gpu_span_ns,
       extract_arg(arg_set_id, 'cpu_span_ns') AS cpu_span_ns,
       extract_arg(arg_set_id, 'clock_error_ns') AS clock_error_ns,
       extract_arg(arg_set_id, 'projected_raw_ns') AS projected_raw_ns,
       extract_arg(arg_set_id, 'clock_state') AS clock_state,
       extract_arg(arg_set_id, 'cal_reason') AS cal_reason,
       extract_arg(arg_set_id, 'drm_pipe') AS drm_pipe,
       extract_arg(arg_set_id, 'drm_frame_ns') AS drm_frame_ns,
       extract_arg(arg_set_id, 'drm_line_ns') AS drm_line_ns,
       extract_arg(arg_set_id, 'drm_counter_mask') AS drm_counter_mask,
       extract_arg(arg_set_id, 'drm_counter_hook') AS drm_counter_hook,
       extract_arg(arg_set_id, 'drm_inmodeset') AS drm_inmodeset,
       extract_arg(arg_set_id, 'drm_offered_ns') AS drm_offered_ns,
       extract_arg(arg_set_id, 'drm_before') AS drm_before,
       extract_arg(arg_set_id, 'drm_after') AS drm_after,
       extract_arg(arg_set_id, 'drm_stored_ns') AS drm_stored_ns,
       extract_arg(arg_set_id, 'drm_previous_ns') AS drm_previous_ns,
       extract_arg(arg_set_id, 'drm_first') AS drm_first,
       extract_arg(arg_set_id, 'probe') AS probe,
       extract_arg(arg_set_id, 'sample_index') AS sample_index,
       extract_arg(arg_set_id, 'value_a') AS value_a,
       extract_arg(arg_set_id, 'value_b') AS value_b,
       extract_arg(arg_set_id, 'value_c') AS value_c,
       extract_arg(arg_set_id, 'state0') AS state0,
       extract_arg(arg_set_id, 'low0') AS low0,
       extract_arg(arg_set_id, 'high0') AS high0,
       extract_arg(arg_set_id, 'state1') AS state1,
       extract_arg(arg_set_id, 'low1') AS low1,
       extract_arg(arg_set_id, 'high1') AS high1
FROM ftrace_event WHERE name = 'nucleus_display'
)
SELECT *, CASE WHEN phase BETWEEN 1 AND 8 OR phase = 10 THEN sum(phase = 1) OVER (
  PARTITION BY gpu, utid ORDER BY ts, id ROWS UNBOUNDED PRECEDING
) END AS attempt
FROM decoded;

-- Only a synchronous apply inside a complete atomic ioctl has a call context.
-- An apply can fail even when the ioctl later returns zero.
CREATE PERFETTO TABLE nucleus_display_calls AS
SELECT gpu, utid, attempt,
       min(CASE WHEN phase = 1 THEN mono_ns END) AS enter_ns,
       min(CASE WHEN phase = 3 THEN mono_ns END) AS apply_ns,
       min(CASE WHEN phase IN (7, 8) THEN mono_ns END) AS decision_ns,
       min(CASE WHEN phase = 2 THEN mono_ns END) AS exit_ns,
       min(CASE WHEN phase = 2 THEN result END) AS ioctl_result,
       sum(phase = 4) AS planes, sum(phase = 5) AS arms,
       sum(phase = 6) AS disables,
       CASE
         WHEN sum(phase = 1) != 1 OR sum(phase = 2) != 1 THEN 'incomplete'
         WHEN sum(phase = 8 OR (phase = 2 AND result != 0)) > 0 THEN 'rejected'
         WHEN sum(phase = 3) = 0 AND sum(phase >= 4) = 0 THEN 'no_apply'
         WHEN sum(phase = 3) = 1 AND sum(phase = 7) = 1
           AND min(CASE WHEN phase = 2 THEN result END) = 0
           AND min(CASE WHEN phase = 3 THEN id END)
             < min(CASE WHEN phase = 7 THEN id END)
           AND max(CASE WHEN phase != 2 THEN id END)
             < min(CASE WHEN phase = 2 THEN id END) THEN 'applied'
         ELSE 'ambiguous'
       END AS disposition
FROM nucleus_display_raw WHERE attempt IS NOT NULL GROUP BY gpu, utid, attempt;

-- Candidate 21 diagnostics belong only to the enclosing ioctl on this
-- thread. Preserve duplicate counts and every timed or untimed window.
CREATE PERFETTO VIEW nucleus_call_steps AS
SELECT c.gpu,c.utid,c.attempt,c.disposition,c.enter_ns,c.apply_ns,c.exit_ns,
       d.phase,d.head,d.mono_ns,d.cal_cpu_raw_ns,d.cal_before_ns,d.cal_after_ns,
       d.cal_gpu_ns,d.layer_timer,d.value_a,d.value_b,d.sample_index,d.result,d.raster_timer,
       d.apply_id,d.projected_raw_ns,d.clock_error_ns,d.clock_state,
       d.probe,d.value_c,d.active_raw_ns,
       count(*) OVER (PARTITION BY c.gpu,c.utid,c.attempt,d.phase) AS copies
FROM nucleus_display_calls c JOIN nucleus_display_raw d
  ON d.gpu=c.gpu AND d.utid=c.utid AND d.mono_ns BETWEEN c.enter_ns AND c.exit_ns
WHERE d.phase BETWEEN 30 AND 37;

-- The two differences below are CPU raw intervals. The store can be
-- posted. Neither the store nor the ioctl exit establishes visibility.
CREATE PERFETTO VIEW nucleus_cursor_writes AS
SELECT p.gpu,p.utid,p.attempt,p.disposition,p.copies,p.enter_ns,p.exit_ns,
       b.mono_ns-a.mono_ns AS check_ns,p.apply_ns-r.mono_ns AS prepare_ns,
       p.cal_before_ns-p.cal_cpu_raw_ns AS before_update_ns,
       p.cal_after_ns-p.cal_before_ns AS store_ns,
       CASE WHEN p.value_a>=32768 THEN p.value_a-65536 ELSE p.value_a END AS x,
       CASE WHEN p.value_b>=32768 THEN p.value_b-65536 ELSE p.value_b END AS y
FROM nucleus_call_steps p
LEFT JOIN nucleus_call_steps a ON a.gpu=p.gpu AND a.utid=p.utid AND a.attempt=p.attempt
  AND a.phase=30 AND a.copies=1
LEFT JOIN nucleus_call_steps b ON b.gpu=p.gpu AND b.utid=p.utid AND b.attempt=p.attempt
  AND b.phase=31 AND b.copies=1
LEFT JOIN nucleus_call_steps r ON r.gpu=p.gpu AND r.utid=p.utid AND r.attempt=p.attempt
  AND r.phase=32 AND r.copies=1
WHERE p.phase=33;

-- Retain missing writes and ambiguous calls. Never assign a nearby
-- primary's cursor update to a cursor-only submission.
CREATE PERFETTO VIEW nucleus_cursor_calls AS
WITH matches AS (
  SELECT c.*,w.gpu,w.utid,w.attempt,w.disposition,w.copies,w.x,w.y,
         w.check_ns,w.prepare_ns,w.before_update_ns,w.store_ns,
         w.enter_ns-c.cursor_start_ns AS entry_ns,w.exit_ns-w.enter_ns AS ioctl_ns,
         c.received_ns-w.exit_ns AS after_exit_ns,
         count(w.attempt) OVER (PARTITION BY c.flip_id) AS writes
  FROM nucleus_cursor c JOIN nucleus_spans s ON s.id=c.flip_id
  LEFT JOIN nucleus_cursor_writes w ON w.utid=s.utid
    AND w.enter_ns>=c.cursor_start_ns AND w.exit_ns<=c.received_ns
)
SELECT *,CASE WHEN writes=0 THEN 'missing'
              WHEN writes<>1 OR copies<>1 THEN 'ambiguous'
              WHEN disposition<>'applied' THEN 'not applied'
              WHEN cursor_x IS NULL OR cursor_y IS NULL THEN 'no position'
              WHEN x IS NOT cursor_x OR y IS NOT cursor_y THEN 'mismatch'
              ELSE 'matched' END AS position_match
FROM matches;

-- Count provisional arms, including rejected attempts. A callback snapshots
-- BOTH slots. Its ordinal only counts prior attempts on that slot, even if
-- a callback for an older attempt arrives after reuse.
CREATE PERFETTO TABLE nucleus_notifier_samples AS
WITH samples AS (
  SELECT *,
         sum(phase = 5) OVER (
           PARTITION BY gpu, head, layer, slot ORDER BY ts, id ROWS UNBOUNDED PRECEDING
         ) AS arms_seen,
         (state0 >> 30) & 3 AS status, state0 & 255 AS present_count,
         CASE
           WHEN state0 IS NULL OR low0 IS NULL OR high0 IS NULL OR
                state1 IS NULL OR low1 IS NULL OR high1 IS NULL THEN 'missing'
           WHEN state0 != state1 OR low0 != low1 OR high0 != high1 THEN 'changing'
           WHEN ((state0 >> 30) & 3) = 0 THEN 'not_begun'
           WHEN ((state0 >> 30) & 3) = 3 THEN 'reserved'
           WHEN low0 = 1 OR high0 = 0 THEN 'sentinel'
           WHEN ((state0 >> 30) & 3) = 1 THEN 'stable_begun'
           ELSE 'stable_finished'
         END AS quality
  FROM nucleus_display_raw WHERE phase IN (5, 9, 10, 11)
), timers AS (
  SELECT *, CASE WHEN quality IN ('stable_begun', 'stable_finished')
                 THEN (high0 << 32) | low0 END AS raw_timer
  FROM samples
)
-- Preserve arm-to-callback comparisons even when an intervening raster
-- sample has already observed the write.
SELECT *, CASE WHEN phase IN (5, 9) THEN raw_timer - lag(raw_timer) OVER (
  PARTITION BY gpu, head, layer, slot, phase IN (5, 9) ORDER BY ts, id
) END AS timer_delta
FROM timers;

SELECT (SELECT count(*) FROM nucleus_display_raw) AS events,
       (SELECT count(*) FROM nucleus_display_calls WHERE disposition = 'applied') AS applied,
       count(*) AS callback_slots,
       count(CASE WHEN quality = 'stable_finished' THEN 1 END) AS stable_finished_slots,
       count(CASE WHEN arms_seen > 1 THEN 1 END) AS slots_after_reuse
FROM nucleus_notifier_samples WHERE phase = 9;
