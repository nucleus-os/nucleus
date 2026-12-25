-- Load notifier-start.sql and its prerequisites first. Require a unique
-- reported tick and a unique consecutive successor. Keep the observation
-- on that successor separate from any later observation of the same slot.
CREATE PERFETTO TABLE nucleus_successor_samples AS
SELECT a.upid, a.output, a.submission, a.id AS arm_id, a.slot, a.timing,
       s.quality, s.raw_timer, a.baseline, a.finish_timer, a.begun_timer,
       t.raster_timer, t.tick_ns AS active_ns, s.mono_ns AS sample_ns,
       a.received_ns, a.first_seen_ns
FROM nucleus_notifier_starts a
JOIN nucleus_raster_ticks t ON t.gpu=a.gpu AND t.head=a.head
  AND t.tick_sequence=a.raw_sequence+1 AND t.tick_ns=a.next_active_ns
JOIN nucleus_notifier_samples s ON s.gpu=a.gpu AND s.head=a.head
  AND s.layer=a.layer AND s.slot=a.slot AND s.raster_timer=t.raster_timer
WHERE s.phase=11 AND t.repetitions=1 AND a.reported_raster IS NOT NULL
  AND s.mono_ns>a.exit_ns AND s.mono_ns<a.end_ns;

-- A successful ioctl can mask a timeout. Report primary detach chronology
-- until the next plane request (even a rejected one). Slot zero counts one
-- sample per callback. Neither proximity nor order implies ownership.
CREATE PERFETTO TABLE nucleus_primary_detach AS
WITH planes AS (
  SELECT *, lead(id) OVER (PARTITION BY gpu,head,layer ORDER BY id) AS next_plane
  FROM nucleus_display_raw WHERE phase=4 AND layer=0
), boundaries AS (
  SELECT p.id,p.gpu,p.head,p.crtc,p.plane,p.utid,p.next_plane,
         c.disposition,c.decision_ns,c.exit_ns,p.ts AS detach_ts,e.ts AS return_ts
  FROM planes p JOIN nucleus_display_calls c USING (gpu,utid,attempt)
  LEFT JOIN nucleus_display_raw e ON e.gpu=p.gpu AND e.utid=p.utid
    AND e.attempt=p.attempt AND e.phase=2 AND e.mono_ns=c.exit_ns
  WHERE p.fb=0
)
SELECT b.*, b.exit_ns-b.decision_ns AS decision_to_exit_ns,
       count(r.id) AS callbacks,
       min(r.mono_ns)-b.exit_ns AS first_callback_from_exit_ns
FROM boundaries b LEFT JOIN nucleus_display_raw r
  ON r.gpu=b.gpu AND r.head=b.head AND r.layer=0 AND r.phase=9 AND r.slot=0
  AND r.id>b.id AND (b.next_plane IS NULL OR r.id<b.next_plane)
GROUP BY b.id;

-- Blank-start captures only. Reproduce the original fixed-mode calculation.
-- Reject unrelated modes or transformed timings before applying this bound.
CREATE PERFETTO FUNCTION nucleus_raster_lead(
  htotal LONG, vtotal LONG, visible LONG, pixel_hz LONG
)
RETURNS TABLE (
  samples LONG, offsets LONG, min_lead_ns LONG, max_lead_ns LONG,
  nominal_ns LONG, beyond_nominal LONG
) AS
WITH leads AS (
  SELECT t.tick_ns-s.mono_ns AS lead_ns, t.raster_timer-t.active_raw_ns AS delta,
         ($vtotal-$visible+1) * (($htotal * 1000000000) / $pixel_hz) AS blank_ns
  FROM nucleus_raster_ticks t JOIN nucleus_notifier_samples s USING (id)
  WHERE t.repetitions=1 AND s.trigger_line IS NULL
)
SELECT count(*) AS samples, count(DISTINCT delta) AS offsets,
       min(lead_ns) AS min_lead_ns, max(lead_ns) AS max_lead_ns,
       max(blank_ns) AS nominal_ns, sum(lead_ns>blank_ns) AS beyond_nominal
