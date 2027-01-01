import Foundation
import Testing

@testable import BitmeadowConfig

@Suite struct NightLightConfigTests {
    @Test func aFileSetsNightLightOverTheDefaults() throws {
        let file =
            #"{"night_light": {"enabled": true, "schedule": {"from": "21:30", "to": "06:45"}}}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let part = try decoder.decode(BitmeadowConfigurationPart.self, from: Data(file.utf8))
        let resolved = BitmeadowConfiguration.defaults.applying(part)
        #expect(
            resolved.nightLight
                == NightLightConfig(
                    enabled: true, temperature: 3400,
                    schedule: NightLightSchedule(from: "21:30", to: "06:45")))
        #expect(resolved.renderServerProjection.nightLight == resolved.nightLight)
        #expect(resolved.validate().isEmpty)
    }

    @Test func outOfRangeTemperaturesAndMalformedTimesAreRejected() {
        var configuration = BitmeadowConfiguration.defaults
        configuration.nightLight = NightLightConfig(
            enabled: true, temperature: 800,
            schedule: NightLightSchedule(from: "9:00", to: "24:00"))
        #expect(
            Set(configuration.validate().map(\.keyPath)) == [
                ["night_light", "temperature"],
                ["night_light", "schedule", "from"],
                ["night_light", "schedule", "to"],
            ])
    }

    @Test func timesParseAsMinutesPastMidnight() {
        #expect(NightLightSchedule.minuteOfDay("00:00") == 0)
        #expect(NightLightSchedule.minuteOfDay("21:30") == 1_290)
        #expect(NightLightSchedule.minuteOfDay("23:59") == 1_439)
        for malformed in ["", "21", "21:3", "21:60", "-1:00", "21:30:00", "ab:cd"] {
            #expect(NightLightSchedule.minuteOfDay(malformed) == nil, "\(malformed)")
        }
    }
}
