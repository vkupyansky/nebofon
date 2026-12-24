import Foundation
import Testing
@testable import WeatherWallpapers

struct VariationTests {
    private let cloudyDay = WallpaperVariation.Conditions(weather: .cloudy, phase: .day, snowCover: nil, series: nil)
    private let cloudyNight = WallpaperVariation.Conditions(weather: .cloudy, phase: .night, snowCover: nil, series: nil)

    @Test func variationKeepsTheCurrentSuitableFrameUntilConditionsChange() {
        var variation = WallpaperVariation()
        variation.record("cloudy-shore", for: cloudyDay)

        #expect(variation.candidate(in: ["cloudy-forest", "cloudy-shore"], for: cloudyDay) == "cloudy-shore")
        #expect(variation.candidate(in: ["cloudy-shore", "cloudy-forest"], for: cloudyNight) == "cloudy-forest")
        #expect(variation.candidate(in: ["cloudy-forest"], for: cloudyDay) == "cloudy-forest")
        #expect(variation.candidate(in: [], for: cloudyDay) == nil)
    }

    @Test func variationPrefersAnUnseenFrameThenTheLeastRecentlyUsedFrame() throws {
        var variation = WallpaperVariation()
        let suitable = ["forest", "shore", "mountains"]
        variation.record("forest", for: cloudyDay)
        variation.record("shore", for: cloudyNight)

        let unseen = try #require(variation.candidate(in: suitable, for: cloudyDay))
        #expect(unseen == "mountains")
        variation.record(unseen, for: cloudyDay)
        #expect(variation.candidate(in: suitable, for: cloudyNight) == "forest")
        #expect(variation.candidate(in: ["shore", "mountains"], for: cloudyNight) == "shore")
    }

    @Test func variationCanAdvanceExplicitlyAndPersistItsChoice() throws {
        var variation = WallpaperVariation()
        variation.record("forest", for: cloudyDay)
        let saved = try JSONEncoder().encode(variation)
        let restored = try JSONDecoder().decode(WallpaperVariation.self, from: saved)

        #expect(restored.candidate(in: ["shore", "forest"], for: cloudyDay) == "forest")
        #expect(restored.candidate(in: ["forest", "shore"], for: cloudyDay, advance: true) == "shore")
        #expect(restored.candidate(in: ["forest"], for: cloudyDay, advance: true) == "forest")
    }

    @Test func variationDiscardsOldHistoryEntries() {
        var variation = WallpaperVariation()
        for index in 0..<33 {
            variation.record("frame-\(index)", for: cloudyDay)
        }

        #expect(variation.candidate(in: ["frame-1", "frame-0"], for: cloudyNight) == "frame-0")
    }
}
