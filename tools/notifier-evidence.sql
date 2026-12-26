-- Load frame-inspector, notifier-inspector and notifier-start first.
-- Audit the single-primary fixture independently of the driver's attribution.
-- Preserve every eligible arm even if the driver emits no evidence.
CREATE PERFETTO TABLE nucleus_layer_audit AS
WITH evidence AS (
  SELECT *, CASE WHEN state0=state1 AND low0=low1 AND high0=high1
      AND low0!=1 AND high0!=0 AND ((state0 >> 30) & 3)=
        CASE WHEN result=2 THEN 1 ELSE 2 END
    THEN (high0 << 32) | low0 END AS timer
  FROM nucleus_display_raw WHERE phase=28
), generations AS (
  SELECT gpu,apply_id,head,layer,slot,fb,
         sum(result=1) AS bindings, sum(result=2) AS starts,
         sum(result=3) AS confirmations, sum(result=-1) AS conflicts,
         sum(result=4) AS unresolved,
         sum(CASE WHEN result IN (1,2,3) AND timer IS NOT layer_timer
             THEN 1 ELSE 0 END) AS invalid,
         max(CASE WHEN result=1 THEN timer END) AS baseline_timer,
         max(CASE WHEN result=2 THEN timer END) AS start_timer,
         max(CASE WHEN result=2 THEN raster_timer END) AS start_raster,
         max(CASE WHEN result=3 THEN timer END) AS end_timer,
         max(CASE WHEN result=1 THEN mono_ns END) AS bound_ns,
         max(CASE WHEN result=2 THEN mono_ns END) AS start_ns,
         max(CASE WHEN result=3 THEN mono_ns END) AS confirmed_ns
  FROM evidence GROUP BY gpu,apply_id,head,layer,slot,fb
), arms AS (
  SELECT a.*, d.apply_id, p.fb
  FROM nucleus_notifier_starts a
  JOIN nucleus_display_raw d USING (gpu,utid,attempt)
  JOIN nucleus_display_raw p USING (gpu,utid,attempt)
  WHERE d.phase=7 AND p.phase=4
)
SELECT a.*, g.start_timer,g.start_raster,g.end_timer,
       CASE WHEN a.apply_id IS NULL THEN 'legacy'
            WHEN g.bindings IS NULL THEN 'missing binding'
            WHEN g.conflicts OR g.invalid OR g.bindings!=1 OR g.starts>1
              OR g.confirmations>1 OR g.baseline_timer IS NOT a.baseline
              OR g.bound_ns NOT BETWEEN a.mono_ns AND a.exit_ns THEN 'invalid'
            WHEN g.starts=0 THEN 'missing start'
            WHEN g.start_timer IS NOT a.begun_timer OR a.consistent IS NOT 1
              OR g.start_timer<=a.baseline OR g.start_ns<g.bound_ns
              OR g.start_ns>=a.end_ns
              OR g.start_timer-g.start_raster IS NOT a.observation_offset_ns
              OR a.finish_timer!=g.start_timer THEN 'disagreement'
            WHEN g.unresolved OR g.confirmations=0 THEN 'uncorroborated'
            WHEN g.end_timer IS NOT g.start_timer OR g.confirmed_ns<g.start_ns
              THEN 'finish mismatch'
            ELSE 'confirmed' END AS outcome
FROM arms a LEFT JOIN generations g USING (gpu,apply_id,head,layer,slot,fb);

SELECT timing,outcome,count(*) AS arms FROM nucleus_layer_audit GROUP BY timing,outcome;

-- The next callback can see FINISHED before the next raster sample.
-- Keep its corroboration distinct from the driver's own confirmation.
SELECT count(*) AS arms, count(start_timer) AS driver_starts,
       sum(start_timer=begun_timer AND start_raster=begun_timer-successor_offset_ns)
         AS successor_matches,
       sum(start_timer=finish_timer) AS callback_matches,
       sum(start_timer=end_timer) AS driver_matches,
       sum(first_seen_ns>next_ns AND next_phase=5 AND next_slot!=slot) AS overlap,
       count(next_active_ns-first_seen_ns) AS timed,
       sum(first_seen_ns>next_active_ns) AS late_samples,
       min(next_active_ns-first_seen_ns) AS min_lead_ns,
       max(next_active_ns-first_seen_ns) AS max_lead_ns
FROM nucleus_layer_audit;

-- Include rejected, ambiguous and out-of-fixture activity in the inventory.
SELECT result,count(*) AS observations FROM nucleus_display_raw WHERE phase=28 GROUP BY result;

-- Compare private events to the independently decoded slot words. The
-- projection and DRM successor share a clock source. Their difference
-- checks conversion and transport, not absolute accuracy.
CREATE PERFETTO VIEW nucleus_image_evidence AS
SELECT i.*, a.gpu,a.head,a.outcome,a.timing,a.raw_sequence,
       i.begun=a.start_timer AND i.raster=a.start_raster AS timers_match,
       i.begun=a.finish_timer AS callback_matches,
       i.begun=a.end_timer AS finish_matches,
       i.projected_ns-a.next_active_ns AS successor_delta_ns,
       i.projected_ns-a.raw_ns AS raw_delta_ns,
       a.received_ns+i.delivery_delta_ns-i.projected_ns AS arrival_delta_ns,
       a.received_ns+i.delivery_delta_ns>a.next_ns AND a.next_phase=5 AS after_next_arm
FROM nucleus_image_audit i LEFT JOIN nucleus_layer_audit a
  USING(upid,output,generation,submission,crtc);

SELECT records,status,outcome,count(*) AS frames,sum(timers_match) AS matches,
       sum(finish_matches) AS finishes,sum(callback_matches) AS callbacks,
       sum(after_next_arm) AS overlapping,
       sum(arrival_delta_ns < -error_ns) AS before_window,
       min(successor_delta_ns) AS min_delta_ns,max(successor_delta_ns) AS max_delta_ns
FROM nucleus_image_evidence GROUP BY records,status,outcome;

-- A clock projection can arrive before the image. Audit the timestamp
-- chosen by the desktop separately from when it released feedback.
SELECT f.direct, f.covered, i.status, f.terminal, f.receipt_only, count(*) AS frames,
       count(f.feedback_ns) AS dispatches,
       sum(f.reported_flip_ns=i.projected_ns) AS exact,
       sum(f.feedback_ns<i.projected_ns+i.error_ns) AS early,
       min(f.feedback_ns-i.projected_ns-i.error_ns) AS min_margin_ns,
       cast(percentile(f.feedback_ns-i.projected_ns,50) AS INT) AS median_dispatch_ns,
       max(f.feedback_ns-i.projected_ns) AS max_dispatch_ns
FROM nucleus_frames f LEFT JOIN nucleus_image_evidence i
  USING(upid,output,generation,submission)
GROUP BY f.direct,f.covered,i.status,f.terminal,f.receipt_only;
