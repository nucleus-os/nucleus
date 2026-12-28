-- Load once in Trace Processor. Every identity is local to the process, upid,
-- that reported it: the compositor or an application.
-- Pair counters with their enclosing slice, never the nearest submission.
-- The renderer, the display and the desktop record at the same time, each on
-- its own thread. A counter track names only its process, so read the mark
-- each thread wrote: C|process|name|value.
CREATE PERFETTO TABLE nucleus_points AS
WITH marks AS (
  SELECT ts, utid, extract_arg(arg_set_id, 'buf') AS mark
  FROM ftrace_event WHERE name = 'print'
), counters AS (
  SELECT ts, utid, str_split(mark, '|', 2) AS name,
         cast(str_split(mark, '|', 3) AS integer) AS value
  FROM marks WHERE mark GLOB 'C|*'
)
SELECT c.ts, th.upid, c.utid, c.name, c.value
FROM counters c JOIN thread th ON th.utid = c.utid
WHERE c.name GLOB 'frame.*' OR c.name GLOB 'refresh.*' OR c.name GLOB 'swift.renderer.*'
   OR c.name GLOB 'swift.producer.*' OR c.name GLOB 'swift.owner.*';

CREATE PERFETTO TABLE nucleus_spans AS
SELECT s.id, s.ts, s.dur, s.name, th.upid, tt.utid
FROM slice s JOIN thread_track tt ON tt.id = s.track_id
JOIN thread th ON th.utid = tt.utid
WHERE s.dur >= 0
  AND (s.name GLOB 'desktop.*' OR s.name GLOB 'renderer.*' OR s.name GLOB 'display.*'
       OR s.name IN ('window-client.renderer.frame',
                     'runtime.input_read','runtime.render_answers','runtime.completion_drain',
                     'runtime.ioring_wait','runtime.render_turn'));

CREATE PERFETTO TABLE nucleus_events AS
WITH stream AS (
  SELECT ts, upid, utid, id, name, dur, NULL AS value FROM nucleus_spans
  WHERE name IN ('desktop.accept','desktop.flip','desktop.discard','desktop.sample',
                 'desktop.surface_commit','desktop.apply','renderer.buffer_probe','renderer.buffer_import',
                 'renderer.capture_import','display.commit','display.flip','display.image',
                 'display.feedback','desktop.cursor',
                 'display.refresh.request','display.refresh.receive')
  UNION ALL
  SELECT ts, upid, utid, NULL, name, NULL, value FROM nucleus_points
  WHERE name GLOB 'frame.*' OR name GLOB 'refresh.*'
), marked AS (
  SELECT *, max(id) OVER (PARTITION BY utid ORDER BY ts, id IS NULL) AS event
  FROM stream
)
SELECT m.upid, s.id, s.ts, s.name, s.dur,
       max(CASE WHEN m.name='frame.buffer' THEN m.value END) AS buffer_id,
       max(CASE WHEN m.name='frame.imported' THEN m.value END) AS imported,
       max(CASE WHEN m.name='frame.created' THEN m.value END) AS created,
       max(CASE WHEN m.name='frame.reused' THEN m.value END) AS reused,
       max(CASE WHEN m.name='frame.wrapped' THEN m.value END) AS wrapped,
       max(CASE WHEN m.name='frame.duplicates' THEN m.value END) AS duplicates,
       max(CASE WHEN m.name='frame.output' THEN m.value END) AS output,
       max(CASE WHEN m.name='frame.request_id' THEN m.value END) AS frame_request,
       max(CASE WHEN m.name='frame.generation' THEN m.value END) AS generation,
       max(CASE WHEN m.name='refresh.cookie' THEN m.value END) AS refresh_cookie,
       max(CASE WHEN m.name='refresh.queued' THEN m.value END) AS refresh_queued,
       max(CASE WHEN m.name='refresh.timestamp_ns' THEN m.value END) AS refresh_timestamp_ns,
       max(CASE WHEN m.name='refresh.received_ns' THEN m.value END) AS refresh_received_ns,
       max(CASE WHEN m.name='refresh.estimate_ns' THEN m.value END) AS refresh_estimate_ns,
       max(CASE WHEN m.name='frame.submission' THEN m.value END) AS submission,
       max(CASE WHEN m.name='frame.serial' THEN m.value END) AS serial,
       max(CASE WHEN m.name='frame.revision' THEN m.value END) AS revision,
       max(CASE WHEN m.name='frame.surface' THEN m.value END) AS surface,
       max(CASE WHEN m.name='frame.commit' THEN m.value END) AS commit_id,
       max(CASE WHEN m.name='frame.attachment' THEN m.value END) AS attachment,
       max(CASE WHEN m.name='frame.content' THEN m.value END) AS content,
       max(CASE WHEN m.name='frame.group' THEN m.value END) AS group_id,
       max(CASE WHEN m.name='frame.use' THEN m.value END) AS use,
       max(CASE WHEN m.name='frame.acquire' THEN m.value END) AS acquire,
       max(CASE WHEN m.name='frame.direct' THEN m.value END) AS direct,
       max(CASE WHEN m.name='frame.covered' THEN m.value END) AS covered,
       max(CASE WHEN m.name='frame.copy' THEN m.value END) AS copy,
       max(CASE WHEN m.name='frame.pipelines' THEN m.value END) AS pipelines,
       max(CASE WHEN m.name='frame.views' THEN m.value END) AS views,
       max(CASE WHEN m.name='frame.backdrop' THEN m.value END) AS backdrop,
       max(CASE WHEN m.name='frame.target' THEN m.value END) AS target,
       max(CASE WHEN m.name='frame.scheduled' THEN m.value END) AS scheduled,
       max(CASE WHEN m.name='frame.request' THEN m.value END) AS request,
       max(CASE WHEN m.name='frame.latch' THEN m.value END) AS latch,
       max(CASE WHEN m.name='frame.scene' THEN m.value END) AS scene,
       max(CASE WHEN m.name='frame.submit' THEN m.value END) AS submit,
       max(CASE WHEN m.name='frame.ready' THEN m.value END) AS ready,
       max(CASE WHEN m.name='frame.present' THEN m.value END) AS present,
       max(CASE WHEN m.name='frame.armed_ns' THEN m.value END) AS armed_ns,
       max(CASE WHEN m.name='frame.earliest_ns' THEN m.value END) AS earliest_ns,
       max(CASE WHEN m.name='frame.previous_cutoff_ns' THEN m.value END) AS previous_cutoff_ns,
       max(CASE WHEN m.name='frame.phase_ns' THEN m.value END) AS phase_ns,
       max(CASE WHEN m.name='frame.receipt_only' THEN m.value END) AS receipt_marker,
       max(CASE WHEN m.name='frame.missed_deadline' THEN m.value END) AS deadline_marker,
       max(CASE WHEN m.name='frame.feedback_ns' THEN m.value END) AS feedback,
       max(CASE WHEN m.name='frame.cursor_only' THEN m.value END) AS cursor_only,
       max(CASE WHEN m.name='frame.cursor_x' THEN m.value END) AS cursor_x,
       max(CASE WHEN m.name='frame.cursor_y' THEN m.value END) AS cursor_y,
       max(CASE WHEN m.name='frame.flip_order' THEN m.value END) AS flip_order,
       max(CASE WHEN m.name='frame.crtc' THEN m.value END) AS crtc,
       max(CASE WHEN m.name='frame.image_status' THEN m.value END) AS image_status,
       max(CASE WHEN m.name='frame.changed_layers' THEN m.value END) AS changed_layers,
       max(CASE WHEN m.name='frame.observed_layers' THEN m.value END) AS observed_layers,
       max(CASE WHEN m.name='frame.begun' THEN m.value END) AS begun,
       max(CASE WHEN m.name='frame.raster' THEN m.value END) AS raster,
       max(CASE WHEN m.name='frame.active_ns' THEN m.value END) AS active_ns,
       max(CASE WHEN m.name='frame.error_ns' THEN m.value END) AS error_ns,
       max(CASE WHEN m.name='frame.accepted_ns' THEN m.value END) AS accepted_ns,
       max(CASE WHEN m.name='frame.offered_ns' THEN m.value END) AS offered_ns,
       max(CASE WHEN m.name='frame.render_complete_ns' THEN m.value END) AS render_complete_ns,
       max(CASE WHEN m.name='frame.cursor_start_ns' THEN m.value END) AS cursor_start_ns,
       max(CASE WHEN m.name='frame.received_ns' THEN m.value END) AS received_ns,
       max(CASE WHEN m.name='frame.raw_ns' THEN m.value END) AS raw_ns,
       max(CASE WHEN m.name='frame.event_ns' THEN m.value END) AS event_ns,
       max(CASE WHEN m.name='frame.monotonic' THEN m.value END) AS monotonic,
       max(CASE WHEN m.name='frame.raw_sequence' THEN m.value END) AS raw_sequence,
       max(CASE WHEN m.name='frame.msc' THEN m.value END) AS msc,
       max(CASE WHEN m.name='frame.rejection' THEN m.value END) AS rejection,
       max(CASE WHEN m.name='frame.period_ns' THEN m.value END) AS period_ns,
       max(CASE WHEN m.name='frame.vrr' THEN m.value END) AS vrr,
       max(CASE WHEN m.name='frame.probe' THEN m.value END) AS probe,
       max(CASE WHEN m.name='frame.probe_ns' THEN m.value END) AS probe_ns,
       max(CASE WHEN m.name='frame.probe_errno' THEN m.value END) AS probe_errno,
       max(CASE WHEN m.name='frame.probe_count' THEN m.value END) AS probe_count,
       max(CASE WHEN m.name='frame.probe_time' THEN m.value END) AS probe_time,
       max(CASE WHEN m.name='frame.in_flight' THEN m.value END) AS in_flight
