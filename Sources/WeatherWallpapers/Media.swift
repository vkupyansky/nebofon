import AVKit
import CoreImage
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum WallpaperSource: Sendable {
    case apple
    case folder
    case sample

    var title: String {
        switch self {
        case .apple: "Обои macOS"
        case .folder: "Моя папка"
        case .sample: "Фотоколлекция"
        }
    }
}

enum WallpaperKind: Sendable {
    case photo
    case video

    fileprivate init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "heic", "heif", "png": self = .photo
        case "mov", "mp4", "m4v": self = .video
        default: return nil
        }
    }
}

struct PhotoCredit: Equatable, Sendable {
    let attribution: String
    let sourceURL: URL
    let license: String
    let licenseURL: URL?
}

struct WallpaperAsset: Identifiable, Equatable, Sendable {
    var id: URL { url }

    var preferenceID: String {
        switch source {
        case .sample: "sample:\(url.lastPathComponent)"
        case .apple: "apple:\(url.lastPathComponent)"
        case .folder:
            "folder:" + SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).description
        }
    }

    let url: URL
    let title: String
    let series: String
    let source: WallpaperSource
    let kind: WallpaperKind
    let width: Int
    let height: Int
    let weather: WeatherCondition?
    let phase: LightPhase?
    var photoCredit: PhotoCredit? = nil
    var snowCovered = false
}

enum WallpaperCatalog {
    static func bundledPhotos() async -> [WallpaperAsset] {
        var result: [WallpaperAsset] = []
        if let url = Bundle.main.url(forResource: "ISS030-E-110900", withExtension: "jpg"),
           var asset = await read(url, label: .init("Северное сияние с МКС", "Земля из космоса", .clear, .night), source: .sample) {
            asset.photoCredit = PhotoCredit(
                attribution: "Снимок NASA ISS030‑E‑110900", sourceURL: URL(string: "https://eol.jsc.nasa.gov/Collections/EarthObservatory/articles/AuroraandManicouaganCrater.htm")!,
                license: "Условия NASA", licenseURL: URL(string: "https://eol.jsc.nasa.gov/FAQ/default.htm")!
            )
            result.append(asset)
        }
        if let folder = Bundle.main.resourceURL?.appending(path: "CatalogPhotos", directoryHint: .isDirectory) {
            result += await bundledPhotos(in: folder)
        }
        return result
    }

    static func bundledPhotos(in folder: URL) async -> [WallpaperAsset] {
        struct Entry: Decodable {
            let filename: String
            let title: String
            let series: String
            let weather: WeatherCondition?
            let phase: LightPhase?
            let snowCovered: Bool?
            let credit: String
            let sourceURL: URL
            let license: String
            let licenseURL: URL?
        }

        let manifest = folder.appending(path: "credits.json")
        guard let data = try? Data(contentsOf: manifest),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var result: [WallpaperAsset] = []
        for entry in entries {
            guard !Task.isCancelled else { return [] }
            guard entry.filename == URL(filePath: entry.filename).lastPathComponent,
                  entry.sourceURL.scheme == "https", entry.licenseURL.map({ $0.scheme == "https" }) ?? true else { continue }
            let url = folder.appending(path: entry.filename)
            guard var asset = await read(url, label: .init(entry.title, entry.series, entry.weather, entry.phase,
                                                         snowCovered: entry.snowCovered ?? false), source: .sample),
                  asset.kind == .photo else { continue }
            asset.photoCredit = PhotoCredit(attribution: entry.credit, sourceURL: entry.sourceURL, license: entry.license, licenseURL: entry.licenseURL)
            result.append(asset)
        }
        return result
    }

