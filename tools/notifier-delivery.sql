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

-- Test the rate against the next observed RM pair, before fitting it.
-- One continuous device epoch only. A missing intermediate refresh or
-- short re-anchor must not be mistaken for an adjacent two-point fit.
CREATE PERFETTO TABLE nucleus_clock_forecasts AS
WITH points AS (
  SELECT gpu, head, cal_cpu_raw_ns AS cpu, cal_gpu_ns AS timer,
         cal_before_ns, cal_after_ns, gpu_span_ns, cpu_span_ns,
         CASE WHEN cal_before_ns>0 AND cal_cpu_raw_ns BETWEEN cal_before_ns AND cal_after_ns
                   AND cal_after_ns-cal_before_ns<100000000
              THEN (min((cal_after_ns-cal_before_ns)/3,2*(cal_cpu_raw_ns-cal_before_ns)+1,
                        2*(cal_after_ns-cal_cpu_raw_ns))+1)/2 END AS radius_ns,
         min(ts) AS first_ts, min(clock_state=7) AS tracking
  FROM nucleus_display_raw
  WHERE phase=11 AND slot=1 AND clock_state IS NOT NULL
  GROUP BY gpu,head,cal_cpu_raw_ns,cal_gpu_ns,cal_before_ns,cal_after_ns,gpu_span_ns,cpu_span_ns
), intervals AS (
  SELECT *, lead(cpu) OVER w - cpu AS dc, lead(timer) OVER w - timer AS dg,
         CASE WHEN cpu-lag(cpu) OVER w=cpu_span_ns AND timer-lag(timer) OVER w=gpu_span_ns
              THEN radius_ns+lag(radius_ns) OVER w END AS span_error_ns,
         lead(cpu_span_ns) OVER w AS next_cpu_span,
         lead(gpu_span_ns) OVER w AS next_gpu_span,
         lead(cal_before_ns) OVER w - cpu AS lo, lead(cal_after_ns) OVER w - cpu AS hi
  FROM points WINDOW w AS (PARTITION BY gpu,head ORDER BY first_ts)
), estimates AS (
  SELECT *, CASE WHEN tracking AND gpu_span_ns>0 AND cpu_span_ns>0
                    AND dc BETWEEN 1 AND 12000000000 AND dg BETWEEN 1 AND 13000000000
                    AND lo<=dc AND hi>=dc
                 THEN dg - dg*(gpu_span_ns-cpu_span_ns)/gpu_span_ns END AS predicted_ns
  FROM intervals
)
SELECT gpu,head,first_ts,cpu,timer,dc AS elapsed_ns,dg-dc AS offset_only_residual_ns,
       next_cpu_span=dc AND next_gpu_span=dg AS next_fit_uses_pair,
       predicted_ns-dc AS residual_ns, predicted_ns BETWEEN lo AND hi AS inside_window,
       max(lo-predicted_ns,predicted_ns-hi,0) AS outside_ns,
       radius_ns,span_error_ns,gpu_span_ns,cpu_span_ns,
       CASE WHEN predicted_ns IS NOT NULL AND gpu_span_ns>=1000000000
                 AND span_error_ns<=100000
            THEN radius_ns+dg*span_error_ns/gpu_span_ns+dg/200000+3 END AS forecast_error_ns
FROM estimates;

-- Candidate twenty and later, one continuous epoch. Reconstruct the
-- conditional error only when both endpoints of the fit were observed.
-- Keep pre-capture baselines and short re-anchors unscored.
CREATE PERFETTO VIEW nucleus_clock_error_audit AS
SELECT d.id,d.gpu,d.head,d.clock_error_ns,
       CASE WHEN f.gpu_span_ns>=1000000000 AND f.span_error_ns<=100000
                 AND abs(d.raster_timer-f.timer)<=30000000000
            THEN f.radius_ns+abs(d.raster_timer-f.timer)*f.span_error_ns/f.gpu_span_ns
                 +abs(d.raster_timer-f.timer)/200000+3 END AS reconstructed_ns
FROM nucleus_display_raw d LEFT JOIN nucleus_clock_forecasts f
  ON d.gpu=f.gpu AND d.head=f.head AND d.cal_cpu_raw_ns=f.cpu AND d.cal_gpu_ns=f.timer
 AND d.gpu_span_ns=f.gpu_span_ns AND d.cpu_span_ns=f.cpu_span_ns