FROM marked m JOIN slice s ON s.id = m.event
WHERE m.ts >= s.ts AND m.ts < s.ts+s.dur
GROUP BY s.id;

-- Cursor-only flips carry no frame submission. Match the callback even
-- when an earlier image delays delivery past another DRM completion.
CREATE PERFETTO VIEW nucleus_cursor AS
SELECT f.upid,f.output,f.generation,f.flip_order,f.cursor_start_ns,f.raw_ns,
       f.raw_sequence,f.rejection,f.event_ns,f.received_ns,f.period_ns,f.vrr,
       c.present,c.receipt_marker,c.feedback,c.cursor_x,c.cursor_y,f.id AS flip_id
FROM nucleus_events f LEFT JOIN nucleus_events c
  ON c.name='desktop.cursor' AND c.upid=f.upid AND c.output=f.output
 AND c.generation=f.generation AND c.flip_order=f.flip_order
WHERE f.name='display.flip' AND f.cursor_only=1;

-- Count each end independently so a missing generation, duplicate or
-- orphan stays visible. Cursor updates have no desktop submission.
CREATE PERFETTO VIEW nucleus_commit_audit AS
SELECT upid, output, generation, submission,
       sum(name='display.commit') AS commits,
       sum(name='desktop.accept') AS accepts,
       sum(name='display.flip') AS completions,
       sum(name='desktop.flip') AS flips,
       sum(name='desktop.discard') AS discards
FROM nucleus_events
WHERE submission IS NOT NULL AND name IN
  ('display.commit','desktop.accept','display.flip','desktop.flip','desktop.discard')
GROUP BY upid, output, generation, submission;

-- Shadow only. Count absent records and never turn a projection into feedback.
CREATE PERFETTO VIEW nucleus_image_audit AS
WITH results AS (
  SELECT upid, output, generation, submission, count(*) AS records,
         max(image_status) AS status, max(begun) AS begun, max(raster) AS raster,
         max(active_ns) AS active_ns, max(error_ns) AS error_ns,
         max(received_ns) AS received_ns, max(crtc) AS crtc
  FROM nucleus_events WHERE name='display.image'
  GROUP BY upid, output, generation, submission
)
SELECT f.upid,f.output,f.generation,f.submission,f.crtc,coalesce(r.records,0) AS records,
       CASE WHEN r.records=1 AND f.crtc=r.crtc THEN r.status END AS status,
       r.begun,r.raster,r.received_ns-f.received_ns AS delivery_delta_ns,
       CASE WHEN r.records=1 AND r.status=1 AND f.crtc=r.crtc THEN r.active_ns END AS projected_ns,
       r.error_ns
FROM nucleus_events f LEFT JOIN results r USING(upid,output,generation,submission)
WHERE f.name='display.flip' AND f.cursor_only=0;

-- Sequence replies belong to a binding, never to a frame submission.
CREATE PERFETTO VIEW nucleus_refresh_requests AS
SELECT q.upid, q.output, q.generation, q.refresh_cookie, q.ts AS request_ts,
       q.refresh_queued AS queued, r.ts AS reply_ts,
       r.refresh_timestamp_ns AS timestamp_ns, r.refresh_received_ns AS received_ns,
       r.refresh_estimate_ns AS estimate_ns
FROM nucleus_events q LEFT JOIN nucleus_events r
  ON r.upid=q.upid AND r.output=q.output AND r.generation=q.generation
  AND r.refresh_cookie=q.refresh_cookie AND r.name='display.refresh.receive'
WHERE q.name='display.refresh.request';

-- A missing end is unresolved, including teardown and truncated recordings.
-- Keep the reported estimate but exclude receipt times from latency.
-- Older traces lack a receipt marker and reported the original event.
CREATE PERFETTO INDEX event_lookup ON nucleus_events(upid,surface,commit_id,name);
CREATE PERFETTO TABLE nucleus_frames AS
WITH ends AS (
  SELECT upid, output, generation, submission, count(*) AS matches,
         max(name) AS outcome, max(present) AS presented, max(ready) AS ready_at,
         max(receipt_marker) AS fallback, max(feedback) AS dispatched,
         max(deadline_marker) AS missed
  FROM nucleus_events WHERE name IN ('desktop.flip','desktop.discard')
  GROUP BY upid, output, generation, submission
)
SELECT a.*, CASE WHEN matches=1 THEN outcome ELSE 'unresolved' END AS terminal,
       CASE WHEN matches=1 THEN presented END AS reported_flip_ns,
       CASE WHEN matches=1 THEN fallback END AS receipt_only,
       CASE WHEN matches=1 AND fallback=0 THEN missed END AS missed_deadline,
       CASE WHEN matches=1 THEN dispatched END AS feedback_ns,
       CASE WHEN matches=1 AND coalesce(fallback,0)=0 AND presented>=a.submit
                 AND (ready_at IS NULL OR presented>=ready_at)
            THEN presented END AS flip_ns,
       CASE WHEN matches=1 THEN ready_at END AS ready_ns,
       CASE WHEN matches=1 AND coalesce(fallback,0)=0 AND presented>=a.submit
                 AND (ready_at IS NULL OR presented>=ready_at)
            THEN presented-a.submit END AS submit_to_flip_ns,
       CASE WHEN matches=1 THEN a.target-ready_at END AS ready_margin_ns,
       a.target-a.submit AS submit_margin_ns, a.latch-a.scheduled AS wake_delay_ns,
       a.scene-a.latch AS latch_ns, a.submit-a.scene AS scene_to_submit_ns