FROM leads;

-- One row per paired DRM delivery, retaining repeat readings separately.
-- Check the GPU trigger in raw time before considering the DRM clock.
CREATE PERFETTO TABLE nucleus_raster_calibration AS
WITH readings AS (
  SELECT s.*, t.repetitions, t.tick_ns,
         s.cal_after_ns-s.cal_before_ns AS window_ns,
         s.sample_raw_ns-s.cal_cpu_raw_ns AS age_ns,
         s.raster_timer-s.cal_gpu_ns+s.cal_cpu_raw_ns AS trigger_raw_ns,
         s.cal_cpu_raw_ns + (s.raster_timer-s.cal_gpu_ns) -
           ((s.raster_timer-s.cal_gpu_ns)*(s.gpu_span_ns-s.cpu_span_ns))/s.gpu_span_ns
           AS fitted_raw_ns,
         (s.blank_end+1-s.trigger_line)*((s.htotal*1000000000)/s.pixel_hz) AS expected_ns
  FROM nucleus_raster_ticks t JOIN nucleus_notifier_samples s USING (id)
)
SELECT id, gpu, head, raster_timer, repetitions, htotal, vtotal, pixel_hz,
       blank_start, blank_end, trigger_line, expected_ns, to_active_ns,
       cal_gpu_ns, cal_cpu_raw_ns, window_ns, age_ns,
       clock_state, gpu_span_ns, cpu_span_ns, clock_error_ns,
       CASE WHEN cal_gpu_ns>0 THEN trigger_raw_ns-sample_raw_ns END AS future_ns,
       CASE WHEN cal_gpu_ns>0 THEN raster_timer-cal_gpu_ns+cal_before_ns-sample_raw_ns
         END AS earliest_future_ns,
       CASE WHEN projected_raw_ns>0 THEN projected_raw_ns-sample_raw_ns END AS projection_lead_ns,
       CASE WHEN active_raw_ns>0 THEN (tick_ns-mono_ns)-(active_raw_ns-sample_raw_ns)
         END AS clock_delta_ns,
       CASE
         WHEN trigger_line IS NULL OR blank_start IS NULL OR blank_end IS NULL
           OR htotal IS NULL OR vtotal IS NULL OR pixel_hz IS NULL OR to_active_ns IS NULL
           OR cal_before_ns IS NULL OR cal_after_ns IS NULL OR cal_cpu_raw_ns IS NULL
           OR cal_gpu_ns IS NULL OR sample_raw_ns IS NULL THEN 'missing'
         WHEN htotal<=0 OR pixel_hz<=0 OR blank_start>=vtotal OR blank_end>=blank_start
           OR trigger_line!=min(1,blank_end) OR expected_ns!=to_active_ns THEN 'timing'
         WHEN clock_state IS NOT NULL AND (gpu_span_ns IS NULL OR cpu_span_ns IS NULL
           OR clock_error_ns IS NULL OR projected_raw_ns IS NULL) THEN 'missing'
         WHEN clock_state!=7 AND active_raw_ns!=0 THEN 'unexpected_hardware_time'
         WHEN clock_state=1 THEN 'invalid'
         WHEN cal_cpu_raw_ns NOT BETWEEN cal_before_ns AND cal_after_ns
           OR cal_after_ns>sample_raw_ns OR cal_gpu_ns=0 THEN 'calibration'
         WHEN clock_state=2 THEN 'warming'
         WHEN clock_state=3 THEN 'expired'
         WHEN clock_state=4 THEN 'uncertain'
         WHEN clock_state=5 THEN 'discontinuity'
         WHEN clock_state=6 THEN 'future_rejected'
         WHEN clock_state=7 AND (gpu_span_ns<=0 OR cpu_span_ns<=0 OR clock_error_ns<=0
           OR clock_error_ns>250000 OR fitted_raw_ns!=projected_raw_ns
           OR projected_raw_ns>sample_raw_ns OR projected_raw_ns+to_active_ns!=active_raw_ns)
           THEN 'conversion'
         WHEN clock_state=7 THEN 'tracking'
         WHEN clock_state IS NOT NULL THEN 'unknown'
         WHEN trigger_raw_ns+to_active_ns!=active_raw_ns THEN 'conversion'
         WHEN raster_timer-cal_gpu_ns+cal_before_ns>sample_raw_ns THEN 'outside_window'
         WHEN trigger_raw_ns>sample_raw_ns THEN 'future'
         ELSE 'ordered'
       END AS diagnosis