    static func stock() async -> [WallpaperAsset] {
        let systemPictures = URL(filePath: "/System/Library/Desktop Pictures", directoryHint: .isDirectory)
        let bundledGoldenGate = URL(filePath: "/System/Library/Wallpapers/.default/Golden Gate.mov")
        let aerialCache = URL.homeDirectory.appending(path: "Library/Application Support/com.apple.wallpaper/aerials")
        let legacyCache = URL(filePath: "/Library/Application Support/com.apple.idleassetsd/Customer")
        let oldVideoDirectories = ["4KSDR240FPS", "4KSDR", "4KHDR240FPS", "4KHDR"]

        var result: [WallpaperAsset] = []
        for item in stockPictures {
            guard !Task.isCancelled else { return [] }
            let full = systemPictures.appending(path: item.path)
            if let asset = await read(full, label: item.label, source: .apple) {
                result.append(asset)
            }
        }
        guard !Task.isCancelled else { return [] }
        let desktopDefault = URL(filePath: "/System/Library/PrivateFrameworks/SystemDesktopAppearance.framework/Versions/A/Resources/DefaultBackground.jpg")
        if isSequoiaPhoto(desktopDefault), let sequoia = await read(
            desktopDefault, label: .init("Секвойи в тумане", "Секвойи", .fog, .day), source: .apple
        ) {
            result.append(sequoia)
        }

        for item in stockAerials {
            let filename = item.id + ".mov"
            let newVideo = aerialCache.appending(path: "videos").appending(path: filename)
            let oldVideos = oldVideoDirectories.map { legacyCache.appending(path: $0).appending(path: filename) }
            let bundled = item.id == goldenGateSunsetID ? [bundledGoldenGate] : []
            for local in bundled + [newVideo] + oldVideos {
                guard !Task.isCancelled else { return [] }
                if let asset = await read(local, label: item.label, source: .apple) {
                    result.append(asset)
                    break
                }
            }
        }
        return result
    }

    private static func isSequoiaPhoto(_ url: URL) -> Bool {
        // The generic name can point to different artwork after an OS update.
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return digest == "8d0083793f1d24fcf2aa0ed2750e71b713125833db8619422db448c1ee91f533"
    }

    static func importFolder(_ folder: URL) async throws -> [WallpaperAsset] {
        try Task.checkCancellation()
        let folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ]
        // Check that the top-level folder can be opened before a recursive enumeration skips unreadable subfolders.
        _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let entries = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { throw CocoaError(.fileReadUnknown) }