FROM nucleus_events a LEFT JOIN ends USING (upid,output,generation,submission)
WHERE a.name='desktop.accept';

-- Timestamps sampled before posting and before dispatch. Posting includes
-- queue admission and waking the main thread. Older traces lack the offer.
CREATE PERFETTO VIEW nucleus_feedback AS
WITH offers AS (
  SELECT upid,output,generation,submission,count(*) AS offers,max(offered_ns) AS stamp
  FROM nucleus_events WHERE name='display.feedback'
  GROUP BY upid,output,generation,submission
)
SELECT f.upid,f.output,f.generation,f.submission,f.receipt_only,f.feedback_ns,
       coalesce(o.offers,0) AS offers,
       CASE WHEN o.offers=1 THEN o.stamp END AS offered_ns,
       CASE WHEN o.offers=1 THEN o.stamp-f.flip_ns END AS display_delay_ns,
       CASE WHEN o.offers=1 THEN f.feedback_ns-o.stamp END AS handoff_ns
FROM nucleus_frames f LEFT JOIN offers o USING(upid,output,generation,submission);

-- The queried CRTC may already have advanced. Compare only matching low
-- words in a fresh query. A shared source never proves optical timing.
CREATE PERFETTO VIEW nucleus_refresh AS
WITH anchors AS (
  SELECT upid,output,generation,event_ns,max(cursor_only) AS cursor_only,max(msc) AS msc
  FROM nucleus_events WHERE name='display.flip' AND rejection=0
  GROUP BY upid,output,generation,event_ns HAVING count(*)=1
), images AS (
  SELECT DISTINCT p.upid,p.output,p.generation,p.flip_ns
  FROM nucleus_frames p JOIN nucleus_events e USING(upid,output,generation,submission)
  WHERE e.name='display.flip' AND e.rejection=9 AND p.flip_ns IS NOT NULL
), flips AS (
  SELECT *, lag(event_ns) OVER w AS previous_ns, lag(rejection) OVER w AS previous_rejection,
         lag(flip_order) OVER w AS previous_order
  FROM nucleus_events WHERE name='display.flip' AND cursor_only=0
  WINDOW w AS (PARTITION BY upid,output,generation ORDER BY flip_order)
)
SELECT d.upid,d.output,d.generation,d.submission,d.crtc,d.flip_order,
       d.raw_ns,d.monotonic,d.accepted_ns,d.received_ns,d.event_ns,
       d.raw_sequence,d.msc,d.period_ns,d.vrr,d.probe_ns,d.probe_errno,
       d.probe_count,d.probe_time,
       CASE d.probe WHEN 0 THEN 'unknown' WHEN 1 THEN 'unsupported'
            WHEN 2 THEN 'inactive' WHEN 3 THEN 'stale' WHEN 4 THEN 'candidate'
            WHEN 5 THEN 'advancing' WHEN 6 THEN 'failed' END AS query_state,
       CASE d.rejection WHEN 0 THEN 'event' WHEN 1 THEN 'missing'
            WHEN 2 THEN 'conversion' WHEN 3 THEN 'before commit' WHEN 4 THEN 'future'
            WHEN 5 THEN 'repeated' WHEN 6 THEN 'regressed'
            WHEN 7 THEN 'uncounted estimate' WHEN 8 THEN 'cursor receipt'
            WHEN 9 THEN 'primary receipt' END AS timing,
       CASE WHEN d.rejection IS NULL THEN 'unknown'
            WHEN d.rejection<>0 THEN 'receipt'
            WHEN d.msc IS NULL THEN 'uncounted event'
            WHEN d.probe=5 AND d.probe_ns>=d.received_ns
                 AND (d.probe_count & 4294967295)=d.raw_sequence
                 AND abs(d.probe_time-d.event_ns)<1000 THEN 'query agrees'
            ELSE 'counted event' END AS evidence,
       f.target,f.armed_ns,f.phase_ns,f.armed_ns-f.phase_ns AS phase_age_ns,
       CASE WHEN f.armed_ns IS NULL THEN 'unknown'
            WHEN f.phase_ns IS NULL THEN 'unphased'
            WHEN i.flip_ns IS NOT NULL THEN 'primary image'
            WHEN a.event_ns IS NULL AND EXISTS (
              SELECT 1 FROM nucleus_refresh_requests r
              WHERE r.upid=f.upid AND r.output=f.output AND r.generation=f.generation
                AND r.estimate_ns=f.phase_ns AND r.received_ns<=f.armed_ns
            ) THEN 'sequence estimate'
            WHEN a.event_ns IS NULL THEN 'unmatched'
            WHEN a.cursor_only=1 THEN 'cursor'
            WHEN a.msc IS NULL THEN 'uncounted frame'
            ELSE 'counted frame' END AS phase_source,
       f.armed_ns-f.phase_ns>1000000000 AS armed_after_idle,
       f.ready_margin_ns,f.terminal,
       CASE WHEN d.rejection=9 THEN f.flip_ns-f.target
            WHEN d.rejection=0 AND d.event_ns=f.flip_ns
            THEN d.event_ns-f.target END AS target_error_ns,
       CASE WHEN d.rejection=0 AND d.previous_rejection=0
                 AND d.previous_order+1=d.flip_order THEN d.event_ns-d.previous_ns END AS interval_ns
FROM flips d LEFT JOIN nucleus_frames f USING(upid,output,generation,submission)
LEFT JOIN images i ON i.upid=f.upid AND i.output=f.output AND i.generation=f.generation
                  AND i.flip_ns=f.phase_ns
LEFT JOIN anchors a ON a.upid=f.upid AND a.output=f.output AND a.generation=f.generation
                   AND a.event_ns=f.phase_ns;

CREATE PERFETTO TABLE nucleus_views AS
WITH released_groups AS (
  SELECT upid, value AS group_id, min(ts) AS released FROM nucleus_points
  WHERE name='frame.release_group' AND value>0 GROUP BY upid,value HAVING count(*)=1
), releases AS (
  SELECT upid, value AS use, min(ts) AS released FROM nucleus_points
  WHERE name='frame.release_use' AND value>0 GROUP BY upid,value HAVING count(*)=1
)
SELECT f.upid, f.output, f.generation, f.submission, f.revision, f.terminal, f.flip_ns,
       v.surface, v.commit_id, v.content, v.views, v.backdrop, c.use, c.acquire, c.group_id, b.released AS buffer_release_ns,
       c.ts AS commit_ns, a.ts AS applied_ns, a.attachment, r.released AS release_ns,
       f.latch-c.ts AS commit_to_latch_ns, f.flip_ns-c.ts AS commit_to_flip_ns
FROM nucleus_events v JOIN nucleus_frames f USING (upid,output,generation,submission)
LEFT JOIN nucleus_events c ON c.upid=v.upid AND c.surface=v.surface
  AND c.commit_id=v.commit_id AND c.name='desktop.surface_commit'
LEFT JOIN nucleus_events a ON a.upid=v.upid AND a.surface=v.surface
  AND a.commit_id=v.commit_id AND a.name='desktop.apply'
LEFT JOIN released_groups b ON b.upid=c.upid AND b.group_id=c.group_id
LEFT JOIN releases r ON r.upid=c.upid AND r.use=c.use
WHERE v.name='desktop.sample';

-- The renderer serves one request at a time. Limit producer accounting to
-- that request, even when the next attempt is unchanged or fails.
CREATE PERFETTO TABLE nucleus_request_points AS
WITH stream AS (
  SELECT ts, upid, utid, id, name, NULL AS value FROM nucleus_spans
  WHERE name IN ('renderer.output_request','window-client.renderer.frame')
  UNION ALL SELECT ts, upid, utid, NULL, name, value FROM nucleus_points
), marked AS (
  SELECT *, max(id) OVER (PARTITION BY utid ORDER BY ts,id IS NULL) AS req FROM stream
)
SELECT s.id AS request_id, m.upid, m.utid, s.ts, s.dur, m.name, m.value
FROM marked m JOIN slice s ON s.id=m.req
WHERE m.ts>=s.ts AND m.ts<s.ts+s.dur;

