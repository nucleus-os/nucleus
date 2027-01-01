# Shell calendar and weather plan

Status: active. Start in [native shell completion](native-shell-completion-plan.md)
Phase 4. Extend the month grid from [control center](shell-control-center-plan.md)
Phase 3.

## Invariant

Nothing about the user leaves the machine unless they turned that feature
on. Weather sends a position to a provider and calendar accounts contact
their servers; both are off until enabled, and each states what it sends.
Network clients, credentials and parsers of remote data run in a service
process apart from the shell. The shell receives typed snapshots and never
holds an account password.

Apply [offline mode](shell-configuration-and-control-plan.md#phase-4--shell-schema-and-offline-mode)
in the information service before starting any request. Cancel active
fetches and suspend refresh and retry timers while offline. Keep local
calendars and cached results available with their age.

## Current state

The clock shows the time. No location service, weather or calendar exists.
Native shell completion Phase 1 adds the GeoClue location projection for
night light.

## Phase 1 — Location and time

Reuse the location and solar schedule from native shell completion Phase 1.
Add a named place with coordinates and show its sunrise and sunset. Reuse
the time zones from [bar and widgets](shell-bar-and-widgets-plan.md) Phase 2
and the first weekday from [localization](shell-localization-plan.md) Phase 2.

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

Add the control center weather module over this snapshot. The weather
widget uses it in [bar and widgets](shell-bar-and-widgets-plan.md) Phase 5.

Gate: fixtures serve valid, malformed, slow and failing responses; the
snapshot keeps the last good value with its age; no request is made while
weather is off, offline or without a position. Repeat control center
traversal and service loss with the module open.

## Phase 3 — Calendar accounts

Add read-only calendar sources to the service: CalDAV with discovery, an
ICS address, and a local directory of calendar files watched for change.
Account credentials live in the Secret Service. Parse iCalendar with
bounded input: events, time zones, recurrence rules expanded within a
window, exceptions and alarms. Merge the same event seen through two
sources and keep a sealed cache.

Google accounts need an OAuth client that Bitmeadow has registered. They are
not part of this phase.

Gate: fixture servers cover discovery, authentication failure, a changed
event, a deleted calendar, malformed and oversized data, and recurrence
across a daylight saving change; the cache is unreadable without its key;
a removed account deletes its credentials and cache. Switch offline during
sync and restart the service. Require no remote attempts until online and
continued updates from the local directory.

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