        var result: [WallpaperAsset] = []
        while let url = entries.nextObject() as? URL {
            try Task.checkCancellation()
            guard WallpaperKind(url: url) != nil,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
            else { continue }

            let label = importedLabel(for: url, depth: entries.level, folderName: folder.lastPathComponent)
            if let asset = await read(url, label: label, source: .folder) {
                result.append(asset)
            }
        }
        return result.sorted { $0.url.path < $1.url.path }
    }

    static func select(from assets: [WallpaperAsset], weather: WeatherCondition, phase: LightPhase,
                       snowCover: Bool? = nil) -> WallpaperAsset? {
        bestMatches(from: assets, weather: weather, phase: phase, snowCover: snowCover).first
    }

    static func bestMatches(from assets: [WallpaperAsset], weather: WeatherCondition, phase: LightPhase,
                            snowCover: Bool?) -> [WallpaperAsset] {
        let candidates = if phase == .night {
            assets.filter { asset in
                asset.phase == .night || asset.phase == nil
                    || (asset.phase == .dusk && weather == .cloudy && asset.weather == .cloudy
                        && (!asset.snowCovered || snowCover != false))
            }
        } else {
            assets
        }
        let scored = candidates.map { (asset: $0, rank: score($0, weather: weather, phase: phase, snowCover: snowCover)) }
        guard let best = scored.map(\.rank.distance).min() else { return [] }
        return scored.filter { $0.rank.distance == best }.sorted { lhs, rhs in
            if lhs.rank.sourcePriority != rhs.rank.sourcePriority { return lhs.rank.sourcePriority < rhs.rank.sourcePriority }
            return lhs.asset.preferenceID < rhs.asset.preferenceID
        }.map(\.asset)
    }

    private struct Label: Sendable {
        let title: String
        let series: String
        let weather: WeatherCondition?
        let phase: LightPhase?
        let snowCovered: Bool

        init(_ title: String, _ series: String, _ weather: WeatherCondition?, _ phase: LightPhase?,
             snowCovered: Bool = false) {
            self.title = title
            self.series = series
            self.weather = weather
            self.phase = phase
            self.snowCovered = snowCovered
        }
    }

    private static let sonomaHorizonSize = 5_134_834
    private static let sonomaHorizonDigest = "bd82a761cd254cb8580cd2ed1474754d589b365b117db90488dac8eeded47a2e"

    private static let stockPictures: [(path: String, label: Label)] = [
        ("Big Sur Coastline.heic", .init("Побережье Биг-Сура", "Биг-Сур", .clear, .day)),
        ("Big Sur Mountains.heic", .init("Дымка над горами Биг-Сура", "Биг-Сур", nil, .day)),
        ("Big Sur Night Grasses.heic", .init("Травы Биг-Сура ночью", "Биг-Сур", nil, .night)),
        ("Big Sur Shore Rocks.heic", .init("Скалы у моря", "Биг-Сур", nil, .day)),
        ("Catalina Clouds.heic", .init("Облака над Каталиной", "Каталина", .cloudy, .day)),
        ("Catalina Evening.heic", .init("Каталина вечером", "Каталина", nil, .dusk)),
        ("Catalina Sunset.heic", .init("Дымка над Каталиной на закате", "Каталина", .fog, .dusk)),
        (".wallpapers/Sonoma Horizon/Sonoma Horizon.heic", .init("Холмы Сономы", "Сонома", .cloudy, .day))
    ]

    private static let goldenGateSunsetID = "4207734D-74FE-4F92-B5E1-6EC8DEE24A15"

    private static let stockAerials: [(id: String, label: Label)] = [
        (goldenGateSunsetID, .init("Золотые Ворота на закате", "Сан-Франциско", .clear, .dusk)),
        ("4C108785-A7BA-422E-9C79-B0129F1D5550", .init("Тахо днём", "Озеро Тахо", .clear, .day)),
        ("B2FC91ED-6891-4DEB-85A1-268B2B4160B6", .init("Тахо утром", "Озеро Тахо", nil, .dawn)),
        ("52ACB9B8-75FC-4516-BC60-4550CFF3B661", .init("Тахо вечером", "Озеро Тахо", nil, .dusk)),
        ("CF6347E2-4F81-4410-8892-4830991B6C5A", .init("Тахо ночью", "Озеро Тахо", nil, .night)),
        ("6D6834A4-2F0F-479A-B053-7D4DC5CB8EB7", .init("Секвойи на рассвете", "Секвойи", nil, .dawn)),
        ("97C3047F-ED39-472C-9778-CABF25D8682D", .init("Секвойи ночью", "Секвойи", nil, .night)),
        ("097CA871-A1C2-40F7-97F0-EFAABF555BBC", .init("Туман над Сономой", "Сонома", .fog, .day)),
        ("C3C48B18-E4AE-4A62-877D-0B0D74CDC9E0", .init("Лес Сономы в тумане", "Сонома", .fog, .day)),
        ("B8F204CE-6024-49AB-85F9-7CA2F6DCD226", .init("Рассвет над льдами Гренландии", "Гренландия", .snow, .dawn)),
        ("DAD82DCE-F3AE-4AEC-8A79-1694D412FC0A", .init("Зимняя долина Йосемити", "Йосемити", .snow, .day)),
        ("25A6CFB2-3570-4448-B114-244A4E454B7A", .init("Облака над Патагонией", "Патагония", .cloudy, .day)),
        ("03EC0F5E-CCA8-4E0A-9FEC-5BD1CE151182", .init("Сияние над Антарктикой", "Земля из космоса", .clear, .night))
    ]

    private static let weatherTags: [String: WeatherCondition] = [
        "clear": .clear, "ясно": .clear, "cloudy": .cloudy, "облачно": .cloudy, "fog": .fog, "туман": .fog,
        "rain": .rain, "дождь": .rain, "snow": .snow, "снег": .snow, "storm": .storm, "гроза": .storm
    ]

    private static let phaseTags: [String: LightPhase] = [
        "dawn": .dawn, "рассвет": .dawn, "day": .day, "день": .day,
        "dusk": .dusk, "закат": .dusk, "night": .night, "ночь": .night
    ]
    private static let snowCoverTags: Set<String> = ["winter", "зима", "snow-cover", "снег-на-земле"]

    private static func importedLabel(for url: URL, depth: Int, folderName: String) -> Label {
        let stem = url.deletingPathExtension().lastPathComponent
        let filenameParts = stem.components(separatedBy: "__")
        let directories = url.deletingLastPathComponent().pathComponents.suffix(max(0, depth - 1))
        let tokens = (Array(directories) + filenameParts).map(normalizeTag)
        let friendlyTitle = filenameParts.filter { !isTag(normalizeTag($0)) }.joined(separator: " ")
        let series = directories.first { !isTag(normalizeTag($0)) } ?? folderName
        return Label(
            friendlyTitle.isEmpty ? series : friendlyTitle, series,
            tokens.compactMap { weatherTags[$0] }.last, tokens.compactMap { phaseTags[$0] }.last,
            snowCovered: !snowCoverTags.isDisjoint(with: tokens)
        )
    }

    private static func normalizeTag(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isTag(_ token: String) -> Bool {
        weatherTags[token] != nil || phaseTags[token] != nil || snowCoverTags.contains(token)
    }

    private static func read(_ url: URL, label: Label, source: WallpaperSource) async -> WallpaperAsset? {
        guard let kind = WallpaperKind(url: url), FileManager.default.isReadableFile(atPath: url.path) else { return nil }

        let dimensions: (width: Int, height: Int)?
        switch kind {
        case .photo:
            dimensions = photoDimensions(url)
        case .video:
            dimensions = await videoDimensions(url)
        }
        guard let dimensions, dimensions.width <= 80_000_000 / dimensions.height else { return nil }
        return WallpaperAsset(
            url: url, title: label.title, series: label.series, source: source, kind: kind,
            width: dimensions.width, height: dimensions.height,
            weather: label.weather, phase: label.phase, snowCovered: label.snowCovered
        )
    }

    private static func photoDimensions(_ url: URL) -> (width: Int, height: Int)? {
        if ["heic", "heif"].contains(url.pathExtension.lowercased()),
           (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == sonomaHorizonSize,
           let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
           let dimensions = verifiedSonomaHorizonDimensions(in: bytes) {
            return dimensions
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return photoDimensions(source, heifImage: CIImage(contentsOf: url, options: [.applyOrientationProperty: true]))
    }

    fileprivate static func verifiedSonomaHorizonDimensions(in data: Data) -> (width: Int, height: Int)? {
        // Reading metadata from this system HEIC can leak its ICC header in ColorSync.
        // Match the original bytes before trusting the known dimensions and primary index.
        guard data.count == sonomaHorizonSize else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == sonomaHorizonDigest ? (3840, 2160) : nil
    }

    fileprivate static func photoDimensions(
        _ source: CGImageSource, heifImage: @autoclosure () -> CIImage?
    ) -> (width: Int, height: Int)? {
        if isHEIF(CGImageSourceGetType(source) as String?) {
            // ImageIO's HEIF metadata read can retain ICC data in ColorSync. Core Image reads the oriented extent.
            guard let extent = heifImage()?.extent,
                  let width = Int(exactly: extent.width), width > 0,
                  let height = Int(exactly: extent.height), height > 0 else { return nil }
            return (width, height)
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    fileprivate static func isHEIF(_ type: String?) -> Bool {
        type == UTType.heic.identifier || type == UTType.heif.identifier
    }

    private static func videoDimensions(_ url: URL) async -> (width: Int, height: Int)? {
        await videoDimensions(AVURLAsset(url: url))
    }

    fileprivate static func videoDimensions(_ asset: AVURLAsset) async -> (width: Int, height: Int)? {
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration),
              playable, duration.isNumeric, duration.seconds > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let oriented = size.applying(transform)
        let width = abs(oriented.width)
        let height = abs(oriented.height)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              width <= CGFloat(Int32.max), height <= CGFloat(Int32.max)
        else { return nil }
        return (Int(width), Int(height))
    }

    private static func score(_ asset: WallpaperAsset, weather: WeatherCondition, phase: LightPhase,
                              snowCover: Bool?) -> (distance: Int, sourcePriority: Int) {
        let phaseDistance = phaseDistance(asset.phase, phase)
        let weatherDistance = weatherDistance(asset.weather, weather)
        // A closer scene wins. Prefer Apple media among equally suitable files.
        let sourcePriority = switch asset.source {
        case .apple: 0
        case .folder: 1
        case .sample: 2
        }
        let showsSnow = asset.snowCovered || asset.weather == .snow
        let groundDistance = snowCover.map { $0 == showsSnow ? 0 : ($0 ? 6 : 12) } ?? 0
        return (phaseDistance + 3 * weatherDistance + groundDistance, sourcePriority)
    }

    private static func phaseDistance(_ candidate: LightPhase?, _ target: LightPhase) -> Int {
        guard let candidate else { return 5 }
        if candidate == target { return 0 }
        switch (candidate, target) {
        case (.dawn, .dusk), (.dusk, .dawn): return 4
        case (.day, .night), (.night, .day): return 40
        case (.night, _), (_, .night): return 8
        default: return 6
        }
    }

    private static func weatherDistance(_ candidate: WeatherCondition?, _ target: WeatherCondition) -> Int {
        guard target != .unknown else { return 0 }
        guard let candidate else { return 3 }
        if candidate == target { return 0 }
        switch (candidate, target) {
        case (.cloudy, .fog), (.fog, .cloudy), (.cloudy, .rain), (.cloudy, .snow), (.cloudy, .storm),
             (.rain, .storm), (.storm, .rain): return 2
        default: return 7
        }
    }
}

struct TransitioningWallpaperPreview: View {
    let asset: WallpaperAsset?
    let aspectRatio: CGFloat
    let playingURL: URL?
    let revision: Int
    let onDisplayed: (WallpaperAsset?) -> Void
    let onFailure: (WallpaperAsset) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @ViewState private var scenes: [SceneFrame] = []
    @ViewState private var loadFailed = false

    var body: some View {
        GeometryReader { frame in
            let request = asset.map {
                PreviewRequest(asset: $0, revision: revision, raster: PreviewRaster(asset: $0, size: frame.size, scale: displayScale))
            }
            ZStack {
                if asset != nil || !scenes.isEmpty { Color.black }
                ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                    ZStack {
                        Color.black
                        Image(decorative: scene.image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: frame.size.width, height: frame.size.height)
                            .clipped()
                        if index == 0, scene.asset.kind == .video, playingURL == scene.asset.url {
                            VideoSurface(url: scene.asset.url) { onFailure(scene.asset) }
                        }
                    }
                    .frame(width: frame.size.width, height: frame.size.height)
                    .clipped()
                    .compositingGroup()
                    .zIndex(Double(index))
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
                if loadFailed, !scenes.isEmpty {
                    Label("Следующий кадр недоступен", systemImage: "exclamationmark.triangle")
                        .padding(8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .zIndex(Double(scenes.count))
                } else if loadFailed {
                    ContentUnavailableView("Файл недоступен", systemImage: "photo")
                        .foregroundStyle(.white)
                } else if asset != nil, scenes.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .frame(width: frame.size.width, height: frame.size.height)
            .clipped()
            .task(id: PreviewWork(request: request, fading: scenes.count == 2)) {
                await loadScene(request)
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .accessibilityLabel(scenes.last?.asset.title ?? asset?.title ?? "Предпросмотр")
        .onDisappear { clearScenes() }
    }

    private func clearScenes() {
        scenes.removeAll()
        loadFailed = false
        onDisplayed(nil)
    }

    private func loadScene(_ request: PreviewRequest?) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            clearScenes()
            return
        }
        // The next request waits for the current fade to finish. Only the visible pair retains images.
        guard scenes.count < 2, scenes.last?.request != request else { return }
        loadFailed = false
        let image = await PreviewDecoder.shared.image(for: request.asset, raster: request.raster)
        guard !Task.isCancelled, scenes.count < 2 else { return }
        guard let image else {
            loadFailed = true
            onFailure(request.asset)
            return
        }
        let previous = scenes.last?.request
        if reduceMotion || previous == nil || (previous?.asset == request.asset && previous?.revision == request.revision) {
            let id = previous?.asset == request.asset ? scenes.last?.id ?? UUID() : UUID()
            scenes = [SceneFrame(id: id, request: request, image: image)]
            onDisplayed(request.asset)
            return
        }

        let scene = SceneFrame(id: UUID(), request: request, image: image)
        let sceneID = scene.id
        withAnimation(.easeInOut(duration: 0.9)) {
            scenes.append(scene)
        } completion: {
            guard scenes.count == 2, scenes.last?.id == sceneID else { return }
            scenes.removeFirst()
            onDisplayed(scenes.first?.asset)
        }
    }

    nonisolated static func previewImage(for asset: WallpaperAsset) async -> CGImage? {
        await decodeImage(for: asset, maximumSide: nil)
    }

    nonisolated static func decodeImage(for asset: WallpaperAsset, maximumSide: Int?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if asset.kind == .video {
            let video = AVURLAsset(url: asset.url)
            if maximumSide != nil {
                guard let dimensions = await WallpaperCatalog.videoDimensions(video), !Task.isCancelled,
                      dimensions.width == asset.width, dimensions.height == asset.height else { return nil }
            }
            let generator = AVAssetImageGenerator(asset: video)
            generator.appliesPreferredTrackTransform = true
            if let maximumSide {
                generator.maximumSize = CGSize(width: maximumSide, height: maximumSide)
            }
            let image = try? await generator.image(at: .zero).image
            return Task.isCancelled ? nil : image
        }
        return autoreleasepool {
            decodePhoto(for: asset, maximumSide: maximumSide)
        }
    }

    private nonisolated static func decodePhoto(for asset: WallpaperAsset, maximumSide: Int?) -> CGImage? {
        guard let data = try? Data(contentsOf: asset.url, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        lazy var heifImage = CIImage(data: data, options: [.applyOrientationProperty: true])
        let verifiedStockDimensions = WallpaperCatalog.verifiedSonomaHorizonDimensions(in: data)
        guard let dimensions = verifiedStockDimensions ?? WallpaperCatalog.photoDimensions(source, heifImage: heifImage),
              dimensions.width == asset.width, dimensions.height == asset.height, !Task.isCancelled else { return nil }
        let type = CGImageSourceGetType(source) as String?
        if verifiedStockDimensions == nil, WallpaperCatalog.isHEIF(type),
           CGImageSourceGetPrimaryImageIndex(source) != 0, let heifImage {
            // ImageIO can thumbnail the first image even when given the HEIF primary image index.
            let side = CGFloat(max(asset.width, asset.height))
            let scale = min(1, CGFloat(maximumSide ?? Int(side)) / side)
            let image = heifImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            return heifContext.createCGImage(image, from: image.extent.integral, format: .RGBA8,
                                             colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
        }
        if type == UTType.jpeg.identifier {
            // ImageIO can return a plausible size and a partly gray frame for an interrupted JPEG.
            guard let last = data.lastIndex(where: { ![0x00, 0x09, 0x0a, 0x0d, 0x20].contains($0) }),
                  last > data.startIndex, data[last - 1] == 0xff, data[last] == 0xd9 else { return nil }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide ?? max(asset.width, asset.height)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static let heifContext = CIContext(options: [.cacheIntermediates: false])

    private struct PreviewRequest: Equatable {
        let asset: WallpaperAsset
        let revision: Int
        let raster: PreviewRaster
    }

    private struct PreviewWork: Equatable {
        let request: PreviewRequest?
        let fading: Bool
    }

    private struct SceneFrame: Identifiable {
        let id: UUID
        let request: PreviewRequest
        let image: CGImage

        var asset: WallpaperAsset { request.asset }
    }
}

struct PreviewRaster: Equatable, Sendable {
    let maximumSide: Int

    init(asset: WallpaperAsset, size: CGSize, scale: CGFloat) {
        let width = CGFloat(asset.width)
        let height = CGFloat(asset.height)
        let sourceSide = max(asset.width, asset.height)
        let fill = max(size.width * scale / width, size.height * scale / height)
        // Round up to keep Retina detail without restarting decoding on every pixel of a window resize.
        let side = max(1, Int(ceil(CGFloat(sourceSide) * min(1, fill))))
        maximumSide = min(sourceSide, ((side + 255) / 256) * 256)
    }
}

private actor PreviewDecoder {
    static let shared = PreviewDecoder()

    private var last: (id: UUID, job: Task<CGImage?, Never>)?

    func image(for asset: WallpaperAsset, raster: PreviewRaster) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let id = UUID()
        let earlier = last?.job
        let job = Task.detached(priority: .userInitiated) { () -> CGImage? in
            // ImageIO may finish a synchronous decode after cancellation, so wait for it before starting another.
            _ = await earlier?.value
            guard !Task.isCancelled else { return nil }
            return await TransitioningWallpaperPreview.decodeImage(for: asset, maximumSide: raster.maximumSide)
        }
        last = (id, job)
        let image = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if last?.id == id { last = nil }
        return image
    }
}

private struct VideoSurface: View {
    let url: URL
    let onFailure: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var ready = false

    var body: some View {
        LoopingVideo(url: url, onReady: {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { ready = true }
        }, onFailure: onFailure)
        .opacity(ready ? 1 : 0)
    }
}

private struct LoopingVideo: NSViewRepresentable {
    let url: URL
    let onReady: @MainActor () -> Void
    let onFailure: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspectFill
        view.player = context.coordinator.player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.url != url { coordinator.stop() }
        coordinator.onReady = onReady
        guard coordinator.url != url else { return }
        coordinator.url = url
        let activeURL = url
        coordinator.readiness = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak coordinator] _, change in
            guard change.newValue == true else { return }
            Task { @MainActor [weak coordinator] in
                guard coordinator?.url == activeURL else { return }
                coordinator?.onReady?()
            }
        }
        coordinator.preparation = Task { @MainActor [weak coordinator] in
            let asset = AVURLAsset(url: activeURL)
            let playback = try? await asset.load(.isPlayable, .duration)
            guard !Task.isCancelled, let coordinator, coordinator.url == activeURL else { return }
            guard let (playable, duration) = playback, playable, duration.isNumeric, duration.seconds > 0 else {
                onFailure()
                return
            }
            let looper = AVPlayerLooper(player: coordinator.player, templateItem: AVPlayerItem(asset: asset))
            coordinator.looper = looper
            coordinator.failure = looper.observe(\.status, options: [.initial, .new]) { [weak coordinator] _, change in
                guard change.newValue == .failed else { return }
                Task { @MainActor [weak coordinator] in
                    guard coordinator?.url == activeURL else { return }
                    onFailure()
                }
            }
            coordinator.player.play()
        }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.stop()
        view.player = nil
    }

    @MainActor final class Coordinator {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var readiness: NSKeyValueObservation?
        var failure: NSKeyValueObservation?
        var preparation: Task<Void, Never>?
        var url: URL?
        var onReady: (@MainActor () -> Void)?

        init() { player.isMuted = true }

        func stop() {
            url = nil
            onReady = nil
            preparation?.cancel()
            preparation = nil
            readiness = nil
            failure = nil
            player.pause()
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
        }
    }
}