-- Work waiting for a renderer's or a display's thread as each piece starts,
-- the piece itself included, and how long that piece waited.
CREATE PERFETTO TABLE nucleus_queues AS
SELECT ts, upid, utid,
       max(CASE WHEN name GLOB '*.queue_depth' THEN value END) AS depth,
       max(CASE WHEN name GLOB '*.queue_wait_ns' THEN value END) AS wait_ns
FROM (SELECT *, sum(name GLOB '*.queue_depth') OVER (PARTITION BY utid ORDER BY ts, name) AS piece
      FROM nucleus_points WHERE name GLOB 'swift.owner.*')
GROUP BY upid, utid, piece;

-- Reports are atomic process-track instants. Include submissions without
-- a display receipt and never use the time of a report as a join key.
CREATE PERFETTO TABLE nucleus_reports AS
SELECT t.upid,s.ts AS reported_ns,s.name,s.arg_set_id,
       extract_arg(s.arg_set_id,'debug.renderer') AS renderer,
       extract_arg(s.arg_set_id,'debug.attempt') AS attempt,
       extract_arg(s.arg_set_id,'debug.context') AS context,
       extract_arg(s.arg_set_id,'debug.serial') AS serial,
       extract_arg(s.arg_set_id,'debug.output') AS output,
       extract_arg(s.arg_set_id,'debug.generation') AS generation,
       extract_arg(s.arg_set_id,'debug.submission') AS submission
FROM slice s JOIN process_track t ON t.id=s.track_id
WHERE s.dur=0 AND s.name IN ('renderer.frame.started','renderer.frame.submitted',
                             'renderer.frame.ended','renderer.frame.completed',
                             'renderer.composition','renderer.retained','renderer.attachments',
                             'renderer.presented','renderer.vulkan.pass',
                             'renderer.vulkan.handoff',
                             'wayland.surface.commit','wayland.surface.feedback');

-- What became of each submission on the device. An unobserved one lost its
-- context first. A missing or repeated report leaves no row.
CREATE PERFETTO TABLE nucleus_completions AS
SELECT upid,context,serial,reported_ns AS completed_ns,
       extract_arg(arg_set_id,'debug.observed') AS observed,
       extract_arg(arg_set_id,'debug.gpu_ns') AS gpu_ns
FROM nucleus_reports WHERE name='renderer.frame.completed'
GROUP BY upid,context,serial HAVING count(*)=1;

-- Every report that an attempt made a submission. An attempt makes one at
-- most and no two share one, so a row with several submissions or claimants
-- is evidence of a fault and identifies nothing.
CREATE PERFETTO TABLE nucleus_claims AS
SELECT upid,renderer,attempt,context,serial,reported_ns AS submitted_ns,
       count(*) OVER (PARTITION BY upid,renderer,attempt) AS submissions,
       count(*) OVER (PARTITION BY upid,context,serial) AS claimants
FROM nucleus_reports WHERE name='renderer.frame.submitted';

-- One row per attempt to show a revision on an output, in the compositor and
-- in applications alike. An end or a completion the recording lacks, or
-- holds twice, stays unresolved and is never taken for a success.
-- An attempt's end names its submission again, or says that it made none.
-- `submitted` reads the two together: 'once', 'none', 'missing' for a
-- submission only the end reports, 'ambiguous' for reports that disagree
-- or repeat, and 'unresolved' without one end to go by.
CREATE PERFETTO TABLE nucleus_attempts AS
WITH starts AS (
  SELECT upid,renderer,attempt,output,reported_ns AS started_ns,
         extract_arg(arg_set_id,'debug.revision') AS revision
  FROM nucleus_reports WHERE name='renderer.frame.started'
  GROUP BY upid,renderer,attempt HAVING count(*)=1
), claims AS (
  SELECT upid,renderer,attempt,min(context) AS context,min(serial) AS serial,
         min(submitted_ns) AS submitted_ns,
         max(submissions)=1 AND max(claimants)=1 AS is_only
  FROM nucleus_claims GROUP BY upid,renderer,attempt
), ends AS (
  SELECT upid,renderer,attempt,context,serial,reported_ns AS ended_ns,
         extract_arg(arg_set_id,'debug.ending') AS ending,
         extract_arg(arg_set_id,'debug.submitted') AS submitted
  FROM nucleus_reports WHERE name='renderer.frame.ended'
  GROUP BY upid,renderer,attempt HAVING count(*)=1
), evidence AS (
  SELECT s.upid,s.renderer,s.attempt,
         CASE WHEN c.is_only=0 THEN 'ambiguous'
              WHEN c.is_only=1 AND e.submitted=0 THEN 'ambiguous'
              WHEN c.is_only=1 AND e.submitted=1
                AND (e.context IS NOT c.context OR e.serial IS NOT c.serial) THEN 'ambiguous'
              WHEN c.is_only=1 THEN 'once'
              WHEN e.submitted=0 THEN 'none' WHEN e.submitted=1 THEN 'missing'
              ELSE 'unresolved' END AS submitted
  FROM starts s
  LEFT JOIN claims c USING(upid,renderer,attempt)
  LEFT JOIN ends e USING(upid,renderer,attempt)
)
SELECT s.*,
       CASE e.ending WHEN 1 THEN 'accepted' WHEN 2 THEN 'unchanged' WHEN 3 THEN 'blocked'
            WHEN 4 THEN 'refused' WHEN 5 THEN 'withdrawn'
            WHEN 10 THEN 'failed: unavailable' WHEN 11 THEN 'failed: planning'
            WHEN 12 THEN 'failed: acquisition' WHEN 13 THEN 'failed: recording'
            WHEN 14 THEN 'failed: finalization' WHEN 15 THEN 'failed: exhausted'
            ELSE 'unresolved' END AS ending,
       e.ended_ns,v.submitted,c.context,c.serial,c.submitted_ns,
       CASE WHEN v.submitted='none' THEN 'nothing submitted'
            WHEN d.observed=1 THEN 'finished' WHEN d.observed=0 THEN 'unobserved'
            ELSE 'unresolved' END AS device,
       d.completed_ns,d.gpu_ns
FROM starts s
JOIN evidence v USING(upid,renderer,attempt)
LEFT JOIN ends e USING(upid,renderer,attempt)
LEFT JOIN claims c ON c.upid=s.upid AND c.renderer=s.renderer AND c.attempt=s.attempt
  AND v.submitted='once'
LEFT JOIN nucleus_completions d ON d.upid=c.upid AND d.context=c.context AND d.serial=c.serial;

