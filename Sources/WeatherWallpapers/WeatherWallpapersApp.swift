import AppKit
import MapKit
import SwiftUI

// Use the property wrapper on toolchains that ship SwiftUI without the State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
private final class WallpaperAppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.refreshLoginStatus()
        if model.desktopEnabled { model.start() }
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct WeatherWallpapersApp: App {
    @NSApplicationDelegateAdaptor(WallpaperAppDelegate.self) private var delegate

    private var model: AppModel { delegate.model }
    fileprivate static let dashboardID = "main"
    fileprivate static let dashboardValue = "dashboard"

    var body: some Scene {
        MenuBarExtra("Небофон", systemImage: "cloud.sun") {
            WallpaperMenu(model: model)
        }
        .menuBarExtraStyle(.menu)

        WindowGroup("Небофон", id: Self.dashboardID, for: String.self) { _ in
            Dashboard(model: model)
                .environment(\.locale, russian)
                .frame(minWidth: 640, minHeight: 530)
        }
        .defaultSize(width: 1120, height: 740)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
        .commands {
            CommandMenu("Погода") {
                Button("Обновить погоду") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(model.offline || model.checkingWeather)
            }
        }

        Settings {
            WallpaperSettings(model: model)
                .environment(\.locale, russian)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
    }
}

private struct WallpaperMenu: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let model: AppModel

    var body: some View {
        Button("Открыть окно") {
            NSApp.activate()
            openWindow(id: WeatherWallpapersApp.dashboardID, value: WeatherWallpapersApp.dashboardValue)
        }
        Toggle("Менять обои автоматически", isOn: Binding(get: { model.desktopEnabled }, set: model.setDesktopEnabled))
        Divider()
        Button("Настройки…") {
            NSApp.activate()
            openSettings()
        }
        Button("Выйти") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private let russian = Locale(identifier: "ru_RU")
private let windowBackground = Color(nsColor: .windowBackgroundColor)
private let panelBackground = Color(nsColor: .controlBackgroundColor)
private let separatorColor = Color(nsColor: .separatorColor)

private func displayName(_ display: DesktopDisplay) -> String {
    display.isBuiltIn ? "Встроенный экран" : display.name
}

struct Dashboard: View {
    @Bindable var model: AppModel
    @ViewState private var camera: MapCameraPosition = .automatic
    @ViewState private var choosingCoordinates = false
    @ViewState private var latitude = ""
    @ViewState private var longitude = ""
    @ViewState private var playingURL: URL?
    @ViewState private var displayedAsset: WallpaperAsset?
    @FocusState private var focusedCoordinate: CoordinateField?

    private enum CoordinateField: Hashable { case latitude, longitude }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { area in
                if area.size.width >= 800 {
                    HStack(spacing: 0) {
                        ScrollView { sidebar.padding(20) }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(width: 324)
                            .background(.regularMaterial)
                        Divider()
                        preview.padding(22)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            preview
                                .frame(minHeight: 405)
                                .padding(18)
                            Divider()
                            sidebar.padding(18)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            Divider()
            desktopControls
        }
        .background(windowBackground)
        .onAppear {
            centerMap(on: model.point)
            model.setWindowVisible(true)
        }
        .onDisappear { model.setWindowVisible(false) }
        .sheet(isPresented: $choosingCoordinates) { coordinateSheet }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            location
            Divider()
            conditions
            Divider()
            library
        }
    }

    private var previewModeMenu: some View {
        Menu {
            Button("Проверить дождь днём") {
                model.demoWeather = .rain
                model.demoLight = .day
            }
            Button("Проверить снег днём") {
                model.demoWeather = .snow
                model.demoLight = .day
            }
            Button("Проверить грозу в сумерках") {
                model.demoWeather = .storm
                model.demoLight = .dusk
            }
            Button("Проверить пасмурные сумерки") {
                model.demoWeather = .cloudy
                model.demoLight = .dusk
            }
            Button("Проверить ясную ночь") {
                model.demoWeather = .clear
                model.demoLight = .night
            }
            Divider()
            Picker("Погода в предпросмотре", selection: $model.demoWeather) {
                Text("По данным").tag(WeatherCondition?.none)
                ForEach(WeatherCondition.allCases, id: \.self) { condition in
                    Text(condition.title).tag(Optional(condition))
                }
            }
            Picker("Освещение в предпросмотре", selection: $model.demoLight) {
                Text("По времени в точке").tag(LightPhase?.none)
                ForEach(LightPhase.allCases, id: \.self) { light in
                    Text(light.title).tag(Optional(light))
                }
            }
            if model.isDemo {
                Divider()
                Button("Вернуться к погоде в точке") {
                    model.demoWeather = nil
                    model.demoLight = nil
                }
            }
        } label: {
            Text("Режим")
        }
        .accessibilityValue(model.isDemo ? "Демо" : "Погода в точке")
        .help("Условия в этом меню действуют на предпросмотр.")
    }

    private var desktopControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("Менять обои автоматически", isOn: Binding(get: { model.desktopEnabled }, set: model.setDesktopEnabled))
                    .toggleStyle(.switch)
                    .fixedSize()
                Spacer(minLength: 12)
                DesktopTargetPicker(model: model)
                    .labelsHidden()
                    .frame(maxWidth: 180)
                SettingsLink {
                    Label("Настройки…", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                }
                .help("Открыть настройки")
            }

            if model.desktopHasError, let error = model.desktopStatus {
                failureMessage(error)
            } else {
                Label(model.desktopStatus ?? (model.desktopEnabled ? "Готовим обои…" : "Смена обоев работает, пока приложение запущено."),
                      systemImage: "desktopcomputer")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private var location: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Точка на карте")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Menu {
                    city("Калининград", 54.7104, 20.4522)
                    city("Москва", 55.7558, 37.6176)
                    city("Саратов", 51.5336, 46.0343)
                    city("Энгельс", 51.5014, 46.1233)
                    city("Норильск", 69.3490, 88.2010)
                    city("Якутск", 62.0355, 129.6755)
                    city("Владивосток", 43.1155, 131.8855)
                } label: {
                    Label("Выбрать город", systemImage: "location")
                }
            }

            MapReader { proxy in
                Map(position: $camera, interactionModes: [.pan, .zoom]) {
                    Marker("Выбранная точка", systemImage: "circle.fill", coordinate: coordinate(model.point))
                        .tint(Color.accentColor)
                }
                .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: false))
                .onTapGesture(coordinateSpace: .local) { position in
                    guard let tapped = proxy.convert(position, from: .local) else { return }
                    model.setPoint(GeoPoint(latitude: tapped.latitude, longitude: tapped.longitude))
                }
                .accessibilityLabel("Карта")
                .accessibilityHint("Точку можно задать по координатам или выбрать город из меню.")
                .accessibilityAction(named: Text("Ввести координаты"), enterCoordinates)
                .help("Нажмите на карту, чтобы выбрать точку.")
            }
            .frame(height: 182)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(separatorColor).allowsHitTesting(false) }

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.pointLabel ?? "Выбранная точка").font(.callout.weight(.medium))
                    Text("\(coordinateText(model.point.latitude, digits: 4))° · \(coordinateText(model.point.longitude, digits: 4))°")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityLabel("Широта \(coordinateText(model.point.latitude, digits: 4)), долгота \(coordinateText(model.point.longitude, digits: 4))")
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Координаты…", action: enterCoordinates)
                    .keyboardShortcut("l")
                    .accessibilityLabel("Ввести координаты")
            }
        }
    }

    private var conditions: some View {
        let solar = model.solar
        let reading = model.usableReading
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Погода и свет").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.refresh() } label: {
                    ZStack {
                        Image(systemName: "arrow.clockwise").opacity(model.checkingWeather ? 0 : 1)
                        if model.checkingWeather { ProgressView().controlSize(.mini) }
                    }
                    .frame(width: 16, height: 16)
                }
                    .accessibilityLabel("Обновить погоду")
                    .help("Обновить погоду")
                    .disabled(model.offline || model.checkingWeather)
            }

            HStack(spacing: 8) {
                conditionCard(symbol: weatherIcon(model.currentWeather),
                              title: model.currentWeather == .unknown ? "Нет данных" : model.currentWeather.title,
                              detail: reading?.temperature.map { "\($0.formatted(.number.locale(russian).precision(.fractionLength(0))))\u{00A0}°C" } ?? "Погода")
                conditionCard(symbol: lightIcon(solar.phase), title: solar.phase.title, detail: "Освещение")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    solarTime("Восход", solar.sunrise)
                    Spacer(minLength: 0)
                    solarTime("Закат", solar.sunset)
                }
                VStack(alignment: .leading, spacing: 4) {
                    solarTime("Восход", solar.sunrise)
                    solarTime("Закат", solar.sunset)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                if let cloudCover = reading?.cloudCover {
                    Label("Облачность \(cloudCover) %", systemImage: "cloud")
                }
                if let snowCover = reading?.snowCover {
                    Label(snowCover == .reported ? "Снег на земле по данным модели" : "Возможен снег на земле",
                          systemImage: "snowflake")
                }
                if model.checkingWeather {
                    Label("Обновляем погоду…", systemImage: "clock.arrow.circlepath")
                } else if model.offline {
                    Label(reading == nil ? "Без интернета · Подбор по свету" : "Без интернета · Сохранённая погода", systemImage: "wifi.slash")
                } else if let reading {
                    Label("\(model.weatherIsLive ? "Погода на" : "Сохранено на") \(localTime(reading.validAt))", systemImage: model.weatherIsLive ? "clock" : "externaldrive")
                } else {
                    Label("Нет свежей погоды · Подбор по свету", systemImage: "info.circle")
                }
                if let error = model.weatherError, !model.checkingWeather {
                    failureMessage(error)
                    if !model.offline {
                        Button("Повторить") { model.refresh() }
                            .accessibilityLabel("Повторить получение погоды")
                    }
                }
                HStack(spacing: 10) {
                    Link("Данные Open‑Meteo", destination: URL(string: "https://open-meteo.com/")!)
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Источники").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Выбрать папку…", action: chooseFolder)
                    .keyboardShortcut("o")
                if let folder = model.folder {
                    Menu {
                        Button("Обновить содержимое") { model.setFolder(folder) }
                        Button("Отключить папку") { model.removeFolder() }
                    } label: {
                        Label("Действия с папкой", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Действия с папкой")
                    .help("Действия с папкой")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if model.scannedStock {
                    Text("Обои macOS · \(model.stock.count)")
                    Text("В комплекте · \(model.samples.count) фото")
                } else {
                    Text("Ищем обои и фотографии…")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let folder = model.folder {
                VStack(alignment: .leading, spacing: 4) {
                    Text(folder.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.importing ? "Читаем папку…" : "Фото и видео: \(model.imported.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.folderError, !model.importing {
                failureMessage(error)
                if let folder = model.folder {
                    Button("Повторить") { model.setFolder(folder) }
                        .accessibilityLabel("Повторить чтение папки")
                }
            } else if model.folder != nil, !model.importing, model.imported.isEmpty {
                Text("В папке нет поддерживаемых фото и видео.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.series.isEmpty {
                Picker("Серия", selection: $model.selectedSeries) {
                    Text("Все серии").tag(String?.none)
                    ForEach(model.series, id: \.self) { series in
                        Text(model.isSeriesAvailable(series) ? series : "\(series) (недоступна)").tag(Optional(series))
                    }
                }
                .accessibilityLabel("Выбрать серию кадров")
            }
        }
    }

    private var preview: some View {
        let display = model.display
        let asset = model.chosenAsset
        return VStack(alignment: .leading, spacing: 12) {
            previewHeader
            GeometryReader { area in
                let ratio = display?.aspectRatio ?? (16.0 / 10.0)
                let width = max(1, min(area.size.width, area.size.height * ratio))
                let height = width / ratio
                ZStack {
                    if display == nil {
                        emptyPreview("Экран недоступен", detail: "Подключите экран или откройте крышку MacBook.", symbol: "display")
                    } else if asset == nil, model.scannedStock {
                        VStack(spacing: 12) {
                            emptyPreview("Нет подходящего кадра", detail: "Выберите другую серию или добавьте полноразмерные фото и видео.", symbol: "photo.on.rectangle.angled")
                            Button("Выбрать папку…", action: chooseFolder).buttonStyle(.bordered)
                        }
                        .padding(16)
                    } else if asset == nil {
                        ProgressView("Ищем кадры…").controlSize(.small)
                    }
                    TransitioningWallpaperPreview(asset: asset, aspectRatio: ratio,
                                                  playingURL: playingURL,
                                                  revision: asset?.source == .folder ? model.importedRevision : 0,
                                                  onDisplayed: { shown in
                                                      displayedAsset = shown
                                                      if let shown { model.didDisplayPreview(shown) }
                                                      if playingURL != shown?.url { playingURL = nil }
                                                  },
                                                  onFailure: { failed in
                                                      if playingURL == failed.url { playingURL = nil }
                                                      model.skipUnavailableAsset(failed)
                                                  })
                }
                .frame(width: width, height: height)
                .background(panelBackground)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(separatorColor).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(alignment: .top, spacing: 12) {
                previewCaption
                Spacer(minLength: 6)
                if let display {
                    let width = display.nativeWidth ?? display.canvasWidth
                    let height = display.nativeHeight ?? display.canvasHeight
                    Text(verbatim: "\(width) × \(height)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel("Разрешение экрана \(width) на \(height) пикселей")
                        .help("Разрешение экрана · \(width) × \(height) пикселей")
                }
            }
            .frame(minHeight: 68, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewHeader: some View {
        let video = displayedAsset?.kind == .video
        let playing = playingURL != nil && playingURL == displayedAsset?.url
        return HStack(spacing: 12) {
            Text("Предпросмотр")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Button(action: togglePlayback) {
                Label(playing ? "Остановить видео" : "Воспроизвести видео", systemImage: playing ? "stop.fill" : "play.fill")
                    .labelStyle(.iconOnly)
            }
            .help(playing ? "Остановить видео" : "Воспроизвести видео")
            .disabled(!video)
            .opacity(video ? 1 : 0)
            .accessibilityHidden(!video)
            Menu {
                Button("Другой подходящий кадр", action: model.advancePreview)
                    .disabled(!model.canAdvancePreview)
                if let displayedAsset {
                    Button("Не показывать этот кадр") { model.hideWallpaper(displayedAsset) }
                }
            } label: {
                Label("Действия с кадром", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .help("Действия с кадром")
            .disabled(displayedAsset == nil)
            .fixedSize()
            if model.displays.count > 1 {
                Picker("Экран предпросмотра", selection: Binding(get: { model.previewDisplayID }, set: { id in
                    if let id { model.setPreviewDisplay(id) }
                })) {
                    ForEach(model.displays, id: \.stableID) { display in
                        Text(displayName(display)).tag(Optional(display.stableID))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 194)
            } else if let display = model.displays.first {
                Label(displayName(display), systemImage: display.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(displayName(display))
            }
            previewModeMenu.fixedSize()
        }
    }

    @ViewBuilder private var previewCaption: some View {
        if let asset = displayedAsset {
            VStack(alignment: .leading, spacing: 4) {
                Text(asset.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text([asset.source.title, asset.series, "\(asset.width) × \(asset.height)"].joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let credit = asset.photoCredit {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Link(credit.attribution, destination: credit.sourceURL)
                            if let licenseURL = credit.licenseURL { Link("Лицензия", destination: licenseURL) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Link(credit.attribution, destination: credit.sourceURL).fixedSize(horizontal: false, vertical: true)
                            if let licenseURL = credit.licenseURL { Link("Лицензия", destination: licenseURL) }
                        }
                    }
                    .font(.caption)
                }
                if model.holdingPreviousPointAsset {
                    Text("Подбираем кадр для новой точки…").font(.caption).foregroundStyle(.secondary)
                } else if asset.id != model.chosenAsset?.id {
                    Text("Загружаем следующий кадр…").font(.caption).foregroundStyle(.secondary)
                } else if model.isDemo || needsFallbackNote(asset) {
                    Text(selectionDescription(asset)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func emptyPreview(_ title: String, detail: String, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 23)).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .accessibilityElement(children: .combine)
    }

    private func togglePlayback() {
        guard let displayedAsset, displayedAsset.kind == .video else { return }
        if playingURL == displayedAsset.url {
            playingURL = nil
        } else if FileManager.default.isReadableFile(atPath: displayedAsset.url.path) {
            playingURL = displayedAsset.url
        } else {
            model.skipUnavailableAsset(displayedAsset)
        }
    }

    private var coordinateSheet: some View {
        let point = typedPoint
        return VStack(alignment: .leading, spacing: 16) {
            Text("Координаты точки")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Широта").accessibilityHidden(true)
                    TextField("От −90 до 90", text: $latitude)
                        .accessibilityLabel("Широта")
                        .accessibilityHint("От минус девяноста до девяноста градусов")
                        .focused($focusedCoordinate, equals: .latitude)
                }
                GridRow {
                    Text("Долгота").accessibilityHidden(true)
                    TextField("От −180 до 180", text: $longitude)
                        .accessibilityLabel("Долгота")
                        .accessibilityHint("От минус ста восьмидесяти до ста восьмидесяти градусов")
                        .focused($focusedCoordinate, equals: .longitude)
                }
            }
            if point == nil {
                failureMessage("Широта от −90 до 90, долгота от −180 до 180.")
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Отменить") { choosingCoordinates = false }.keyboardShortcut(.cancelAction)
                Button("Выбрать точку") {
                    guard let point else { return }
                    model.setPoint(point)
                    centerMap(on: point)
                    choosingCoordinates = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(point == nil)
            }
        }
        .padding(24)
        .frame(width: 410)
        .task {
            await Task.yield()
            focusedCoordinate = .latitude
        }
    }

    private func enterCoordinates() {
        latitude = coordinateText(model.point.latitude, digits: 6)
        longitude = coordinateText(model.point.longitude, digits: 6)
        choosingCoordinates = true
    }

    private func coordinateText(_ value: Double, digits: Int) -> String {
        value.formatted(.number.locale(russian).grouping(.never).precision(.fractionLength(digits)))
    }

    private var typedPoint: GeoPoint? {
        let values = [latitude, longitude].compactMap {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "−", with: "-"))
        }
        guard values.count == 2 else { return nil }
        let point = GeoPoint(latitude: values[0], longitude: values[1])
        return point.isValid ? point : nil
    }

    private func city(_ title: String, _ latitude: Double, _ longitude: Double) -> some View {
        Button(title) {
            let point = GeoPoint(latitude: latitude, longitude: longitude)
            model.setPoint(point, label: title)
            centerMap(on: point)
        }
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = "Выбрать"
        picker.message = "Выберите папку с настоящими фото или видео."
        if let window = NSApp.keyWindow {
            picker.beginSheetModal(for: window) { result in
                if result == .OK, let url = picker.url { model.setFolder(url) }
            }
        } else {
            picker.begin { result in
                if result == .OK, let url = picker.url { model.setFolder(url) }
            }
        }
    }

    private func conditionCard(symbol: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(10)
        .background(panelBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(separatorColor).allowsHitTesting(false) }
        .accessibilityElement(children: .combine)
    }

    private func coordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    private func centerMap(on point: GeoPoint) {
        camera = .region(MKCoordinateRegion(center: coordinate(point), latitudinalMeters: 54_000, longitudinalMeters: 54_000))
    }

    private func localTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = russian
        let zone = model.reading?.timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
        formatter.timeZone = zone ?? .gmt
        formatter.dateFormat = zone == nil ? "HH:mm 'UTC'" : "HH:mm"
        return formatter.string(from: date)
    }

    private func solarTime(_ title: String, _ date: Date?) -> Text {
        Text("\(title) \(date.map(localTime) ?? "—")")
    }

    private func needsFallbackNote(_ asset: WallpaperAsset) -> Bool {
        asset.phase != model.preferredLight || (model.preferredWeather != .unknown && asset.weather != model.preferredWeather)
    }

    private func selectionDescription(_ asset: WallpaperAsset) -> String {
        if model.isDemo {
            return ["Демо", model.preferredWeather.title, model.preferredLight.title].joined(separator: " · ")
                + (needsFallbackNote(asset) ? " · Ближайший кадр" : "")
        }
        return "Ближайший доступный кадр"
    }

    private func weatherIcon(_ condition: WeatherCondition) -> String {
        switch condition {
        case .clear: "sun.max"
        case .cloudy: "cloud"
        case .fog: "cloud.fog"
        case .rain: "cloud.rain"
        case .snow: "cloud.snow"
        case .storm: "cloud.bolt.rain"
        case .unknown: "questionmark.circle"
        }
    }

    private func lightIcon(_ phase: LightPhase) -> String {
        switch phase {
        case .dawn: "sunrise"
        case .day: "sun.max"
        case .dusk: "sunset"
        case .night: "moon.stars"
        }
    }
}

private struct DesktopTargetPicker: View {
    let model: AppModel

    var body: some View {
        Picker("Экран для обоев", selection: Binding(get: { model.desktopTargetID }, set: model.setDesktopTarget)) {
            Text("Все экраны").tag(String?.none)
            if let targetID = model.desktopTargetID, !model.displays.contains(where: { $0.stableID == targetID }) {
                Text("Отключённый экран").tag(Optional(targetID))
            }
            ForEach(model.displays, id: \.stableID) { display in
                Text(displayName(display)).tag(Optional(display.stableID))
            }
        }
        .help("Выберите, на каких экранах менять обои.")
    }
}

private struct WallpaperSettings: View {
    let model: AppModel

    var body: some View {
        Form {
            Section("При входе в систему") {
                Toggle("Открывать приложение при входе", isOn: Binding(get: {
                    model.loginStatus == .enabled || model.loginStatus == .requiresApproval
                }, set: model.setLoginEnabled))
                .disabled(model.loginStatus == .unavailable)

                switch model.loginStatus {
                case .requiresApproval:
                    Text("Разрешите запуск в системных настройках.")
                        .foregroundStyle(.secondary)
                    Button("Открыть системные настройки…", action: model.openLoginSettings)
                case .unavailable:
                    Text("Переместите приложение в папку «Программы» и откройте его оттуда.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .enabled, .off:
                    Text("Приложение продолжит менять обои, если включена автоматическая смена.")
                        .foregroundStyle(.secondary)
                }

                if let error = model.loginError {
                    failureMessage(error)
                }
            }

            Section("Погода") {
                Toggle("Загружать погоду из интернета", isOn: Binding(get: { !model.offline }, set: { model.setOffline(!$0) }))
                Text("Без интернета приложение использует сохранённую погоду и рассчитывает освещение.")
                    .foregroundStyle(.secondary)
            }

            if !model.hiddenWallpapers.isEmpty {
                Section("Скрытые кадры") {
                    ForEach(model.hiddenWallpapers.keys.sorted(), id: \.self) { id in
                        let title = model.hiddenWallpapers[id] ?? id
                        LabeledContent(title) {
                            Button("Вернуть") { model.restoreWallpaper(id) }
                                .accessibilityLabel("Вернуть кадр «\(title)»")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 480, height: 384)
        .onAppear { model.refreshLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLoginStatus()
        }
    }
}

private func failureMessage(_ title: String) -> some View {
    Label {
        Text(title)
    } icon: {
        Image(systemName: "exclamationmark.circle")
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
    }
    .font(.callout)
    .foregroundStyle(.primary)
    .fixedSize(horizontal: false, vertical: true)
}
