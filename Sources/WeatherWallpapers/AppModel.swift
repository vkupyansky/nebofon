import AppKit
import Combine
import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class AppModel {
    static let initialPoint = GeoPoint(latitude: 51.5336, longitude: 46.0343)
    private static let retiredPhotoSeries: Set<String> = ["Финляндия", "Долина Монументов"]
    private static let retiredPhotoIDs: Set<String> = [
        "sample:finland-winter-dusk.jpg", "sample:monument-valley-winter-night.jpg", "sample:selawik-moon-night-2.jpg"
    ]

    private(set) var point: GeoPoint
    private(set) var pointLabel: String?
    private(set) var reading: WeatherReading?
    private(set) var weatherIsLive = false
    private(set) var checkingWeather = false
    private(set) var weatherError: String?
    private(set) var now = Date.now
    private var weatherRevision = 0
    private var solarRevision = 0
    private(set) var offline = false
    private(set) var stock: [WallpaperAsset] = []
    private(set) var samples: [WallpaperAsset] = []
    private(set) var scannedStock = false
    private(set) var imported: [WallpaperAsset] = []
    private(set) var folder: URL?
    private(set) var folderError: String?
    private(set) var importing = false
    private var folderRevision = 0
    private(set) var importedRevision = 0
    private(set) var displays: [DesktopDisplay]
    private var preferredPreviewDisplayID: String?
    private(set) var desktopTargetID: String?
    private(set) var desktopEnabled: Bool
    private(set) var desktopStatus: String?
    private(set) var desktopHasError = false
    private(set) var loginStatus: LoginStatus = .off
    private(set) var loginError: String?
    private(set) var hiddenWallpapers: [String: String]
    private var desktopVariation: [String: WallpaperVariation]
    private var previewVariation = WallpaperVariation()
    private var advanceDisplays: Set<String> = []
    var demoWeather: WeatherCondition?
    var demoLight: LightPhase?
    var selectedSeries: String? {
        didSet {
            guard selectedSeries != oldValue else { return }
            defaults.set(selectedSeries, forKey: "series")
            requestDesktopUpdate()
        }
    }

    private let defaults: UserDefaults
    private let cache: WeatherCache
    private let weather = WeatherService()
    private let desktopController: DesktopWallpaperController
    private var previousPointAsset: WallpaperAsset?
    private var unavailableAssets: Set<URL> = []
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var observers: [AnyCancellable] = []
    @ObservationIgnored private var weatherTask: Task<Void, Never>?
    @ObservationIgnored private var solarTask: Task<Void, Never>?
    @ObservationIgnored private var stockTask: Task<Void, Never>?
    @ObservationIgnored private var folderTask: Task<Void, Never>?
    @ObservationIgnored private var needsFolderScan: Bool
    @ObservationIgnored private var desktopTask: Task<Void, Never>?
    @ObservationIgnored private var desktopRevision = 0

    init(defaults: UserDefaults = .standard, cache: WeatherCache? = nil,
         desktopController: DesktopWallpaperController = .init(), initialDisplays: [DesktopDisplay]? = nil) {
        self.defaults = defaults
        self.desktopController = desktopController
        let cacheDirectory = URL.cachesDirectory.appending(path: "local.weatherwallpapers.preview", directoryHint: .isDirectory)
        let cache = cache ?? WeatherCache(directory: cacheDirectory)
        self.cache = cache
        let saved = defaults.data(forKey: "point").flatMap { try? JSONDecoder().decode(GeoPoint.self, from: $0) }
        let initial = saved.flatMap { $0.isValid ? $0 : nil } ?? Self.initialPoint
        point = initial
        pointLabel = defaults.string(forKey: "pointLabel") ?? (initial == Self.initialPoint ? "Саратов" : nil)
        let savedFolder = defaults.url(forKey: "folder")
        folder = savedFolder
        needsFolderScan = savedFolder != nil
        offline = defaults.bool(forKey: "offline")
        reading = cache.read(at: initial)
        let connected = initialDisplays ?? DesktopDisplay.connected()
        displays = connected
        preferredPreviewDisplayID = defaults.string(forKey: "previewDisplayID")
        let storedTarget = defaults.string(forKey: "desktopTargetID")
        desktopTargetID = storedTarget == "all" ? nil : (storedTarget ?? connected.first(where: \.isBuiltIn)?.stableID)
        desktopEnabled = defaults.bool(forKey: "desktopEnabled")
        selectedSeries = defaults.string(forKey: "series")
        if let savedHidden = defaults.dictionary(forKey: "hiddenWallpapers") as? [String: String] {
            let currentHidden = savedHidden.filter { !Self.retiredPhotoIDs.contains($0.key) }
            hiddenWallpapers = currentHidden
            if currentHidden != savedHidden { defaults.set(currentHidden, forKey: "hiddenWallpapers") }
        } else {
            hiddenWallpapers = ["sample:ISS030-E-110900.jpg": "Северное сияние с МКС"]
        }
        desktopVariation = defaults.data(forKey: "desktopVariation")
            .flatMap { try? JSONDecoder().decode([String: WallpaperVariation].self, from: $0) } ?? [:]
    }

    deinit {
        weatherTask?.cancel()
        solarTask?.cancel()
        stockTask?.cancel()
        folderTask?.cancel()
        desktopTask?.cancel()
    }

    var display: PreviewDisplay? { previewDisplay?.geometry }
    var previewDisplayID: String? { previewDisplay?.stableID }

    private var previewDisplay: DesktopDisplay? {
        displays.first { $0.stableID == preferredPreviewDisplayID } ?? displays.first(where: \.isBuiltIn) ?? displays.first
    }

    var usableReading: WeatherReading? {
        guard let reading, isUsable(reading, at: now) else { return nil }
        return reading
    }

    private func isUsable(_ reading: WeatherReading, at current: Date) -> Bool {
        let age = current.timeIntervalSince(reading.validAt)
        return age >= -5 * 60 && age < 3 * 3600
    }

    var solar: SolarState { SolarLight.state(at: point, on: now) }
    var currentWeather: WeatherCondition { usableReading?.condition ?? .unknown }
    var preferredWeather: WeatherCondition { demoWeather ?? currentWeather }
    var preferredLight: LightPhase { demoLight ?? solar.phase }
    var isDemo: Bool { demoWeather != nil || demoLight != nil }
    var holdingPreviousPointAsset: Bool {
        guard checkingWeather, usableReading == nil, !isDemo, let previousPointAsset,
              let display, display.canFill(sourceWidth: previousPointAsset.width, sourceHeight: previousPointAsset.height),
              !unavailableAssets.contains(previousPointAsset.id),
              hiddenWallpapers[previousPointAsset.preferenceID] == nil else { return false }
        return matchingSeries == nil || matchingSeries == previousPointAsset.series
    }

    var series: [String] {
        var options = Set(availableCatalog.map(\.series))
        if let selectedSeries { options.insert(selectedSeries) }
        return options.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func isSeriesAvailable(_ series: String) -> Bool { availableCatalog.contains { $0.series == series } }

    var matchingSeries: String? {
        guard scannedStock, !needsFolderScan, let selectedSeries,
              Self.retiredPhotoSeries.contains(selectedSeries), !isSeriesAvailable(selectedSeries) else { return selectedSeries }
        return nil
    }

    private var catalog: [WallpaperAsset] { stock + imported + samples }
    private var availableCatalog: [WallpaperAsset] { catalog.filter { hiddenWallpapers[$0.preferenceID] == nil } }

    var chosenAsset: WallpaperAsset? {
        guard let screen = previewDisplay else { return nil }
        if holdingPreviousPointAsset { return previousPointAsset }
        let matches = bestMatches(for: screen.geometry, conditions: previewConditions)
        if previewFollowsDesktop(screen) {
            return chooseAsset(matches, variation: desktopVariation[screen.stableID] ?? WallpaperVariation(),
                               conditions: previewConditions, advance: advanceDisplays.contains(screen.stableID))
        }
        return chooseAsset(matches, variation: previewVariation, conditions: previewConditions)
    }

    private var desktopConditions: WallpaperVariation.Conditions {
        .init(weather: currentWeather, phase: solar.phase, snowCover: preferredSnowCover, series: matchingSeries)
    }

    private var previewConditions: WallpaperVariation.Conditions {
        .init(weather: preferredWeather, phase: preferredLight, snowCover: demoWeather == nil ? preferredSnowCover : nil,
              series: matchingSeries)
    }

    private func previewFollowsDesktop(_ display: DesktopDisplay) -> Bool {
        !isDemo && desktopEnabled && (desktopTargetID == nil || desktopTargetID == display.stableID)
    }

    var canAdvancePreview: Bool {
        guard let screen = previewDisplay, !holdingPreviousPointAsset, !advanceDisplays.contains(screen.stableID) else { return false }
        return bestMatches(for: screen.geometry, conditions: previewConditions).count > 1
    }

    func advancePreview() {
        guard canAdvancePreview, let screen = previewDisplay else { return }
        if previewFollowsDesktop(screen) {
            advanceDisplays.insert(screen.stableID)
            requestDesktopUpdate()
        } else {
            let conditions = previewConditions
            let matches = bestMatches(for: screen.geometry, conditions: conditions)
            if let asset = chooseAsset(matches, variation: previewVariation, conditions: conditions, advance: true) {
                previewVariation.record(asset.preferenceID, for: conditions)
            }
        }
    }

    func didDisplayPreview(_ asset: WallpaperAsset) {
        guard let screen = previewDisplay, !previewFollowsDesktop(screen), !holdingPreviousPointAsset,
              asset == chosenAsset else { return }
        previewVariation.record(asset.preferenceID, for: previewConditions)
    }

    func hideWallpaper(_ asset: WallpaperAsset) {
        hiddenWallpapers[asset.preferenceID] = asset.title
        defaults.set(hiddenWallpapers, forKey: "hiddenWallpapers")
        returnToAllSeriesIfHiddenOrRetired()
        requestDesktopUpdate()
    }

    func restoreWallpaper(_ id: String) {
        guard hiddenWallpapers.removeValue(forKey: id) != nil else { return }
        defaults.set(hiddenWallpapers, forKey: "hiddenWallpapers")
        requestDesktopUpdate()
    }

    private func returnToAllSeriesIfHiddenOrRetired() {
        guard !needsFolderScan, folderError == nil, let selectedSeries,
              !isSeriesAvailable(selectedSeries) else { return }
        if Self.retiredPhotoSeries.contains(selectedSeries) {
            // An empty or partial scan may leave a same-named imported series temporarily absent.
            guard scannedStock, folder == nil else { return }
        } else {
            guard catalog.contains(where: { $0.series == selectedSeries }) else { return }
        }
        self.selectedSeries = nil
    }

    private var preferredSnowCover: Bool? {
        guard let reading = usableReading else { return nil }
        if reading.snowCover != nil || reading.condition == .snow { return true }
        if let temperature = reading.temperature, temperature > 2 { return false }
        return nil
    }

    private func bestMatches(for display: PreviewDisplay, conditions: WallpaperVariation.Conditions) -> [WallpaperAsset] {
        let candidates = availableCatalog.filter { asset in
            !unavailableAssets.contains(asset.id)
                && (conditions.series == nil || asset.series == conditions.series)
                && display.canFill(sourceWidth: asset.width, sourceHeight: asset.height)
        }
        return WallpaperCatalog.bestMatches(from: candidates, weather: conditions.weather, phase: conditions.phase,
                                            snowCover: conditions.snowCover)
    }

    private func chooseAsset(_ matches: [WallpaperAsset], variation: WallpaperVariation,
                             conditions: WallpaperVariation.Conditions, advance: Bool = false) -> WallpaperAsset? {
        let id = variation.candidate(in: matches.map(\.preferenceID), for: conditions, advance: advance)
        return matches.first { $0.preferenceID == id }
    }

    func setPreviewDisplay(_ id: String) {
        guard displays.contains(where: { $0.stableID == id }) else { return }
        preferredPreviewDisplayID = id
        defaults.set(id, forKey: "previewDisplayID")
    }

    private func refreshDisplays() {
        let connected = DesktopDisplay.connected()
        if displays != connected { displays = connected }
        requestDesktopUpdate()
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        if visible {
            start()
        } else if !desktopEnabled {
            stop()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        refreshLoginStatus()
        refreshDisplays()

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { model in
            model.sleeping = true
            model.reconcileMonitoring()
            model.cancelDesktopUpdate()
        }
        observe(workspace, NSWorkspace.didWakeNotification) { model in
            model.sleeping = false
            model.refreshDisplays()
            model.refresh()
            model.reconcileMonitoring()
        }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.refreshDisplays() }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.requestDesktopUpdate() }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.refreshDisplays() }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.refreshLoginStatus() }
        observe(.default, .NSSystemClockDidChange) { $0.refresh() }
        reconcileMonitoring()
    }

    func stop() {
        started = false
        sleeping = false
        observers.removeAll()
        reconcileMonitoring()
        cancelDesktopUpdate()
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, action: @escaping @MainActor (AppModel) -> Void
    ) {
        let observer = center.publisher(for: name).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                if let self, self.started { action(self) }
            }
        }
        observers.append(observer)
    }

    private var isMonitoring: Bool { started && !sleeping && (windowVisible || desktopEnabled) }

    private func reconcileMonitoring() {
        guard isMonitoring else {
            weatherTask?.cancel()
            weatherTask = nil
            solarTask?.cancel()
            solarTask = nil
            stockTask?.cancel()
            stockTask = nil
            cancelFolderScan()
            checkingWeather = false
            return
        }
        if !scannedStock, stockTask == nil {
            stockTask = Task { [weak self] in
                async let local = WallpaperCatalog.stock()
                async let bundled = WallpaperCatalog.bundledPhotos()
                let assets = await (local, bundled)
                guard let self, !Task.isCancelled else { return }
                (self.stock, self.samples) = assets
                self.scannedStock = true
                self.returnToAllSeriesIfHiddenOrRetired()
                self.stockTask = nil
                self.requestDesktopUpdate()
            }
        }
        if needsFolderScan, folderTask == nil { startFolderScan() }
        if solarTask == nil { updateClock() }
        if !offline, weatherTask == nil { restartWeather() }
    }

    func setPoint(_ proposed: GeoPoint, label: String? = nil) {
        guard proposed.isValid else { return }
        previousPointAsset = chosenAsset
        point = proposed
        pointLabel = label
        defaults.set(try? JSONEncoder().encode(point), forKey: "point")
        defaults.set(label, forKey: "pointLabel")
        reading = cache.read(at: point)
        refresh(resetStatus: true)
    }

    func setOffline(_ value: Bool) {
        offline = value
        previousPointAsset = nil
        defaults.set(value, forKey: "offline")
        refresh(resetStatus: true)
    }

    func refresh(resetStatus: Bool = false) {
        if resetStatus {
            checkingWeather = isMonitoring && !offline
            weatherIsLive = false
            weatherError = nil
        }
        restartWeather()
        updateClock()
        requestDesktopUpdate()
    }

    func updateClock() {
        let oldPhase = solar.phase
        let oldWeather = currentWeather
        now = .now
        solarRevision += 1
        solarTask?.cancel()
        solarTask = nil
        if isMonitoring {
            let revision = solarRevision
            let state = solar
            let expires = usableReading?.validAt.addingTimeInterval(3 * 3600)
            let deadline = [state.nextTransition, state.nextSolarDay, expires].compactMap { $0 }.min() ?? now.addingTimeInterval(12 * 3600)
            let wait = max(0.25, deadline.timeIntervalSinceNow + 0.25)
            solarTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard let self, self.isMonitoring, revision == self.solarRevision else { return }
                self.updateClock()
            }
        }
        if oldPhase != solar.phase || oldWeather != currentWeather { requestDesktopUpdate() }
    }

    private func restartWeather() {
        weatherTask?.cancel()
        weatherTask = nil
        weatherRevision += 1
        guard isMonitoring, !offline else {
            checkingWeather = false
            return
        }
        scheduleWeather(revision: weatherRevision, after: 0, retryDelay: 120)
    }

    private func scheduleWeather(revision: Int, after delay: TimeInterval, retryDelay: TimeInterval) {
        weatherTask = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.fetchWeather(revision: revision, retryDelay: retryDelay)
        }
    }

    private func fetchWeather(revision: Int, retryDelay: TimeInterval) async {
        guard isMonitoring, !offline, revision == weatherRevision, !Task.isCancelled else { return }
        let requestedPoint = point
        checkingWeather = true
        let nextDelay: TimeInterval
        let nextRetryDelay: TimeInterval
        do {
            let snapshot = try await weather.current(at: requestedPoint)
            guard !Task.isCancelled, revision == weatherRevision else { return }
            let receivedAt = Date.now
            guard isUsable(snapshot, at: receivedAt),
                  reading.map({ !isUsable($0, at: receivedAt) || $0.validAt <= snapshot.validAt }) ?? true else {
                throw WeatherError.staleResponse
            }
            reading = snapshot
            weatherIsLive = true
            weatherError = nil
            do {
                try cache.write(snapshot, at: requestedPoint)
            } catch {
                weatherError = "Не удалось сохранить погоду для работы без сети."
            }
            nextDelay = 900
            nextRetryDelay = 120
        } catch {
            guard !Task.isCancelled, revision == weatherRevision else { return }
            weatherIsLive = false
            weatherError = Self.weatherMessage(for: error)
            nextDelay = min(retryDelay * Double.random(in: 1...1.10), 900)
            nextRetryDelay = min(retryDelay * 2, 900)
        }
        previousPointAsset = nil
        checkingWeather = false
        updateClock()
        requestDesktopUpdate()
        scheduleWeather(revision: revision, after: nextDelay, retryDelay: nextRetryDelay)
    }

    func skipUnavailableAsset(_ asset: WallpaperAsset) {
        guard chosenAsset == asset else { return }
        unavailableAssets.insert(asset.id)
        requestDesktopUpdate()
    }

    func setFolder(_ url: URL) {
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        if previousPointAsset?.source == .folder { previousPointAsset = nil }
        if folder?.standardizedFileURL.resolvingSymlinksInPath().path != normalized.path {
            unavailableAssets.subtract(imported.map(\.id))
            imported = []
            clearUnavailableSeriesSelection()
        }
        folder = normalized
        defaults.set(normalized, forKey: "folder")
        cancelFolderScan()
        needsFolderScan = true
        folderError = nil
        if isMonitoring { startFolderScan() }
        requestDesktopUpdate()
    }

    func removeFolder() {
        if previousPointAsset?.source == .folder { previousPointAsset = nil }
        folder = nil
        needsFolderScan = false
        cancelFolderScan()
        unavailableAssets.subtract(imported.map(\.id))
        imported = []
        clearUnavailableSeriesSelection()
        importing = false
        folderError = nil
        defaults.removeObject(forKey: "folder")
        requestDesktopUpdate()
    }

    private func cancelFolderScan() {
        guard let folderTask else { return }
        folderTask.cancel()
        self.folderTask = nil
        folderRevision += 1
        importing = false
    }

    private func startFolderScan() {
        guard let folder else { return }
        importing = true
        folderError = nil
        let revision = folderRevision
        folderTask = Task { [weak self] in
            let result: Result<[WallpaperAsset], any Error>
            do { result = .success(try await WallpaperCatalog.importFolder(folder)) }
            catch { result = .failure(error) }
            guard let self, !Task.isCancelled, revision == self.folderRevision else { return }
            self.finishFolderScan(result)
        }
    }

    private func finishFolderScan(_ result: Result<[WallpaperAsset], any Error>) {
        unavailableAssets.subtract(imported.map(\.id))
        switch result {
        case .success(let assets):
            imported = assets
        case .failure(let error):
            imported = []
            folderError = Self.folderMessage(for: error)
        }
        importedRevision += 1
        needsFolderScan = false
        importing = false
        folderTask = nil
        returnToAllSeriesIfHiddenOrRetired()
        requestDesktopUpdate()
    }

    private func clearUnavailableSeriesSelection() {
        if let selectedSeries, !isSeriesAvailable(selectedSeries) { self.selectedSeries = nil }
    }

    func setDesktopEnabled(_ enabled: Bool) {
        guard desktopEnabled != enabled else { return }
        desktopEnabled = enabled
        if !enabled { advanceDisplays.removeAll() }
        defaults.set(enabled, forKey: "desktopEnabled")
        desktopHasError = false
        desktopStatus = nil
        if enabled {
            defaults.set(desktopTargetID ?? "all", forKey: "desktopTargetID")
            start()
            reconcileMonitoring()
            requestDesktopUpdate()
        } else if windowVisible {
            cancelDesktopUpdate()
        } else {
            stop()
        }
    }

    func setDesktopTarget(_ id: String?) {
        guard id == nil || displays.contains(where: { $0.stableID == id }) else { return }
        guard desktopTargetID != id else { return }
        desktopTargetID = id
        if let id { advanceDisplays = advanceDisplays.intersection([id]) }
        defaults.set(id ?? "all", forKey: "desktopTargetID")
        requestDesktopUpdate()
    }

    private func cancelDesktopUpdate() {
        desktopTask?.cancel()
        desktopTask = nil
        desktopController.cancelPending()
        desktopRevision += 1
    }

    private func requestDesktopUpdate() {
        guard desktopEnabled, started, !sleeping else { return }
        cancelDesktopUpdate()
        let revision = desktopRevision
        desktopTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await self?.updateDesktop(revision)
        }
    }

    private func updateDesktop(_ revision: Int) async {
        guard desktopEnabled, revision == desktopRevision, !Task.isCancelled else { return }
        if !scannedStock || importing {
            desktopStatus = "Ищем подходящие кадры…"
            desktopHasError = false
            return
        }
        if checkingWeather, usableReading == nil {
            desktopStatus = "Уточняем погоду для новой точки…"
            desktopHasError = false
            return
        }

        let targets = displays.filter { desktopTargetID == nil || $0.stableID == desktopTargetID }
        guard !targets.isEmpty else {
            desktopStatus = "Подключите выбранный экран или выберите другой."
            desktopHasError = true
            return
        }
        let conditions = desktopConditions
        var missing: [String] = []
        let requests: [DesktopWallpaperRequest] = targets.compactMap { target in
            let matches = bestMatches(for: target.geometry, conditions: conditions)
            let variation = desktopVariation[target.stableID] ?? WallpaperVariation()
            guard let asset = chooseAsset(matches, variation: variation, conditions: conditions,
                                          advance: advanceDisplays.contains(target.stableID)) else {
                missing.append(target.name)
                return nil
            }
            return DesktopWallpaperRequest(display: target, asset: asset)
        }

        let result = await desktopController.apply(requests)
        guard desktopEnabled, revision == desktopRevision, !result.wasCancelled, !Task.isCancelled else { return }
        let failedIDs = Set(result.failures.map { $0.display.stableID })
        let retryIDs = Set(result.failures.filter { $0.issue == .sourceUnavailable }.map { $0.display.stableID })
        advanceDisplays.subtract(targets.map(\.stableID).filter { !retryIDs.contains($0) })
        let previousVariation = desktopVariation
        for request in requests where !failedIDs.contains(request.display.stableID) {
            let id = request.display.stableID
            desktopVariation[id, default: WallpaperVariation()].record(request.asset.preferenceID, for: conditions)
        }
        if desktopVariation.count > 16 {
            let connectedIDs = Set(displays.map(\.stableID))
            for id in desktopVariation.keys.filter({ !connectedIDs.contains($0) }).sorted()
                .prefix(desktopVariation.count - 16) {
                desktopVariation.removeValue(forKey: id)
            }
        }
        if previousVariation != desktopVariation, let data = try? JSONEncoder().encode(desktopVariation) {
            defaults.set(data, forKey: "desktopVariation")
        }
        let unreadable = result.failures.filter { $0.issue == .sourceUnavailable }.map(\.asset.id)
        if !unreadable.isEmpty {
            unavailableAssets.formUnion(unreadable)
            requestDesktopUpdate()
            return
        }
        let details = missing.map { "Нет полноразмерного кадра для «\($0)»." }
            + result.failures.map { "«\($0.displayName)». \($0.message)" }
        desktopHasError = !details.isEmpty
        if details.isEmpty {
            desktopStatus = requests.count == 1
                ? "Обои на экране «\(requests[0].display.name)» обновляются автоматически."
                : "Обои на всех выбранных экранах обновляются автоматически."
        } else {
            desktopStatus = details.joined(separator: " ")
        }
    }

    func refreshLoginStatus() {
        let previousStatus = loginStatus
        switch SMAppService.mainApp.status {
        case .enabled: loginStatus = .enabled
        case .notRegistered: loginStatus = .off
        case .requiresApproval: loginStatus = .requiresApproval
        case .notFound: loginStatus = Bundle.main.bundleURL.pathExtension == "app" ? .off : .unavailable
        @unknown default: loginStatus = .unavailable
        }
        if loginStatus != previousStatus { loginError = nil }
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginError = nil
        refreshLoginStatus()
        if enabled, loginStatus == .requiresApproval {
            openLoginSettings()
            return
        }
        guard enabled ? loginStatus != .enabled : loginStatus == .enabled || loginStatus == .requiresApproval else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            refreshLoginStatus()
            if loginStatus != .requiresApproval && (enabled ? loginStatus != .enabled : loginStatus != .off) {
                loginError = "Не удалось \(enabled ? "включить" : "выключить") запуск при входе. Проверьте объекты входа в настройках macOS."
            }
        }
        refreshLoginStatus()
    }

    func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    private static func weatherMessage(for error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "Нет связи с интернетом. Попробуйте обновить погоду после подключения."
            case .timedOut:
                return "Сервис погоды не ответил. Попробуйте обновить погоду чуть позже."
            default:
                break
            }
        }
        return "Не удалось получить свежую погоду. Попробуйте обновить её чуть позже."
    }

    private static func folderMessage(for error: Error) -> String {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoPermission.rawValue {
            return "Нет доступа к папке. Выберите папку, которую Mac может открыть."
        }
        return "Не удалось открыть папку. Проверьте, доступна ли она, или выберите другую."
    }
}

enum LoginStatus: Equatable {
    case enabled, off, requiresApproval, unavailable

    var title: String {
        switch self {
        case .enabled: "Включён"
        case .off: "Выключен"
        case .requiresApproval: "Подтвердите в настройках macOS"
        case .unavailable: "Недоступен"
        }
    }
}