-- What a Wayland compositor told an application of each frame it committed.
-- The times are the compositor's, on its presentation clock. Join
-- nucleus_attempts by upid, context and serial, never another process.
CREATE PERFETTO TABLE nucleus_surface_receipts AS
WITH commits AS (
  SELECT upid,context,serial,reported_ns AS committed_ns,
         extract_arg(arg_set_id,'debug.outcome') AS outcome,
         extract_arg(arg_set_id,'debug.buffer') AS buffer,
         extract_arg(arg_set_id,'debug.release_point') AS release_point
  FROM nucleus_reports WHERE name='wayland.surface.commit'
  GROUP BY upid,context,serial HAVING count(*)=1
), answers AS (
  SELECT upid,context,serial,reported_ns AS answered_ns,
         extract_arg(arg_set_id,'debug.outcome') AS outcome,
         extract_arg(arg_set_id,'debug.presented_ns') AS presented_ns,
         extract_arg(arg_set_id,'debug.target_ns') AS target_ns
  FROM nucleus_reports WHERE name='wayland.surface.feedback'
  GROUP BY upid,context,serial HAVING count(*)=1
)
SELECT c.upid,c.context,c.serial,c.buffer,c.release_point,c.committed_ns,
       CASE c.outcome WHEN 1 THEN 'committed' WHEN 2 THEN 'superseded'
            WHEN 3 THEN 'disconnected' END AS surface_commit,
       CASE a.outcome WHEN 1 THEN 'presented' WHEN 2 THEN 'discarded'
            WHEN 3 THEN 'unobserved' ELSE 'unresolved' END AS feedback,
       a.answered_ns,a.presented_ns,a.target_ns
FROM commits c LEFT JOIN answers a USING(upid,context,serial);

CREATE PERFETTO TABLE nucleus_compositions AS
WITH unique_reports AS (
  SELECT * FROM nucleus_reports WHERE name IN ('renderer.composition','renderer.retained')
  GROUP BY upid,context,serial,name HAVING count(*)=1
)
SELECT p.upid,p.context,p.serial,p.output,p.reported_ns,
       extract_arg(p.arg_set_id,'debug.operations') AS operations,
       extract_arg(p.arg_set_id,'debug.drawn_operations') AS drawn_operations,
       extract_arg(p.arg_set_id,'debug.clear_pixels') AS clear_pixels,
       extract_arg(p.arg_set_id,'debug.draw_pixels') AS draw_pixels,
       extract_arg(p.arg_set_id,'debug.skipped_draw_pixels') AS skipped_draw_pixels,
       extract_arg(p.arg_set_id,'debug.passes') AS passes,
       extract_arg(p.arg_set_id,'debug.intermediate_bytes') AS intermediate_bytes,
       extract_arg(r.arg_set_id,'debug.read_pixels') AS group_read_pixels,
       extract_arg(r.arg_set_id,'debug.write_pixels') AS group_write_pixels,
       extract_arg(r.arg_set_id,'debug.bytes') AS group_bytes
FROM unique_reports p LEFT JOIN unique_reports r ON r.name='renderer.retained'
 AND r.upid=p.upid AND r.context=p.context AND r.serial=p.serial
WHERE p.name='renderer.composition';

-- The display commits a frame after the renderer drew it, and the desktop
-- accepts it after that, so the request joins the three, never their times.
-- A client buffer the display refuses has its request drawn again, and the
-- last drawing is the one shown. A request without an accepted frame keeps
-- its attempt and has no submission. A window names its output at recording
-- and has no desktop request. Follow its context and serial to Wayland.
CREATE PERFETTO TABLE nucleus_stages AS
WITH commits AS (
  SELECT upid, output, frame_request, max(dur) AS atomic_commit_ns
  FROM nucleus_events WHERE name='display.commit' AND submission IS NOT NULL
  GROUP BY upid, output, frame_request HAVING count(*)=1
), requests AS (
  SELECT request_id, upid, utid, ts, dur AS dispatch_ns,
       max(CASE WHEN name='frame.request_id' THEN value END) AS frame_request,
       coalesce(max(CASE WHEN name='swift.renderer.request.output_id' THEN value END),
                max(CASE WHEN name='swift.renderer.record.output_id' THEN value END)) AS output,
       max(CASE WHEN name GLOB 'frame.reason.*' THEN substr(name,14) END) AS reason,
       max(CASE WHEN name GLOB 'frame.attempt.*' THEN substr(name,15) END) AS attempt,
       max(CASE WHEN name='swift.renderer.record.prepared_age_ns' THEN value END) AS prepared_age_ns,
       max(CASE WHEN name='swift.renderer.record.conversion' THEN value END) AS conversion,
       max(CASE WHEN name='swift.renderer.record.direct' THEN value END) AS direct_target,
       max(CASE WHEN name='swift.renderer.record.copies' THEN value END) AS copies,
       max(CASE WHEN name='swift.renderer.frame.tree_snapshot_ns' THEN value END) AS tree_snapshot_ns,
       max(CASE WHEN name='swift.renderer.frame.plan_ns' THEN value END) AS plan_ns,
       max(CASE WHEN name='swift.renderer.frame.resource_summary_ns' THEN value END) AS summary_ns,
       max(CASE WHEN name='swift.renderer.frame.resolve_ns' THEN value END) AS resolve_ns,
       max(CASE WHEN name='swift.renderer.frame.accumulator_ns' THEN value END) AS accumulator_ns,
       max(CASE WHEN name='swift.renderer.frame.damage_ns' THEN value END) AS damage_ns,
       max(CASE WHEN name='swift.renderer.frame.composite_ns' THEN value END) AS composite_ns,
       max(CASE WHEN name='swift.renderer.frame.blit_ns' THEN value END) AS blit_ns,
       max(CASE WHEN name='swift.renderer.frame.frame_snap_ns' THEN value END) AS frame_snap_ns,
       max(CASE WHEN name='swift.renderer.frame.submit_ns' THEN value END) AS submit_ns,
       max(CASE WHEN name='swift.renderer.frame.submission_resolve_ns' THEN value END) AS submission_resolve_ns,
       max(CASE WHEN name='swift.renderer.frame.submission_retire_ns' THEN value END) AS submission_retire_ns,
       max(CASE WHEN name='swift.renderer.frame.submission_write_ns' THEN value END) AS submission_write_ns,
       max(CASE WHEN name='swift.renderer.frame.submission_encode_ns' THEN value END) AS submission_encode_ns,
       max(CASE WHEN name='swift.renderer.frame.queue_call_ns' THEN value END) AS queue_call_ns,
       max(CASE WHEN name='swift.renderer.frame.compiled_pipelines' THEN value END) AS compiled_pipelines,
       max(CASE WHEN name='swift.renderer.frame.record_total_ns' THEN value END) AS record_total_ns,
       max(CASE WHEN name='swift.renderer.frame.damage_rects' THEN value END) AS damage_rects,
       max(CASE WHEN name='swift.renderer.frame.damage_pixels' THEN value END) AS damage_pixels,
       max(CASE WHEN name='swift.renderer.record.context' THEN value END) AS context,
       max(CASE WHEN name='swift.renderer.record.serial' THEN value END) AS serial,
       max(CASE WHEN name='swift.renderer.frame.full_damage' THEN value END) AS full_damage,
       max(CASE WHEN name='swift.renderer.frame.unique_textures' THEN value END) AS unique_textures,
       max(CASE WHEN name='swift.renderer.frame.paint_requests' THEN value END) AS paint_requests,
       max(CASE WHEN name='swift.renderer.frame.shadow_materials' THEN value END) AS shadow_materials,
       max(CASE WHEN name='swift.renderer.frame.backdrop_blur_regions' THEN value END) AS backdrop_blur_regions,
       max(CASE WHEN name='swift.renderer.frame.fence_export_ns' THEN value END) AS fence_export_ns,
       sum(CASE WHEN name='swift.producer.paint.hit_ns' THEN value ELSE 0 END) AS paint_hit_ns,
       sum(CASE WHEN name='swift.producer.paint.miss_ns' THEN value ELSE 0 END) AS paint_miss_ns,
       sum(CASE WHEN name='swift.producer.shadow.hit_ns' THEN value ELSE 0 END) AS shadow_hit_ns,
       sum(CASE WHEN name='swift.producer.shadow.miss_ns' THEN value ELSE 0 END) AS shadow_miss_ns
  FROM nucleus_request_points GROUP BY request_id
), attempts AS (
  SELECT *, CASE WHEN frame_request IS NOT NULL THEN
    request_id = max(request_id) OVER (PARTITION BY upid,output,frame_request) END AS last_drawing
  FROM requests
)
SELECT r.*,p.operations,p.drawn_operations,p.clear_pixels,p.draw_pixels,
       p.skipped_draw_pixels,p.group_read_pixels,p.group_write_pixels,p.group_bytes,
       p.passes,p.intermediate_bytes,
       c.atomic_commit_ns, f.generation, f.submission, f.direct, f.terminal, f.flip_ns,
       f.ready_margin_ns, f.submit_to_flip_ns
