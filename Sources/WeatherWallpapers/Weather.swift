import Foundation

struct GeoPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    var isValid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

enum WeatherCondition: String, CaseIterable, Codable, Sendable {
    case clear, cloudy, fog, rain, snow, storm, unknown

    var title: String {
        switch self {
        case .clear: "Ясно"
        case .cloudy: "Облачно"
        case .fog: "Туман"
        case .rain: "Дождь"
        case .snow: "Снег"
        case .storm: "Гроза"
        case .unknown: "Нет данных о погоде"
        }
    }

    init(wmoCode: Int?, cloudCover: Int? = nil) {
        switch wmoCode {
        case 0, 1: self = (cloudCover ?? 0) >= 30 ? .cloudy : .clear
        case 2, 3: self = .cloudy
        case 45, 48: self = .fog
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: self = .rain
        case 71, 73, 75, 77, 85, 86: self = .snow
        case 95, 96, 97, 99: self = .storm
        default: self = cloudCover.map { $0 >= 30 ? .cloudy : .clear } ?? .unknown
        }
    }
}

enum SnowCover: String, Codable, Sendable {
    case reported, possible
}

struct WeatherReading: Codable, Equatable, Sendable {
    let condition: WeatherCondition
    let temperature: Double?
    let validAt: Date
    let fetchedAt: Date
    let timeZoneIdentifier: String?
    let cloudCover: Int?
    let snowCover: SnowCover?

    init(
        condition: WeatherCondition, temperature: Double?, validAt: Date,
        fetchedAt: Date, timeZoneIdentifier: String? = nil,
        cloudCover: Int? = nil, snowCover: SnowCover? = nil
    ) {
        self.condition = condition
        self.temperature = temperature
        self.validAt = validAt
        self.fetchedAt = fetchedAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.cloudCover = cloudCover
        self.snowCover = snowCover
    }
}

struct WeatherService: Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: configuration)
        }
    }

    func current(at point: GeoPoint) async throws -> WeatherReading {
        let request = try Self.request(at: point)
        let (data, response) = try await session.data(for: request)
        return try Self.decode(data, response: response, fetchedAt: .now)
    }

    static func request(at point: GeoPoint) throws -> URLRequest {
        guard point.isValid else { throw WeatherError.invalidPoint }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(point.latitude)),
            URLQueryItem(name: "longitude", value: String(point.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,cloud_cover,snow_depth"),
            URLQueryItem(name: "models", value: "ecmwf_ifs,best_match"),
            URLQueryItem(name: "hourly", value: "temperature_2m,snowfall"),
            URLQueryItem(name: "past_hours", value: "24"),
            URLQueryItem(name: "forecast_hours", value: "1"),
            URLQueryItem(name: "temperature_unit", value: "celsius"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let url = components.url else { throw WeatherError.invalidPoint }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    static func decode(_ data: Data, response: URLResponse, fetchedAt: Date) throws -> WeatherReading {
        guard let http = response as? HTTPURLResponse else { throw WeatherError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw WeatherError.httpStatus(http.statusCode) }
        let payload: Forecast
        do {
            payload = try JSONDecoder().decode(Forecast.self, from: data)
        } catch {
            throw WeatherError.invalidResponse
        }
        let current = payload.current
        let cloudCover = current.cloudCover.flatMap { (0...100).contains($0) ? $0 : nil }
        guard current.weatherCode != nil || current.temperature != nil || cloudCover != nil else {
            throw WeatherError.missingWeather
        }
        let snowCover: SnowCover? = if (current.snowDepth ?? 0) >= 0.01 {
            .reported
        } else if let temperature = current.temperature, temperature <= 0,
                  payload.hourly?.hasUnmeltedSnow(at: current.time) == true {
            .possible
        } else {
            nil
        }
        return WeatherReading(
            condition: WeatherCondition(wmoCode: current.weatherCode, cloudCover: cloudCover),
            temperature: current.temperature,
            validAt: Date(timeIntervalSince1970: current.time),
            fetchedAt: fetchedAt,
            timeZoneIdentifier: payload.timezone.flatMap { TimeZone(identifier: $0)?.identifier },
            cloudCover: cloudCover,
            snowCover: snowCover
        )
    }

    private struct Forecast: Decodable {
        let timezone: String?
        let current: Current
        let hourly: Hourly?

        struct Current: Decodable {
            let time: TimeInterval
            let temperature: Double?
            let weatherCode: Int?
            let cloudCover: Int?
            let snowDepth: Double?

            enum CodingKeys: String, CodingKey {
                case time
                case temperature = "temperature_2m"
                case weatherCode = "weather_code"
                case cloudCover = "cloud_cover"
                case snowDepth = "snow_depth"
            }
        }

        struct Hourly: Decodable {
            let time: [TimeInterval]
            let bestMatchTemperature: [Double?]?
            let bestMatchSnowfall: [Double?]?
            let ifsTemperature: [Double?]?
            let ifsSnowfall: [Double?]?

            enum CodingKeys: String, CodingKey {
                case time
                case bestMatchTemperature = "temperature_2m_best_match"
                case bestMatchSnowfall = "snowfall_best_match"
                case ifsTemperature = "temperature_2m_ecmwf_ifs"
                case ifsSnowfall = "snowfall_ecmwf_ifs"
            }

            func hasUnmeltedSnow(at now: TimeInterval) -> Bool {
                hasUnmeltedSnow(at: now, temperatures: bestMatchTemperature, snowfalls: bestMatchSnowfall)
                    || hasUnmeltedSnow(at: now, temperatures: ifsTemperature, snowfalls: ifsSnowfall)
            }

            private func hasUnmeltedSnow(at now: TimeInterval, temperatures: [Double?]?, snowfalls: [Double?]?) -> Bool {
                guard let temperatures, let snowfalls, time.count == temperatures.count,
                      time.count == snowfalls.count else { return false }
                var snowfall = 0.0
                for index in time.indices where time[index] > now - 86_400 && time[index] <= now {
                    guard let temperature = temperatures[index], temperature <= 0 else {
                        snowfall = 0
                        continue
                    }
                    snowfall += max(0, snowfalls[index] ?? 0)
                }
                return snowfall >= 0.2
            }
        }
    }
}

enum WeatherError: LocalizedError {
    case invalidPoint, invalidResponse, missingWeather, staleResponse, httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidPoint: "Проверьте координаты точки"
        case .invalidResponse: "Не удалось прочитать ответ Open-Meteo"
        case .missingWeather: "В ответе Open-Meteo нет данных о погоде"
        case .staleResponse: "Open-Meteo вернул данные с неподходящим временем"
        case .httpStatus(let status): "Open-Meteo вернул ошибку (HTTP \(status))"
        }
    }
}

