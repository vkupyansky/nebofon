import Foundation
import Testing
@testable import WeatherWallpapers

struct WeatherTests {
    private let moscow = GeoPoint(latitude: 55.7558, longitude: 37.6173)

    @Test func interpretsCurrentForecastAndPreservesBothTimes() throws {
        let fetchedAt = try date("2026-11-28T22:17:00Z")
        let validAt = try date("2026-11-28T22:15:00Z")
        let payload = Data("""
        {"timezone":"Europe/Moscow","utc_offset_seconds":10800,
         "current":{"weather_code":48,"temperature_2m":-2.7,"time":1795904100,"interval":900}}
        """.utf8)
        let reading = try WeatherService.decode(payload, response: response(status: 200), fetchedAt: fetchedAt)
        #expect(reading.condition == .fog)
        #expect(reading.temperature == -2.7)
        #expect(reading.timeZoneIdentifier == "Europe/Moscow")
        #expect(reading.validAt == validAt)
        #expect(reading.fetchedAt == fetchedAt)
    }

    @Test func rejectsHTTPErrorAndWeatherFreeSuccess() throws {
        let unavailable = try response(status: 503)
        #expect(throws: WeatherError.self) {
            try WeatherService.decode(Data(), response: unavailable, fetchedAt: .now)
        }

        let success = try response(status: 200)
        let emptyCurrent = Data(#"{"current":{"time":1795904100,"weather_code":null,"temperature_2m":null}}"#.utf8)
        #expect(throws: WeatherError.self) {
            try WeatherService.decode(emptyCurrent, response: success, fetchedAt: .now)
        }
    }

    @Test func cloudyTwilightKeepsRecentSnowSeparateFromFallingSnow() throws {
        let payload = Data("""
        {"timezone":"Europe/Saratov",
         "current":{"weather_code":1,"cloud_cover":36,"snow_depth":0,"temperature_2m":-2.8,"time":1795957200},
         "hourly":{"time":[1795950000,1795953600,1795957200,1795960800],
                   "temperature_2m_best_match":[-2,-1.3,-2.9,-1],
                   "snowfall_best_match":[0.21,0,0,2]}}
        """.utf8)
        let result = try WeatherService.decode(payload, response: response(status: 200), fetchedAt: .now)
        #expect(result.condition == .cloudy)
        #expect(result.cloudCover == 36)
        #expect(result.snowCover == .possible)
    }

    @Test func snowInferenceIgnoresFutureSnowAndStopsAfterMelting() throws {
        let payload = Data("""
        {"current":{"weather_code":3,"cloud_cover":98,"snow_depth":0,"temperature_2m":-1,"time":1795957200},
         "hourly":{"time":[1795950000,1795953600,1795957200,1795960800],
                   "temperature_2m_best_match":[-2,2,-1,-1],
                   "snowfall_best_match":[1,0,0,2]}}
        """.utf8)
        let result = try WeatherService.decode(payload, response: response(status: 200), fetchedAt: .now)
        #expect(result.condition == .cloudy)
        #expect(result.snowCover == nil)
    }

    @Test func reportedCoverAndActiveWeatherRemainIndependent() throws {
        let payload = Data("""
        {"current":{"weather_code":75,"cloud_cover":5,"snow_depth":0.02,"temperature_2m":-2,"time":1795957200}}
        """.utf8)
        let result = try WeatherService.decode(payload, response: response(status: 200), fetchedAt: .now)
        #expect(result.condition == .snow)
        #expect(result.snowCover == .reported)
    }

    @Test func weatherCacheRecoversAfterRestartAndKeepsPointIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reading = WeatherReading(condition: .clear, temperature: 12, validAt: .now, fetchedAt: .now)
        try WeatherCache(directory: directory).write(reading, at: moscow)

        let newCache = WeatherCache(directory: directory)
        #expect(newCache.read(at: moscow) == reading)
        #expect(newCache.read(at: GeoPoint(latitude: 51.5331, longitude: 46.0342)) == nil)
    }

    @Test func lightTransitionsFollowDawnAndSunriseInMoscow() throws {
        // Independent comparison with Open-Meteo's public daily sunrise/sunset for these coordinates.
        let overnight = SolarLight.state(at: moscow, on: try date("2026-11-29T01:00:00Z"))
        #expect(overnight.phase == .night)
        let sunrise = try #require(overnight.sunrise)
        let sunset = try #require(overnight.sunset)
        #expect(abs(sunrise.timeIntervalSince(try date("2026-11-29T05:31:00Z"))) < 180)
        #expect(abs(sunset.timeIntervalSince(try date("2026-11-29T13:04:00Z"))) < 180)
        let dawn = try #require(overnight.nextTransition)
        #expect(dawn < sunrise)

        let twilight = SolarLight.state(at: moscow, on: dawn.addingTimeInterval(1))
        #expect(twilight.phase == .dawn)
        #expect(twilight.nextTransition == sunrise)
        #expect(SolarLight.state(at: moscow, on: sunrise.addingTimeInterval(1)).phase == .day)
        #expect(SolarLight.state(at: moscow, on: sunset.addingTimeInterval(1)).phase == .dusk)
    }

    @Test func solarDaySpansUTCMidnightInAnadyr() throws {
        let anadyr = GeoPoint(latitude: 64.7337, longitude: 177.5089)
        let state = SolarLight.state(at: anadyr, on: try date("2026-11-29T00:00:00Z"))
        #expect(state.phase == .day)
        let sunrise = try #require(state.sunrise)
        let sunset = try #require(state.sunset)
        #expect(abs(sunrise.timeIntervalSince(try date("2026-11-28T21:29:00Z"))) < 180)
        #expect(abs(sunset.timeIntervalSince(try date("2026-11-29T02:28:00Z"))) < 180)
        #expect(state.nextTransition == sunset)
    }

    @Test func polarDayAndNightDoNotInventSunriseOrSunset() throws {
        let arctic = GeoPoint(latitude: 80.666, longitude: 58.056)
        let winterDate = try date("2026-12-21T05:00:00Z")
        let winter = SolarLight.state(at: arctic, on: winterDate)
        let summerDate = try date("2026-06-21T05:00:00Z")
        let summer = SolarLight.state(at: arctic, on: summerDate)
        #expect(winter.phase == .night)
        #expect(summer.phase == .day)
        #expect(winter.sunrise == nil && winter.sunset == nil && winter.nextTransition == nil)
        #expect(summer.sunrise == nil && summer.sunset == nil && summer.nextTransition == nil)
        let rollover = try #require(winter.nextSolarDay)
        #expect((0..<86_400).contains(rollover.timeIntervalSince(winterDate)))
    }

    private func date(_ value: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: value))
    }

    private func response(status: Int) throws -> HTTPURLResponse {
        let request = try WeatherService.request(at: moscow)
        let url = try #require(request.url)
        return try #require(HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: nil
        ))
    }
}