FROM attempts r
LEFT JOIN nucleus_compositions p USING(upid,output,context,serial)
LEFT JOIN nucleus_frames f ON f.upid=r.upid AND f.output=r.output
  AND f.frame_request=r.frame_request AND r.last_drawing
LEFT JOIN commits c ON c.upid=r.upid AND c.output=r.output
  AND c.frame_request=r.frame_request AND r.last_drawing;

-- Use the monotonic input and last verified flip to bound the search.
-- Pass zero for an unknown visual. Multiple changed commits are ambiguous.
CREATE PERFETTO FUNCTION nucleus_response(input_ns LONG, through_ns LONG, visual LONG)
RETURNS TABLE (outcome STRING, surface LONG, commit_id LONG, commit_ns LONG, applied_ns LONG,
               submission LONG, flip_ns LONG, release_ns LONG, ready_margin_ns LONG)
AS
WITH candidates AS (
  SELECT upid,output,generation,surface,commit_id,commit_ns,applied_ns,release_ns,
         min(flip_ns) AS first_flip
  FROM nucleus_views
  WHERE commit_ns >= $input_ns AND flip_ns BETWEEN $input_ns AND $through_ns
    AND ($visual=0 OR surface=$visual)
  GROUP BY upid,output,generation,surface,commit_id
), unique_match AS (
  SELECT * FROM candidates WHERE (SELECT count(*) FROM candidates)=1
)
SELECT CASE WHEN f.submission IS NULL THEN 'unresolved' ELSE 'presented' END AS outcome,
       c.surface,c.commit_id,c.commit_ns,c.applied_ns,f.submission,c.first_flip AS flip_ns,
       c.release_ns,f.ready_margin_ns
FROM (SELECT 1) LEFT JOIN unique_match c ON true
LEFT JOIN nucleus_frames f ON f.upid=c.upid AND f.output=c.output
   AND f.generation=c.generation AND f.flip_ns=c.first_flip;

-- Per-output nearest-rank tails. Filter by a measured interval first for
-- matched comparisons. Never pool across sessions or hardware.
CREATE PERFETTO VIEW nucleus_stage_distributions AS
WITH shown AS (
  SELECT * FROM nucleus_stages WHERE terminal='desktop.flip' AND flip_ns IS NOT NULL AND direct=0
), samples AS (
  SELECT s.upid,s.output,s.generation,p.name,p.value
  FROM shown s JOIN nucleus_request_points p USING (request_id,upid)
  WHERE p.name GLOB 'swift.renderer.frame.*_ns'
  UNION ALL
  SELECT upid,output,generation,'display.commit_ns',atomic_commit_ns
  FROM shown WHERE atomic_commit_ns IS NOT NULL
), ranked AS (
  SELECT *, row_number() OVER (PARTITION BY upid,output,generation,name ORDER BY value) AS n,
         count(*) OVER (PARTITION BY upid,output,generation,name) AS total
  FROM samples
)
SELECT upid,output,generation,name,count(*) AS samples,
       min(CASE WHEN 100*n>=50*total THEN value END) AS p50,
       min(CASE WHEN 100*n>=95*total THEN value END) AS p95,
       min(CASE WHEN 100*n>=99*total THEN value END) AS p99,
       max(value) AS worst
FROM ranked GROUP BY upid,output,generation,name;

-- A completion has an identity even when the display has no usable timestamp.
-- The offer follows GPU submission. Subtracting the entire measured GPU span
-- gives only a lower bound on time outside that span between offer and signal.
CREATE PERFETTO TABLE nucleus_gpu AS
WITH reports AS (
  SELECT *, count(*) OVER (PARTITION BY upid,output,generation,submission) AS reports,
         extract_arg(arg_set_id,'debug.acquires') AS acquires,
         extract_arg(arg_set_id,'debug.acquire_ns') AS acquire_ns,
         extract_arg(arg_set_id,'debug.offered_ns') AS offered_ns,
         extract_arg(arg_set_id,'debug.accepted_ns') AS accepted_ns,
         extract_arg(arg_set_id,'debug.render_complete_ns') AS render_complete_ns
  FROM nucleus_reports WHERE name='renderer.presented'
)
SELECT f.upid,f.output,f.generation,f.submission,f.serial,f.flip_ns,f.ready_margin_ns,
       g.context,d.gpu_ns,g.acquires,g.offered_ns,g.accepted_ns,g.render_complete_ns,
       g.acquire_ns-g.accepted_ns AS acquire_after_submit_ns,
       g.render_complete_ns-g.accepted_ns AS fence_after_submit_ns,
       g.render_complete_ns-g.offered_ns AS fence_after_offer_ns,
       max(0,g.render_complete_ns-g.offered_ns-d.gpu_ns) AS outside_gpu_min_ns
FROM reports g JOIN nucleus_frames f USING(upid,output,generation,submission,serial)
LEFT JOIN nucleus_completions d USING(upid,context,serial)
WHERE g.reports=1 AND f.direct=0 AND f.serial>0;

-- Bind roles per submission. Surface IDs can recur with a different role.
-- Keep missing or ambiguous bindings out of the attribution.
CREATE PERFETTO TABLE nucleus_attachments AS
WITH bindings AS (
  SELECT upid,context,serial,arg_set_id FROM nucleus_reports
  WHERE name='renderer.attachments'
  GROUP BY upid,context,serial HAVING count(*)=1
), surfaces AS (
  SELECT upid,context,serial,substr(a.key,7) AS attachment,a.int_value AS resource
  FROM bindings b JOIN args a USING(arg_set_id)
  WHERE a.key IN ('debug.composition','debug.target','debug.pointer_blend','debug.retained')
    AND a.int_value>0
)
SELECT * FROM surfaces GROUP BY upid,context,serial,resource HAVING count(*)=1;

-- These instants date the reports. The queries measure duration only.
-- A recording identifies actual Vulkan passes even when Graphite splits
-- or merges the scene's draws. The native renderer's passes have none.
-- Never infer a pass role from its extent.
CREATE PERFETTO TABLE nucleus_pass_reports AS
SELECT s.upid,s.reported_ns,s.context,s.serial,
       extract_arg(s.arg_set_id,'debug.recording') AS recording,
       nullif(extract_arg(s.arg_set_id,'debug.resource'),0) AS resource,
       extract_arg(s.arg_set_id,'debug.pass') AS pass,
       extract_arg(s.arg_set_id,'debug.passes') AS passes,
       extract_arg(s.arg_set_id,'debug.width') AS width,
       extract_arg(s.arg_set_id,'debug.height') AS height,
       extract_arg(s.arg_set_id,'debug.elapsed_ns') AS pass_ns
FROM nucleus_reports s WHERE s.name='renderer.vulkan.pass';