FROM readings;

-- Diagnostic replay for pre-rate captures only. Estimate the
-- raw clock rate from the last two observed RM samples only. Subtract the
-- epoch-sized integers before using floating point. Preserve cold starts.
CREATE PERFETTO TABLE nucleus_raster_rate AS
WITH points AS (
  SELECT DISTINCT gpu, head, cal_cpu_raw_ns AS cpu, cal_gpu_ns AS timer
  FROM nucleus_raster_calibration
  WHERE diagnosis IN ('ordered','future','outside_window')
), intervals AS (
  SELECT *, cpu-lag(cpu) OVER w AS dc, timer-lag(timer) OVER w AS dg
  FROM points WINDOW w AS (PARTITION BY gpu,head ORDER BY cpu)
)
SELECT c.*, (dg-dc)*1e6/dc AS ppm,
       future_ns-(raster_timer-timer)*1.0*(dg-dc)/dg AS corrected_future_ns
FROM nucleus_raster_calibration c
LEFT JOIN intervals i ON c.gpu=i.gpu AND c.head=i.head
  AND c.cal_cpu_raw_ns=i.cpu AND c.cal_gpu_ns=i.timer AND dc>0 AND dg>0
  AND c.diagnosis IN ('ordered','future','outside_window');

-- Insert one "Held marker" row's seven values in log
-- order. The test validates the CRC independently of this trace join.
CREATE PERFETTO FUNCTION nucleus_held_marker(
  marker LONG, output_id LONG, send_ns LONG, feedback LONG,
  start_ns LONG, end_ns LONG, checksum LONG
)
RETURNS TABLE (
  position LONG, crc LONG, submission LONG, fb LONG, slot LONG,
  seen_before_query LONG, consistent LONG, matches_finish LONG, successor_offset_ns LONG
) AS
SELECT $marker AS position, $checksum AS crc, a.submission, p.fb, a.slot,
       a.first_seen_ns<$start_ns AS seen_before_query, a.consistent,
       a.begun_timer=a.finish_timer AS matches_finish, a.successor_offset_ns
FROM nucleus_notifier_starts a JOIN nucleus_display_raw p
  ON p.gpu=a.gpu AND p.utid=a.utid AND p.attempt=a.attempt AND p.phase=4
  AND p.head=a.head AND p.layer=a.layer AND p.crtc=a.crtc
JOIN nucleus_frames f USING (upid,output,submission)
WHERE a.output=$output_id AND f.reported_flip_ns=$feedback
  AND a.mono_ns BETWEEN $send_ns AND $start_ns AND $end_ns<a.next_ns
  AND $feedback BETWEEN $send_ns AND $start_ns AND $start_ns<=$end_ns;

SELECT quality, count(*) AS samples, sum(raw_timer=baseline) AS unchanged,
       sum(raw_timer=finish_timer) AS matched, count(finish_timer) AS comparable,
       min(finish_timer-raster_timer) AS min_offset_ns,
       max(finish_timer-raster_timer) AS max_offset_ns,
       min(active_ns-sample_ns) AS min_lead_ns, max(active_ns-sample_ns) AS max_lead_ns
FROM nucleus_successor_samples GROUP BY quality;