struct WeatherCache: Sendable {
    let directory: URL

    func read(at point: GeoPoint) -> WeatherReading? {
        guard
            let data = try? Data(contentsOf: file),
            let entry = try? JSONDecoder().decode(Entry.self, from: data),
            entry.point == point
        else { return nil }
        return entry.reading
    }

    func write(_ reading: WeatherReading, at point: GeoPoint) throws {
        let data = try JSONEncoder().encode(Entry(point: point, reading: reading))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private var file: URL { directory.appending(path: "weather.json") }

    private struct Entry: Codable {
        let point: GeoPoint
        let reading: WeatherReading
    }
}

enum LightPhase: String, CaseIterable, Codable, Sendable {
    case dawn, day, dusk, night

    var title: String {
        switch self {
        case .dawn: "Рассвет"
        case .day: "День"
        case .dusk: "Сумерки"
        case .night: "Ночь"
        }
    }
}

struct SolarState: Equatable, Sendable {
    let phase: LightPhase
    let nextTransition: Date?
    let sunrise: Date?
    let sunset: Date?
    let nextSolarDay: Date?
}

enum SolarLight {
    private static let dayLength = 86_400.0
    private static let horizon = sin(radians(-0.833))
    private static let civilTwilight = sin(radians(-6))

    static func state(at point: GeoPoint, on date: Date = .now) -> SolarState {
        guard point.isValid, date.timeIntervalSince1970.isFinite else {
            return SolarState(phase: .night, nextTransition: nil, sunrise: nil, sunset: nil, nextSolarDay: nil)
        }

        let position = position(at: date, longitude: point.longitude)
        let apparentDay = floor(position.apparentTime / dayLength) * dayLength
        let start = dateForSolarTime(apparentDay, longitude: point.longitude)
        let end = dateForSolarTime(apparentDay + dayLength, longitude: point.longitude)
        let searchEnd = dateForSolarTime(apparentDay + 2 * dayLength, longitude: point.longitude)
        let meridians = [
            apparentDay + dayLength / 2, apparentDay + dayLength, apparentDay + 1.5 * dayLength
        ].map { dateForSolarTime($0, longitude: point.longitude) }

        let phase = phase(at: point, position: position)
        var sunrise: Date?
        var sunset: Date?
        var nextTransition: Date?
        var before = start
        var previous = Self.phase(at: point, on: before)
        // Include the meridians to catch short periods of daylight or twilight near the Arctic Circle.
        for after in sampleTimes(from: start, through: searchEnd, including: meridians) {
            let current = Self.phase(at: point, on: after)
            while current != previous {
                let transition = firstTransition(at: point, phase: previous, between: before, and: after)
                let newPhase = Self.phase(at: point, on: transition)
                if transition < end {
                    if newPhase == .day { sunrise = transition }
                    if previous == .day { sunset = transition }
                }
                if transition > date, newPhase != phase, nextTransition == nil {
                    nextTransition = transition
                }
                before = transition
                previous = newPhase
            }
            if after >= end && nextTransition != nil { break }
            before = after
        }
        return SolarState(phase: phase, nextTransition: nextTransition, sunrise: sunrise, sunset: sunset, nextSolarDay: end)
    }