-- A dropped, repeated or inconsistent report invalidates the set. Join
-- nucleus_gpu or nucleus_attempts by upid, context and serial. The display's
-- names for the frame stay null where it sent no receipt, or several.
-- A native frame can follow the paintings Graphite drew for it, under one
-- serial. The two number their images apart, and the frame's roles are its own.
CREATE PERFETTO TABLE nucleus_passes AS
WITH complete AS (
  SELECT upid,context,serial,count(recording)<count(*) AS native
  FROM nucleus_pass_reports
  GROUP BY upid,context,serial
  HAVING count(*)=min(passes) AND max(passes)=count(*)
     AND count(DISTINCT pass)=count(*) AND min(pass)=1 AND max(pass)=count(*)
     AND count(DISTINCT recording)<=1
     AND count(*)=sum(CASE WHEN context>0 AND ifnull(recording,1)>0 AND serial>0
                        AND passes BETWEEN 1 AND 128
                        AND width>0 AND height>0 AND pass_ns>=0 THEN 1 ELSE 0 END)
), shown AS (
  SELECT upid,context,serial,output,generation,submission
  FROM nucleus_reports WHERE name='renderer.presented'
  GROUP BY upid,context,serial HAVING count(*)=1
)
SELECT p.*,s.output,s.generation,s.submission,a.attachment FROM nucleus_pass_reports p
JOIN complete c USING(upid,context,serial)
LEFT JOIN shown s USING(upid,context,serial)
LEFT JOIN nucleus_attachments a
  ON a.upid=p.upid AND a.context=p.context AND a.serial=p.serial AND a.resource=p.resource
  AND c.native=(p.recording IS NULL);

-- How long a native frame took to have what Graphite painted for it ready to be
-- sampled. That comes before its first pass, and belongs to its GPU time.
CREATE PERFETTO TABLE nucleus_handoffs AS
SELECT upid,context,serial,extract_arg(arg_set_id,'debug.elapsed_ns') AS handoff_ns
FROM nucleus_reports WHERE name='renderer.vulkan.handoff'
GROUP BY upid,context,serial HAVING count(*)=1;

-- A client upload may retire after a later frame begins. The tracing
-- callback reports the sequence of the first image in the submission.
CREATE PERFETTO TABLE nucleus_transfers AS
WITH facts AS (
  SELECT *,sum(name='swift.renderer.transfer.completed')
       OVER (PARTITION BY utid ORDER BY ts ROWS UNBOUNDED PRECEDING) AS report
  FROM nucleus_points WHERE name IN
    ('swift.renderer.transfer.completed','swift.renderer.transfer.gpu_ns')
), retired AS (
  SELECT upid, min(ts) AS retired_ns,
    max(CASE WHEN name='swift.renderer.transfer.completed' THEN value END) AS batch,
    max(CASE WHEN name='swift.renderer.transfer.gpu_ns' THEN value END) AS transfer_ns
  FROM facts GROUP BY utid,report HAVING count(*)=count(DISTINCT name)
), issued AS (
  SELECT upid, request_id,
    max(CASE WHEN name='swift.renderer.transfer.batch' THEN value END) AS batch,
    max(CASE WHEN name='swift.renderer.transfer.bytes' THEN value END) AS bytes
  FROM nucleus_request_points WHERE name GLOB 'swift.renderer.transfer.*'
  GROUP BY upid,request_id HAVING count(CASE WHEN name='swift.renderer.transfer.batch' THEN 1 END)=1
), unique_batches AS (
  SELECT * FROM issued GROUP BY upid,batch HAVING count(*)=1
)
SELECT i.*,r.retired_ns,r.transfer_ns,s.output,s.generation,s.submission,s.flip_ns
FROM unique_batches i LEFT JOIN retired r USING (upid,batch)
JOIN nucleus_stages s USING (upid,request_id);

-- Work before or during a rendering turn can overlap the frame. Keep
-- these component times apart instead of summing inclusive durations.
CREATE PERFETTO VIEW nucleus_request_spans AS
SELECT r.upid,r.output,r.generation,r.submission,r.request_id,s.ts,s.dur,s.name
FROM nucleus_stages r JOIN nucleus_spans s
  ON s.utid=r.utid AND s.ts>=r.ts AND s.ts+s.dur<=r.ts+r.dispatch_ns
WHERE s.name IN ('renderer.client_upload_batch','renderer.runtime_effect_compile',
   'renderer.image_adoption','renderer.snapshot_capture');

-- Exclusive wall-time attribution on the dispatch thread. Require coverage
-- before interpreting the totals. A sleep alone cannot identify a lock.
CREATE PERFETTO VIEW nucleus_dispatch_windows AS
SELECT ts,dur,utid,id AS request_id FROM nucleus_spans
WHERE name IN ('renderer.output_request','window-client.renderer.frame');
CREATE VIRTUAL TABLE nucleus_schedule USING SPAN_JOIN(
  nucleus_dispatch_windows PARTITIONED utid, thread_state PARTITIONED utid);
CREATE PERFETTO TABLE nucleus_dispatch_cost AS
SELECT request_id, sum(dur) AS covered_ns,
       sum(CASE WHEN state='Running' THEN dur ELSE 0 END) AS running_ns,
       sum(CASE WHEN state IN ('R','R+') THEN dur ELSE 0 END) AS runnable_ns,
       sum(CASE WHEN state NOT IN ('Running','R','R+') THEN dur ELSE 0 END) AS blocked_ns
FROM nucleus_schedule GROUP BY request_id;

-- Scope to the known client process and one verified input interval.
-- Nested intervals overlap. Ambiguous or incomplete publication stays null.
CREATE PERFETTO TABLE nucleus_client_spans AS
SELECT th.upid,s.ts,s.dur,s.name
FROM slice s JOIN thread_track tt ON s.track_id=tt.id
JOIN thread th USING (utid)
WHERE s.dur>=0 AND s.name IN ('nucleus.window_scene.publish','nucleus.view_layer.publish',
  'window-client.renderer.frame','Snap Recording','CreateGraphicsPipeline-CacheLookupOrCompile',
  'renderer.runtime_effect_compile','renderer.image_adoption');

CREATE PERFETTO FUNCTION nucleus_client(client LONG, handler_ns LONG, commit_ns LONG)
RETURNS TABLE (publication_ns LONG, handler_to_snapshot_ns LONG, snapshot_to_commit_ns LONG,
               frame_ns LONG, snap_ns LONG, pipeline_ns LONG, effect_ns LONG)
AS
WITH work AS (
  SELECT name,ts,dur FROM nucleus_client_spans
  WHERE upid=$client AND ts >= $handler_ns AND ts+dur <= $commit_ns
), sample AS (
  SELECT max(CASE WHEN name='nucleus.window_scene.publish' THEN ts+dur END) AS published,
     max(CASE WHEN name='window-client.renderer.frame' THEN ts END) AS start,
     max(CASE WHEN name='window-client.renderer.frame' THEN dur END) AS frame,
     sum(CASE WHEN name='Snap Recording' THEN dur END) AS snap,
     sum(CASE WHEN name='CreateGraphicsPipeline-CacheLookupOrCompile' THEN dur END) AS pipeline,
     sum(CASE WHEN name='renderer.runtime_effect_compile' THEN dur END) AS effect
  FROM work HAVING sum(name='nucleus.window_scene.publish')=1 AND sum(name='window-client.renderer.frame')=1
)
SELECT published AS publication_ns,published-$handler_ns AS handler_to_snapshot_ns,
       $commit_ns-published AS snapshot_to_commit_ns,frame AS frame_ns,snap AS snap_ns,
       pipeline AS pipeline_ns,effect AS effect_ns
FROM (SELECT 1) LEFT JOIN sample ON published<=start;

-- A resume delay is a service observation. It does not prove a specific
-- key was ready. Keep the observed interval for overlap with frame stages.
CREATE PERFETTO VIEW nucleus_service_waits AS
SELECT extract_arg(t.dimension_arg_set_id,'upid') AS upid, t.name, c.ts,
       cast(c.value AS integer) AS dur