WHERE d.phase=11 AND d.slot=1 AND d.clock_state=7;

-- Single fixed progressive mode only. Verify VRR is off independently.
-- A period fit across a gap is a diagnostic, not a hardware counter.
CREATE PERFETTO TABLE nucleus_raster_intervals AS
WITH pairs AS (
  SELECT t.id,t.gpu,t.head,t.ts,c.htotal,c.vtotal,c.pixel_hz,c.trigger_line,
         t.raster_timer-lag(t.raster_timer) OVER w AS gpu_ns,
         t.tick_ns-lag(t.tick_ns) OVER w AS drm_ns,
         t.tick_sequence-lag(t.tick_sequence) OVER w AS sequence_delta,
         s.mono_ns-s.sample_raw_ns-lag(s.mono_ns-s.sample_raw_ns) OVER w AS clock_shift_ns,
         lag(c.htotal) OVER w=c.htotal AND lag(c.vtotal) OVER w=c.vtotal
           AND lag(c.pixel_hz) OVER w=c.pixel_hz
           AND lag(c.trigger_line) OVER w=c.trigger_line AS same_timing
  FROM nucleus_raster_ticks t JOIN nucleus_raster_calibration c USING(id)
  JOIN nucleus_display_raw s USING(id)
  WINDOW w AS (PARTITION BY t.gpu,t.head ORDER BY t.ts,t.id)
), periods AS (
  SELECT *, CASE WHEN same_timing AND gpu_ns>=0 AND htotal>0 AND vtotal>0 AND pixel_hz>0
                 THEN htotal*1e9*vtotal/pixel_hz END AS period_ns
  FROM pairs
)
SELECT *, cast(round(gpu_ns/period_ns) AS INT) AS nominal_periods,
       gpu_ns-round(gpu_ns/period_ns)*period_ns AS residual_ns
FROM periods WHERE gpu_ns IS NOT NULL;

-- Phase 13 is device-wide. Include the first slot-one projection after
-- each decision and each state transition per head. A missing
-- mapping can hide projections, so retain decisions without a raster pair.
CREATE PERFETTO TABLE nucleus_clock_transitions AS
WITH decisions AS (
  SELECT *, sum(phase=13) OVER (
    PARTITION BY gpu ORDER BY ts,id ROWS UNBOUNDED PRECEDING
  ) AS decision_number
  FROM nucleus_display_raw
  WHERE phase=13 OR (phase=11 AND slot=1 AND clock_state IS NOT NULL)
), stream AS (
  SELECT *, lag(clock_state) OVER (
    PARTITION BY gpu,head,phase,decision_number ORDER BY ts,id
  ) AS previous_state
  FROM decisions
)
SELECT id,ts,mono_ns,gpu,phase,decision_number,
       CASE WHEN phase=11 OR cal_reason=13 THEN head END AS head,
       CASE WHEN phase=11 THEN 'projection' ELSE CASE cal_reason
         WHEN 1 THEN 'teardown' WHEN 2 THEN 'missing'
         WHEN 3 THEN 'bracket' WHEN 4 THEN 'aperture'
         WHEN 5 THEN 'first' WHEN 6 THEN 'nonmonotonic'
         WHEN 7 THEN 'history' WHEN 8 THEN 'step'
         WHEN 9 THEN 'drift' WHEN 10 THEN 'rate'
         WHEN 11 THEN 'reanchor' WHEN 12 THEN 'fit'
         WHEN 13 THEN 'discontinuity' ELSE 'unknown'
       END END AS action,
       CASE WHEN phase=13 AND cal_reason BETWEEN 2 AND 12 THEN result END AS rm_status,
       CASE WHEN phase=11 THEN clock_state END AS projection_state,
       cal_before_ns,cal_after_ns,cal_cpu_raw_ns,cal_gpu_ns,
       gpu_span_ns,cpu_span_ns,raster_timer
FROM stream
WHERE phase=13 OR previous_state IS NULL OR previous_state!=clock_state;