    private static func sampleTimes(from start: Date, through end: Date, including extra: [Date]) -> [Date] {
        let regular = stride(from: 600.0, to: end.timeIntervalSince(start), by: 600.0)
            .map { start.addingTimeInterval($0) }
        return (regular + extra + [end]).sorted()
    }

    private static func firstTransition(
        at point: GeoPoint, phase: LightPhase, between earlier: Date, and later: Date
    ) -> Date {
        var lower = earlier
        var upper = later
        while upper.timeIntervalSince(lower) > 0.25 {
            let midpoint = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
            if Self.phase(at: point, on: midpoint) == phase {
                lower = midpoint
            } else {
                upper = midpoint
            }
        }
        return upper
    }

    private static func phase(at point: GeoPoint, on date: Date) -> LightPhase {
        phase(at: point, position: position(at: date, longitude: point.longitude))
    }

    private static func phase(at point: GeoPoint, position: Position) -> LightPhase {
        let latitude = radians(point.latitude)
        let secondsSinceSolarMidnight = position.apparentTime - floor(position.apparentTime / dayLength) * dayLength
        let hourAngle = radians(secondsSinceSolarMidnight / 240 - 180)
        let elevation = sin(latitude) * sin(position.declination)
            + cos(latitude) * cos(position.declination) * cos(hourAngle)
        if elevation >= horizon { return .day }
        if elevation < civilTwilight { return .night }
        return secondsSinceSolarMidnight < dayLength / 2 ? .dawn : .dusk
    }

    private static func dateForSolarTime(_ seconds: Double, longitude: Double) -> Date {
        let meanTime = seconds - longitude * 240
        var estimate = Date(timeIntervalSince1970: meanTime)
        for _ in 0..<3 {
            estimate = Date(timeIntervalSince1970: meanTime - position(at: estimate, longitude: longitude).equation)
        }
        return estimate
    }

    private struct Position {
        let declination: Double
        let apparentTime: Double
        let equation: Double
    }

    private static func position(at date: Date, longitude: Double) -> Position {
        // NOAA's Meeus-based geometric solar position. No time zone or network is required.
        let seconds = date.timeIntervalSince1970
        let centuries = (seconds / dayLength + 2_440_587.5 - 2_451_545) / 36_525
        let meanLongitude = radians(
            (280.46646 + centuries * (36_000.76983 + centuries * 0.0003032))
                .truncatingRemainder(dividingBy: 360)
        )
        let meanAnomaly = radians(357.52911 + centuries * (35_999.05029 - centuries * 0.0001537))
        let eccentricity = 0.016708634 - centuries * (0.000042037 + 0.0000001267 * centuries)
        let center = sin(meanAnomaly) * (1.914602 - centuries * (0.004817 + 0.000014 * centuries))
            + sin(2 * meanAnomaly) * (0.019993 - 0.000101 * centuries)
            + sin(3 * meanAnomaly) * 0.000289
        let ascendingNode = radians(125.04 - 1934.136 * centuries)
        let apparentLongitude = meanLongitude + radians(center - 0.00569 - 0.00478 * sin(ascendingNode))
        let meanObliquity = 23 + (26 + (21.448 - centuries * (46.815 + centuries * (0.00059 - centuries * 0.001813))) / 60) / 60
        let obliquity = radians(meanObliquity + 0.00256 * cos(ascendingNode))
        let halfTangent = tan(obliquity / 2)
        let y = halfTangent * halfTangent
        let equation = y * sin(2 * meanLongitude) - 2 * eccentricity * sin(meanAnomaly)
            + 4 * eccentricity * y * sin(meanAnomaly) * cos(2 * meanLongitude)
            - 0.5 * y * y * sin(4 * meanLongitude) - 1.25 * eccentricity * eccentricity * sin(2 * meanAnomaly)
        let equationSeconds = equation * 43_200 / .pi
        return Position(
            declination: asin(sin(obliquity) * sin(apparentLongitude)),
            apparentTime: seconds + longitude * 240 + equationSeconds,
            equation: equationSeconds
        )
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
}
