struct WallpaperVariation: Codable, Equatable, Sendable {
    struct Conditions: Codable, Equatable, Sendable {
        let weather: WeatherCondition
        let phase: LightPhase
        let snowCover: Bool?
        let series: String?
    }

    private static let historyLimit = 32

    private(set) var currentID: String?
    private var conditions: Conditions?
    private var recentIDs: [String] = []

    func candidate(in orderedIDs: [String], for conditions: Conditions, advance: Bool = false) -> String? {
        guard let first = orderedIDs.first else { return nil }
        if !advance, self.conditions == conditions, let currentID, orderedIDs.contains(currentID) {
            return currentID
        }

        let alternatives = orderedIDs.filter { $0 != currentID }
        guard !alternatives.isEmpty else { return first }
        let seen = Set(recentIDs)
        if let unseen = alternatives.first(where: { !seen.contains($0) }) {
            return unseen
        }
        let suitable = Set(alternatives)
        return recentIDs.first(where: suitable.contains) ?? first
    }

    mutating func record(_ id: String, for conditions: Conditions) {
        guard currentID != id || self.conditions != conditions else { return }
        currentID = id
        self.conditions = conditions
        recentIDs.removeAll { $0 == id }
        recentIDs.append(id)
        if recentIDs.count > Self.historyLimit {
            recentIDs.removeFirst(recentIDs.count - Self.historyLimit)
        }
    }
}