FROM counter c JOIN counter_track t ON t.id=c.track_id
WHERE t.name IN ('swift.runtime.loop.main_actor_resume_ns','Wayland ready delay (ns)',
                 'Wayland service (ns)','swift.shell.loop.main_actor_resume_ns');

-- One row per attachment import, even if the surface never appeared.
-- A global owns these storage labels. Drop ambiguous probes on restart.
-- created counts Vulkan images bound to imported memory, reused an import
-- the buffer object kept, idle or held by another attachment, wrapped the
-- recorder images made over a new import, and duplicates the descriptors
-- the creation took. A probe's import serves the buffer's first attachment.
CREATE PERFETTO TABLE nucleus_imports AS
WITH probes AS (
  SELECT upid,buffer_id,ts AS probe_ts,dur AS probe_ns,created AS probe_created
  FROM nucleus_events
  WHERE name='renderer.buffer_probe' AND imported=1 AND buffer_id>0
  GROUP BY upid,buffer_id HAVING count(*)=1
)
SELECT i.upid,i.buffer_id,i.use,i.ts,i.dur AS import_ns,i.imported,p.probe_ns,
       p.probe_created,i.created,i.reused,i.wrapped,i.duplicates,
       row_number() OVER (PARTITION BY i.upid,i.buffer_id ORDER BY i.ts) AS observed_use
FROM nucleus_events i LEFT JOIN probes p
  ON p.upid=i.upid AND p.buffer_id=i.buffer_id AND p.probe_ts<i.ts
WHERE i.name='renderer.buffer_import' AND i.buffer_id>0;

-- One row per capture into a client's buffer: created counts a new import
-- of the destination, reused the one its buffer object kept.
CREATE PERFETTO VIEW nucleus_capture_imports AS
SELECT upid,buffer_id,ts,dur AS import_ns,created,reused,duplicates
FROM nucleus_events WHERE name='renderer.capture_import' AND buffer_id>0;

-- Name only the first observed boundary beyond target. Later work may
-- overlap. In particular, a late fence does not identify a slow shader.
CREATE PERFETTO VIEW nucleus_deadlines AS
SELECT f.upid,f.output,f.generation,f.submission,f.target,f.ready_margin_ns,
       f.flip_ns-f.target AS flip_error_ns,
       CASE WHEN f.terminal='desktop.discard' THEN 'discarded'
            WHEN f.flip_ns IS NULL OR f.target IS NULL THEN 'unresolved'
            WHEN f.latch>f.target THEN 'latch'
            WHEN f.scene>f.target THEN 'scene'
            WHEN g.render_complete_ns>f.target AND g.render_complete_ns<=g.accepted_ns
                 THEN 'render fence'
            WHEN f.submit>f.target THEN 'submit'
            WHEN f.direct=1 THEN 'direct'
            WHEN g.fence_after_submit_ns IS NULL OR f.ready_ns IS NULL THEN 'unresolved'
            WHEN f.ready_ns>f.target THEN 'render fence'
            ELSE 'ready by target' END AS boundary,
       g.acquire_after_submit_ns,g.gpu_ns,g.outside_gpu_min_ns
FROM nucleus_frames f LEFT JOIN nucleus_gpu g USING(upid,output,generation,submission);

-- A duration must exceed the whole scene budget to establish an overrun
-- on its own. GPU execution can begin before KMS accepts the frame and
-- can include an external wait. A queue residual proves neither cause.
CREATE PERFETTO FUNCTION nucleus_render_evidence(
    budget LONG, accepted LONG, ready LONG, producer LONG,
    acquires LONG, acquire LONG, gpu LONG
) RETURNS STRING AS
SELECT CASE
    WHEN $budget IS NULL OR $budget<=0 OR $accepted IS NULL OR $accepted<0 THEN 'unresolved'
    WHEN $producer>$budget AND $producer<=$accepted THEN 'producer'
    WHEN $ready IS NULL OR $ready<$accepted OR $acquire>$ready THEN 'unresolved'
    WHEN $ready<=$budget THEN 'ready by target'
    WHEN $accepted<=$budget AND $acquires>0 AND $acquire>$budget THEN 'client acquire'
    WHEN $acquires=0 AND $acquire IS NULL AND $gpu>$budget AND $gpu<=$ready THEN 'GPU execution'
    ELSE 'unresolved' END;

-- Atomic acceptance can follow a render fence by an arbitrary interval.
CREATE PERFETTO VIEW nucleus_render_controls AS
WITH samples AS (
  SELECT f.upid,f.output,f.generation,f.submission,f.serial,d.boundary,
         f.target-f.scene AS budget_ns,
         g.accepted_ns-f.scene AS accepted_ns,
         f.ready_ns-f.scene AS ready_ns,
         s.paint_hit_ns+s.paint_miss_ns+s.shadow_hit_ns+s.shadow_miss_ns AS producer_ns,
         g.acquires,g.acquire_after_submit_ns,g.gpu_ns,s.damage_pixels,s.conversion,f.pipelines
  FROM nucleus_frames f JOIN nucleus_deadlines d USING(upid,output,generation,submission)
  LEFT JOIN nucleus_gpu g USING(upid,output,generation,submission)
  LEFT JOIN nucleus_stages s USING(upid,output,generation,submission)
  WHERE f.direct=0
)
SELECT *, CASE WHEN boundary IN ('submit','render fence','ready by target') THEN
    nucleus_render_evidence(budget_ns,accepted_ns,ready_ns,producer_ns,
                            acquires,accepted_ns+acquire_after_submit_ns,gpu_ns)
    ELSE 'unresolved' END AS evidence
FROM samples;

-- Select a single session by its primary submissions, including covered
-- and direct scanout. Cross-check the returned keys against the watch.
-- Receipts and unscored images still belong to the transition.
CREATE PERFETTO FUNCTION nucleus_transition(
    output_id LONG, binding LONG, first_id LONG, last_id LONG, expected_frames LONG
) RETURNS TABLE (
    upid LONG, output LONG, generation LONG, submission LONG, flip_ns LONG,
    receipt_only LONG, missed_deadline LONG,
    interval_ns LONG, ready_margin_ns LONG, boundary STRING, gpu_ns LONG,
    dispatch_ns LONG, blocked_ns LONG
) AS
WITH candidates AS (
  SELECT upid,output,generation
  FROM nucleus_frames
  WHERE output=$output_id AND generation=$binding AND submission BETWEEN $first_id AND $last_id
  GROUP BY upid,output,generation
  HAVING min(submission)=$first_id AND max(submission)=$last_id
     AND count(*)=$expected_frames
     AND count(DISTINCT submission)=$expected_frames
     AND sum(CASE WHEN terminal='desktop.flip' THEN 1 ELSE 0 END)=$expected_frames
)
SELECT f.upid,f.output,f.generation,f.submission,f.flip_ns,f.receipt_only,f.missed_deadline,
       f.flip_ns-lag(f.flip_ns) OVER (ORDER BY f.submission) AS interval_ns,
       f.ready_margin_ns,d.boundary,d.gpu_ns,s.dispatch_ns,
       CASE WHEN c.covered_ns=s.dispatch_ns THEN c.blocked_ns END AS blocked_ns
FROM candidates JOIN nucleus_frames f USING(upid,output,generation)
LEFT JOIN nucleus_deadlines d USING(upid,output,generation,submission)
LEFT JOIN nucleus_stages s USING(upid,output,generation,submission)
LEFT JOIN nucleus_dispatch_cost c USING(request_id)
WHERE (SELECT count(*) FROM candidates)=1 AND f.submission BETWEEN $first_id AND $last_id;
