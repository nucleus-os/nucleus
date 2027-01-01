import Glibc
internal import BitmeadowConfig

/// What night light shows at one moment, and how long that holds.
struct NightLightState: Equatable {
    /// The white point every output shifts to; nil for no shift.
    var kelvin: Double?
    /// Seconds until the state next changes; nil when it never does.
    var holdsForSeconds: Double?
}

extension NightLightConfig {
    /// The state at `secondOfDay` seconds past local midnight.
    ///
    /// Strength rises from nothing to full over `fadeMinutes` after
    /// `schedule.from` and falls back over the same span after `schedule.to`,
    /// evenly in mireds (millions over kelvin), where equal steps look equally
    /// warmer. A fade steps every few seconds, each step well under what an
    /// eye notices.
    func state(atSecondOfDay secondOfDay: Double) -> NightLightState {
        guard enabled, temperature < 6_500 else { return NightLightState() }
        guard let schedule,
            let from = NightLightSchedule.minuteOfDay(schedule.from),
            let to = NightLightSchedule.minuteOfDay(schedule.to),
            from != to
        else { return NightLightState(kelvin: temperature) }
        let day = 86_400.0
        let fade = Double(Self.fadeMinutes * 60)
        let fromSecond = Double(from * 60)
        let intoNight =
            secondOfDay >= fromSecond ? secondOfDay - fromSecond : secondOfDay - fromSecond + day
        let nightLength = Double(((to - from) % 1_440 + 1_440) % 1_440 * 60)
        let strength: Double
        let nextChange: Double
        if intoNight < nightLength {
            strength = min(1, intoNight / fade)
            nextChange = intoNight < fade ? Self.fadeStepSeconds : nightLength - intoNight
        } else {
            let intoDay = intoNight - nightLength
            strength = max(0, 1 - intoDay / fade)
            nextChange = intoDay < fade ? Self.fadeStepSeconds : day - intoNight
        }
        guard strength > 0 else { return NightLightState(holdsForSeconds: nextChange) }
        let daylight = 1e6 / 6_500
        let mired = daylight + strength * (1e6 / temperature - daylight)
        return NightLightState(kelvin: 1e6 / mired, holdsForSeconds: nextChange)
    }

    /// Seconds between a fade's steps: over a 30-minute fade from daylight
    /// to 1000 K, each step moves under four mireds.
    static let fadeStepSeconds = 10.0
}

/// Seconds past midnight in the session's local time zone.
func localSecondOfDay() -> Double {
    var now = timespec()
    unsafe clock_gettime(CLOCK_REALTIME, &now)
    var seconds = now.tv_sec
    // `tm` carries the zone name's C string.
    var local = unsafe tm()
    guard unsafe localtime_r(&seconds, &local) != nil else { return 0 }
    return unsafe Double(local.tm_hour * 3_600 + local.tm_min * 60 + local.tm_sec)
        + Double(now.tv_nsec) / 1e9
}
