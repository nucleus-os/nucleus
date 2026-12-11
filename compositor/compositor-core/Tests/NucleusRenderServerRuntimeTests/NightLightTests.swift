import NucleusConfig
import Testing

@testable import NucleusRenderServerRuntime

/// Night light over a day: off, fading in after `from`, full through the
/// night, fading out after `to`, with each state saying how long it holds.
@Suite struct NightLightTests {
    private static let evening = NightLightConfig(
        enabled: true, temperature: 3000, schedule: NightLightSchedule(from: "21:00", to: "07:00"))

    private static func at(_ hour: Int, _ minute: Int = 0) -> Double {
        Double(hour * 3_600 + minute * 60)
    }

    @Test func offAndUnscheduledStatesNeverChange() {
        #expect(NightLightConfig.defaults.state(atSecondOfDay: 0) == NightLightState())
        let always = NightLightConfig(enabled: true, temperature: 4000)
        #expect(always.state(atSecondOfDay: Self.at(12)) == NightLightState(kelvin: 4000))
        let daylight = NightLightConfig(enabled: true, temperature: 6500)
        #expect(daylight.state(atSecondOfDay: Self.at(23)) == NightLightState())
    }

    @Test func aScheduleSpanningMidnightFadesInHoldsAndFadesOut() throws {
        let midday = Self.evening.state(atSecondOfDay: Self.at(12))
        #expect(midday.kelvin == nil)
        #expect(midday.holdsForSeconds == Self.at(9))

        // Halfway into the fade: halfway in mireds, not in kelvin.
        let fading = Self.evening.state(atSecondOfDay: Self.at(21, 15))
        let kelvin = try #require(fading.kelvin)
        let mired = (1e6 / 6_500 + 1e6 / 3_000) / 2
        #expect(abs(kelvin - 1e6 / mired) < 1)
        #expect(fading.holdsForSeconds == NightLightConfig.fadeStepSeconds)

        let night = Self.evening.state(atSecondOfDay: Self.at(2))
        #expect(night.kelvin.map { abs($0 - 3_000) < 1e-6 } == true)
        #expect(night.holdsForSeconds == Self.at(5))

        let morning = Self.evening.state(atSecondOfDay: Self.at(7, 29))
        #expect(morning.kelvin.map { $0 > 6_000 && $0 < 6_500 } == true)
        let day = Self.evening.state(atSecondOfDay: Self.at(7, 30))
        #expect(day.kelvin == nil && day.holdsForSeconds == Self.at(13, 30))
    }

    @Test func aDaytimeScheduleWorksTheSameWay() {
        let afternoon = NightLightConfig(
            enabled: true, temperature: 3400,
            schedule: NightLightSchedule(from: "13:00", to: "17:00"))
        #expect(afternoon.state(atSecondOfDay: Self.at(15)).kelvin != nil)
        #expect(afternoon.state(atSecondOfDay: Self.at(18)).kelvin == nil)
        #expect(afternoon.state(atSecondOfDay: Self.at(3)).holdsForSeconds == Self.at(10))
    }
}
