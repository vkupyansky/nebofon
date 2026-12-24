import Foundation
import Testing
@testable import WeatherWallpapers

@MainActor
struct ModelLifetimeTests {
    @Test func hiddenFrameCanBeRestoredAndExclusionPersistsAcrossLaunches() throws {
        let domain = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let directory = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
        let cache = WeatherCache(directory: directory)
        let asset = WallpaperAsset(url: directory.appending(path: "ISS030-E-110900.jpg"),
                                   title: "Северное сияние с МКС", series: "Земля из космоса", source: .sample,
                                   kind: .photo, width: 4256, height: 2832, weather: .clear, phase: .night)

        let model = AppModel(defaults: defaults, cache: cache, initialDisplays: [])
        #expect(model.hiddenWallpapers[asset.preferenceID] == asset.title)
        model.restoreWallpaper(asset.preferenceID)
        let restored = AppModel(defaults: defaults, cache: cache, initialDisplays: [])
        #expect(restored.hiddenWallpapers.isEmpty)
        restored.hideWallpaper(asset)
        #expect(AppModel(defaults: defaults, cache: cache, initialDisplays: []).hiddenWallpapers[asset.preferenceID] == asset.title)
    }

    @Test(arguments: ["Финляндия", "Долина Монументов", "Своя серия"])
    func onlyRetiredMissingSeriesResetsOnLaunch(series: String) async throws {
        let domain = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: "offline")
        defaults.set(series, forKey: "series")
        let directory = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
        let model = AppModel(defaults: defaults, cache: WeatherCache(directory: directory), initialDisplays: [])
        model.setWindowVisible(true)
        defer { model.setWindowVisible(false) }
        for _ in 0..<100 where !model.scannedStock {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.scannedStock)
        let expected = series == "Своя серия" ? series : nil
        #expect(model.selectedSeries == expected)
        #expect(defaults.string(forKey: "series") == expected)
    }

    @Test func retiredFramesDisappearFromHiddenSettings() throws {
        let domain = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let retained = ["sample:ISS030-E-110900.jpg": "Северное сияние с МКС", "folder:/test.jpg": "Личный кадр"]
        var saved = retained
        saved["sample:finland-winter-dusk.jpg"] = "Зимний лес Финляндии в сумерках"
        saved["sample:monument-valley-winter-night.jpg"] = "Долина Монументов под зимней луной"
        saved["sample:selawik-moon-night-2.jpg"] = "Лунная ночь среди деревьев Селавика"
        defaults.set(saved, forKey: "hiddenWallpapers")
        let directory = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
        let model = AppModel(defaults: defaults, cache: WeatherCache(directory: directory), initialDisplays: [])
        #expect(model.hiddenWallpapers == retained)
        #expect(defaults.dictionary(forKey: "hiddenWallpapers") as? [String: String] == retained)
    }

    @Test func scheduledSolarUpdateDoesNotKeepModelAlive() async throws {
        let domain = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: "offline")
        let directory = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
        var model: AppModel? = AppModel(defaults: defaults, cache: WeatherCache(directory: directory), initialDisplays: [])
        let retainsModel = { [weak model] in model != nil }

        model?.setWindowVisible(true)
        for _ in 0..<100 where model?.scannedStock == false {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model?.scannedStock == true)
        model = nil

        #expect(!retainsModel())
    }
}