-- Reconstruct the CPU PLATFORM_API bound from the original outer
-- timestamps. The driver action remains the one recorded on that build.
CREATE PERFETTO VIEW nucleus_clock_apertures AS
WITH windows AS (
  SELECT *,cal_after_ns-cal_before_ns AS outer_ns,
         cal_cpu_raw_ns-cal_before_ns AS left_ns,
         cal_after_ns-cal_cpu_raw_ns AS right_ns
  FROM nucleus_clock_transitions WHERE phase=13 AND rm_status IS NOT NULL
), bounds AS (
  SELECT *,CASE WHEN rm_status=0 AND cal_gpu_ns>0 AND cal_before_ns>0
                       AND left_ns>=0 AND right_ns>=0 AND outer_ns<100000000
                THEN min(outer_ns/3,2*left_ns+1,2*right_ns) END AS aperture_ns
  FROM windows
)
SELECT gpu,decision_number,mono_ns,action,rm_status,outer_ns,aperture_ns,
       (aperture_ns+1)/2 AS radius_ns,
       coalesce(aperture_ns<=100000,0) AS usable_window
FROM bounds;

-- Phase 12 is emitted after DRM returns. Pair only with the immediately
-- preceding slot on the same task and the matching core event. Retain
-- incomplete and unhandled probes for coverage. Single active pipe zero.
CREATE PERFETTO TABLE nucleus_drm_accounting AS
WITH stream AS (
  SELECT *, lag(id) OVER (PARTITION BY utid ORDER BY ts,id) AS previous_id
  FROM nucleus_display_raw WHERE phase IN (11,12)
), observations AS (
  SELECT s.id,s.ts,s.gpu,s.head,s.crtc,s.drm_pipe,s.result AS handled,
         s.drm_frame_ns,s.drm_line_ns,s.drm_counter_mask,s.drm_counter_hook,
         s.drm_inmodeset,s.drm_offered_ns,s.drm_stored_ns,s.drm_before,s.drm_after,
         s.drm_previous_ns,s.drm_first,s.drm_after-s.drm_before AS count_delta,
         t.id AS tick_id,t.tick_sequence,t.tick_ns,i.gpu_ns,i.nominal_periods,
         i.sequence_delta,i.residual_ns
  FROM stream s
  LEFT JOIN nucleus_raster_ticks t ON t.id=s.previous_id AND t.gpu=s.gpu
    AND t.head=s.head AND t.active_raw_ns=s.active_raw_ns
    AND s.drm_pipe=0 AND t.ts+t.delay<=s.ts
  LEFT JOIN nucleus_raster_intervals i ON i.id=t.id
  WHERE s.phase=12
)
SELECT *, CASE
  WHEN handled=0 THEN 'unhandled'
  WHEN tick_id IS NULL OR handled IS NULL OR drm_after IS NULL OR drm_before IS NULL
    OR drm_offered_ns IS NULL OR drm_stored_ns IS NULL OR drm_inmodeset IS NULL
    OR drm_frame_ns IS NULL OR drm_line_ns IS NULL OR drm_counter_mask IS NULL
    OR drm_counter_hook IS NULL THEN 'incomplete'
  WHEN (drm_after & 4294967295)!=tick_sequence OR drm_stored_ns!=tick_ns
    OR count_delta<0 THEN 'inconsistent'
  WHEN drm_inmodeset!=0 THEN 'modeset'
  WHEN drm_counter_mask!=0 THEN 'counter_configured'
  WHEN drm_offered_ns=0 THEN 'no_timestamp'
  WHEN drm_offered_ns!=drm_stored_ns THEN 'timestamp_not_stored'
  WHEN drm_frame_ns=0 THEN 'no_frame_duration'
  ELSE 'duration_available'
END AS evidence
FROM observations;

-- Candidate eleven. CRC samples carry drain time, never scanout time.
-- A missing begin/end, duplicate, gap or RM failure invalidates the run.
CREATE PERFETTO TABLE nucleus_probe_events AS
SELECT *, sum(phase=15) OVER (
  PARTITION BY gpu ORDER BY ts,id ROWS UNBOUNDED PRECEDING
) AS experiment
FROM nucleus_display_raw WHERE phase BETWEEN 15 AND 19;

