# Shell calendar and weather plan

Status: active. Start after Phase 3 of
[control center](shell-control-center-plan.md).

## Invariant

Nothing about the user leaves the machine unless they turned that feature
on. Weather sends a position to a provider and calendar accounts contact
their servers; both are off until enabled, and each states what it sends.
Network clients, credentials and parsers of remote data run in a service
process apart from the shell. The shell receives typed snapshots and never
holds an account password.

## Current state

The clock shows the time. No location service, weather or calendar exists.
Native shell completion Phase 1 adds the GeoClue location projection for
night light.

## Phase 1 — Location and time

Reuse the location projection of native shell completion Phase 1 and add a
stated place by name with coordinates. Publish the day's sunrise and sunset
from the same solar equations to the appearance schedule and to widgets.
Add named time zones for clocks and the locale's first weekday.

Gate: sunrise and sunset agree with the compositor's night light schedule
at the same position; revoking precise location returns every consumer to
the time-zone estimate; a second clock shows another zone across a daylight
saving change.

## Phase 2 — Weather

Add the information service process and a weather client for one provider.
Weather is off by default; enabling it states that the position, rounded to
about ten kilometers, is sent to the provider. Fetch current conditions and
hourly and daily forecasts in the configured units, cache them, and refresh
on a coarse interval and when a consumer becomes visible.

Publish the snapshot to the weather widget and the control center module.

Gate: fixtures serve valid, malformed, slow and failing responses; the
snapshot keeps the last good value with its age; no request is made while
weather is off or with no position; the service's loss leaves the shell
responsive.

## Phase 3 — Calendar accounts

Add read-only calendar sources to the service: CalDAV with discovery, an
ICS address, and a local directory of calendar files watched for change.
Account credentials live in the Secret Service. Parse iCalendar with
bounded input: events, time zones, recurrence rules expanded within a
window, exceptions and alarms. Merge the same event seen through two
sources and keep a sealed cache.

Google accounts need an OAuth client that Nucleus has registered. They are
not part of this phase.

Gate: fixture servers cover discovery, authentication failure, a changed
event, a deleted calendar, malformed and oversized data, and recurrence
across a daylight saving change; the cache is unreadable without its key;
a removed account deletes its credentials and cache.

## Phase 4 — Calendar surfaces

Show events in the calendar module's month grid and day list: time, title,
place and a meeting link that opens through the launch contract. Hide past
events after a threshold. Raise an event's alarm as a notification through
the shell's own store. A day's secondary action opens the calendar
application.

Gate: an event added on the server appears after the next sync without a
restart; an alarm fires once at its time in virtual time and survives a
shell restart; the module passes keyboard and accessibility traversal.
Record the service boundary in [shell architecture](shell-architecture.md).