CREATE PERFETTO TABLE nucleus_probe_results AS
WITH ordered AS (
  SELECT *, row_number() OVER (PARTITION BY gpu,experiment,phase ORDER BY ts,id)-1 AS ordinal,
         lag(phase) OVER (PARTITION BY gpu,experiment ORDER BY ts,id) AS previous
  FROM nucleus_probe_events
), summary AS (
  SELECT gpu,experiment,head,probe,min(ts) AS start_ts,max(ts) AS end_ts,
         sum(phase=16) AS samples,
         max(CASE WHEN phase=17 THEN sample_index END) AS reported,
         sum(phase=15) AS starts,sum(phase=17) AS ends,
         sum(phase=18) AS armed,sum(phase=19) AS stopping,
         sum(CASE WHEN result IS NULL OR result!=0 THEN 1 ELSE 0 END) AS errors,
         sum(CASE
           WHEN phase=15 AND previous IS NULL THEN 0
           WHEN phase=18 AND previous=15 THEN 0
           WHEN phase=19 AND previous=18 THEN 0
           WHEN phase=16 AND sample_index=ordinal AND value_a IS NOT NULL
             AND value_b IS NOT NULL AND value_c IS NOT NULL
             AND previous=CASE WHEN ordinal>0 THEN 16 WHEN probe=1 THEN 19 ELSE 15 END
             AND (probe=1 OR (cal_before_ns>0 AND cal_after_ns>=cal_before_ns))
             AND (probe!=3 OR value_c=3) THEN 0
           WHEN phase=17 AND previous=16 THEN 0
           ELSE 1 END) AS invalid
  FROM ordered GROUP BY gpu,experiment,head,probe
)
SELECT *, CASE
  WHEN errors>0 THEN 'failed'
  WHEN starts!=1 OR ends!=1 OR invalid!=0 OR reported IS NULL OR reported!=samples
    THEN 'incomplete'
  WHEN probe=1 AND armed=1 AND stopping=1 AND samples BETWEEN 1 AND 255 THEN 'crc'
  WHEN probe BETWEEN 2 AND 5 AND armed=0 AND stopping=0 AND samples=2 THEN 'counter'
  ELSE 'incomplete' END AS evidence
FROM summary;

-- Preserve unknown images and every run length. The index is relative
-- to the notifier start, with no implied mapping to a DRM sequence.
CREATE PERFETTO TABLE nucleus_crc_runs AS
WITH entries AS (
  SELECT e.gpu,e.experiment,e.head,e.sample_index,e.value_a AS crc,
         lag(e.value_a) OVER (
           PARTITION BY e.gpu,e.experiment ORDER BY e.sample_index
         ) AS prior
  FROM nucleus_probe_events e JOIN nucleus_probe_results r USING(gpu,experiment,head,probe)
  WHERE e.phase=16 AND r.evidence='crc'
), segments AS (
  SELECT *, sum(crc IS NOT prior) OVER (
    PARTITION BY gpu,experiment ORDER BY sample_index ROWS UNBOUNDED PRECEDING
  ) AS segment
  FROM entries
)
SELECT gpu,experiment,head,segment,crc,min(sample_index) AS first_entry,count(*) AS entries
FROM segments GROUP BY gpu,experiment,head,segment,crc;

-- Use raw CPU brackets for elapsed time. Keep the counter values unsigned
-- and unextended until the source's width and reset behavior are known.
CREATE PERFETTO TABLE nucleus_counter_pairs AS
SELECT r.gpu,r.experiment,r.head,r.probe,a.value_a AS first_value,b.value_a AS last_value,
       a.value_b AS first_b,b.value_b AS last_b,a.value_c AS first_c,b.value_c AS last_c,
       b.cal_before_ns-a.cal_after_ns AS min_elapsed_ns,
       b.cal_after_ns-a.cal_before_ns AS max_elapsed_ns
FROM nucleus_probe_results r
JOIN nucleus_probe_events a USING(gpu,experiment,head,probe)
JOIN nucleus_probe_events b USING(gpu,experiment,head,probe)
WHERE r.evidence='counter' AND a.phase=16 AND b.phase=16
  AND a.sample_index=0 AND b.sample_index=1 AND b.cal_before_ns>a.cal_after_ns;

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
