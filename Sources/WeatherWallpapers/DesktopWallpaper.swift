import AppKit
import ColorSync
import CryptoKit
import Darwin
import IOKit.graphics
import ImageIO
import UniformTypeIdentifiers

struct DesktopPixelSize: Equatable, Sendable {
    let width: Int
    let height: Int
}

struct PreviewDisplay: Equatable, Sendable {
    let canvasWidth: Int
    let canvasHeight: Int
    let nativeWidth: Int?
    let nativeHeight: Int?

    var aspectRatio: CGFloat { CGFloat(canvasWidth) / CGFloat(canvasHeight) }

    var wallpaperSize: DesktopPixelSize {
        let width = CGFloat(nativeWidth ?? canvasWidth)
        let height = CGFloat(nativeHeight ?? canvasHeight)
        return DesktopPixelSize(width: max(1, Int(min(width, height * aspectRatio).rounded())),
                                height: max(1, Int(min(height, width / aspectRatio).rounded())))
    }

    func canFill(sourceWidth: Int, sourceHeight: Int) -> Bool {
        let target = wallpaperSize
        return sourceWidth >= target.width && sourceHeight >= target.height
    }

}

struct DesktopDisplay: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    let stableID: String
    let name: String
    let isBuiltIn: Bool
    let geometry: PreviewDisplay

    @MainActor
    static func connected() -> [DesktopDisplay] {
        withDistinctNames(NSScreen.screens.compactMap(describe))
    }

    static func withDistinctNames(_ screens: [DesktopDisplay]) -> [DesktopDisplay] {
        let groups = Dictionary(grouping: screens, by: \.name)
        return screens.map { screen in
            let matching = groups[screen.name, default: []].sorted { ($0.stableID, $0.id) < ($1.stableID, $1.id) }
            guard matching.count > 1, let index = matching.firstIndex(where: { $0.id == screen.id }) else { return screen }
            return DesktopDisplay(id: screen.id, stableID: screen.stableID, name: "\(screen.name) \(index + 1)",
                                  isBuiltIn: screen.isBuiltIn, geometry: screen.geometry)
        }
    }

    @MainActor
    fileprivate static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { displayID(of: $0) == id }
    }

    @MainActor
    fileprivate static func describe(_ screen: NSScreen) -> DesktopDisplay? {
        guard let id = displayID(of: screen) else { return nil }
        let isBuiltIn = CGDisplayIsBuiltin(id) != 0
        let mode = CGDisplayCopyDisplayMode(id)
        let canvas = oriented(width: mode?.pixelWidth ?? Int((screen.frame.width * screen.backingScaleFactor).rounded()),
                              height: mode?.pixelHeight ?? Int((screen.frame.height * screen.backingScaleFactor).rounded()),
                              portrait: screen.frame.height > screen.frame.width)
        guard canvas.width > 0, canvas.height > 0 else { return nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        let nativeModes = modes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
        let native = nativeModes.first.flatMap { first in
            nativeModes.allSatisfy { $0.pixelWidth == first.pixelWidth && $0.pixelHeight == first.pixelHeight }
                ? oriented(width: first.pixelWidth, height: first.pixelHeight, portrait: canvas.height > canvas.width)
                : nil
        }
        let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
        let stableID = uuid.map { CFUUIDCreateString(nil, $0) as String }
            ?? (isBuiltIn ? "built-in" : "display-\(id)")
        return DesktopDisplay(id: id, stableID: stableID, name: screen.localizedName, isBuiltIn: isBuiltIn,
                              geometry: PreviewDisplay(canvasWidth: canvas.width, canvasHeight: canvas.height,
                                                       nativeWidth: native?.width, nativeHeight: native?.height))
    }

    @MainActor
    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let value = screen.deviceDescription[key] as? NSNumber,
              value.uint32Value != kCGNullDirectDisplay else { return nil }
        return value.uint32Value
    }

    private static func oriented(width: Int, height: Int, portrait: Bool) -> DesktopPixelSize {
        if portrait != (height > width) { return DesktopPixelSize(width: height, height: width) }
        return DesktopPixelSize(width: width, height: height)
    }
}

struct DesktopWallpaperRequest: Equatable, Sendable {
    let display: DesktopDisplay
    let asset: WallpaperAsset
}

enum DesktopWallpaperIssue: Error, Equatable, Sendable {
    case sourceUnavailable
    case insufficientResolution
    case storageUnavailable
    case storageLimitReached
    case displayChanged
    case systemRejected
    case changeUnconfirmed

    var message: String {
        switch self {
        case .sourceUnavailable: "Кадр недоступен. Выберите другой источник или перечитайте папку."
        case .insufficientResolution: "Кадр слишком мал для этого экрана. Выберите другой источник."
        case .storageUnavailable: "Не удалось сохранить кадр. Проверьте свободное место и повторите попытку."
        case .storageLimitReached: "Папка готовых кадров достигла лимита. Текущие обои останутся на месте."
        case .displayChanged: "Экран отключился или изменились его настройки."
        case .systemRejected: "macOS не приняла обои. Попробуйте применить их ещё раз."
        case .changeUnconfirmed: "macOS не подтвердила смену обоев. Проверьте рабочий стол или попробуйте ещё раз."
        }
    }
}

struct DesktopWallpaperFailure: Equatable, Sendable {
    let display: DesktopDisplay
    let asset: WallpaperAsset
    let issue: DesktopWallpaperIssue

    var displayName: String { display.name }
    var message: String { issue.message }
}

struct DesktopWallpaperResult: Equatable, Sendable {
    var applied = 0
    var unchanged = 0
    var failures: [DesktopWallpaperFailure] = []
    var wasCancelled = false
}

@MainActor
protocol DesktopWallpaperWorkspace {
    func display(id: CGDirectDisplayID) -> DesktopDisplay?
    func currentImage(for id: CGDirectDisplayID) -> URL?
    func setImage(_ image: URL, for id: CGDirectDisplayID) throws
}

struct SystemDesktopWallpaperWorkspace: DesktopWallpaperWorkspace {
    func display(id: CGDirectDisplayID) -> DesktopDisplay? {
        DesktopDisplay.screen(for: id).flatMap(DesktopDisplay.describe)
    }

    func currentImage(for id: CGDirectDisplayID) -> URL? {
        DesktopDisplay.screen(for: id).flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }

    func setImage(_ image: URL, for id: CGDirectDisplayID) throws {
        guard let screen = DesktopDisplay.screen(for: id) else { throw DesktopWallpaperIssue.displayChanged }
        try NSWorkspace.shared.setDesktopImageURL(image, for: screen, options: [
            .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
            .allowClipping: NSNumber(value: true)
        ])
    }
}

@MainActor
final class DesktopWallpaperController {
    private let directory: URL
    private let workspace: any DesktopWallpaperWorkspace
    private let storageLimit: Int
    private let aliases = DesktopWallpaperAliases()
    private var generation = 0
    private var pendingPreparation: Task<URL, any Error>?

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "local.weatherwallpapers.preview/Wallpapers", directoryHint: .isDirectory),
         workspace: any DesktopWallpaperWorkspace = SystemDesktopWallpaperWorkspace(),
         storageLimit: Int = DesktopWallpaperImage.storageLimit) {
        self.directory = directory
        self.workspace = workspace
        self.storageLimit = storageLimit
    }

    func cancelPending() {
        generation &+= 1
        pendingPreparation?.cancel()
        pendingPreparation = nil
    }

    func apply(_ requests: [DesktopWallpaperRequest]) async -> DesktopWallpaperResult {
        guard !Task.isCancelled else { return DesktopWallpaperResult(wasCancelled: true) }
        cancelPending()
        let current = generation
        var result = DesktopWallpaperResult()

        for request in requests {
            do {
                try verifyCurrentGeneration(current)
                try verifyDisplay(request.display)
                let output = directory
                let limit = storageLimit
                let aliases = self.aliases
                let preparation = Task.detached(priority: .utility) {
                    try await DesktopWallpaperImage.prepare(request.asset, size: request.display.geometry.wallpaperSize,
                                                            in: output, storageLimit: limit, aliases: aliases)
                }
                pendingPreparation = preparation
                let image = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: {
                    preparation.cancel()
                }
                try verifyCurrentGeneration(current)
                pendingPreparation = nil
                try verifyDisplay(request.display)

                if currentImageMatches(image, on: request.display.id) {
                    result.unchanged += 1
                } else {
                    try workspace.setImage(image, for: request.display.id)
                    try await confirmImage(image, on: request.display, generation: current)
                    result.applied += 1
                }
            } catch {
                if Task.isCancelled || generation != current || error is CancellationError {
                    if generation == current { pendingPreparation = nil }
                    result.wasCancelled = true
                    break
                }
                pendingPreparation = nil
                result.failures.append(DesktopWallpaperFailure(display: request.display, asset: request.asset,
                                                              issue: (error as? DesktopWallpaperIssue) ?? .systemRejected))
            }
        }
        return result
    }

    private func currentImageMatches(_ expected: URL, on id: CGDirectDisplayID) -> Bool {
        workspace.currentImage(for: id)?.resolvingSymlinksInPath() == expected.resolvingSymlinksInPath()
    }

    private func confirmImage(_ prepared: URL, on display: DesktopDisplay, generation: Int) async throws {
        if currentImageMatches(prepared, on: display.id) { return }
        for delay in [120, 250, 500] {
            try await Task.sleep(for: .milliseconds(delay))
            try verifyCurrentGeneration(generation)
            if currentImageMatches(prepared, on: display.id) { return }
        }
        try verifyDisplay(display)
        throw DesktopWallpaperIssue.changeUnconfirmed
    }

    private func verifyCurrentGeneration(_ current: Int) throws {
        try Task.checkCancellation()
        guard generation == current else { throw CancellationError() }
    }

    private func verifyDisplay(_ target: DesktopDisplay) throws {
        guard let active = workspace.display(id: target.id),
              active.stableID == target.stableID, active.geometry == target.geometry else {
            throw DesktopWallpaperIssue.displayChanged
        }
    }
}

actor DesktopWallpaperAliases {
    private var destinations: [URL: URL] = [:]

    func destination(for key: URL) -> URL? { destinations[key] }

    func remember(_ destination: URL, for key: URL) {
        if destinations.count >= 64, destinations[key] == nil, let previous = destinations.keys.first {
            destinations.removeValue(forKey: previous)
        }
        destinations[key] = destination
    }
}

enum DesktopWallpaperImage {
    static let storageLimit = 128 * 1024 * 1024

    static func prepare(_ asset: WallpaperAsset, size: DesktopPixelSize, in directory: URL,
                        storageLimit: Int, aliases: DesktopWallpaperAliases? = nil) async throws -> URL {
        try Task.checkCancellation()
        let source = asset.url.resolvingSymlinksInPath()
        guard source.isFileURL, let metadata = try? FileManager.default.attributesOfItem(atPath: source.path),
              metadata[.type] as? FileAttributeType == .typeRegular,
              let modified = metadata[.modificationDate] as? Date,
              let bytes = metadata[.size] as? NSNumber else { throw DesktopWallpaperIssue.sourceUnavailable }
        let fileNumber = (metadata[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let fingerprint = ["v1", source.path, String(fileNumber), String(bytes.uint64Value),
                           String(modified.timeIntervalSinceReferenceDate.bitPattern), String(size.width), String(size.height)]
            .joined(separator: "\u{0}")
        let key = SHA256.hash(data: Data(fingerprint.utf8)).map { String(format: "%02x", $0) }.joined()
        let destination = directory.appending(path: "\(key).jpg", directoryHint: .notDirectory)

        if FileManager.default.isReadableFile(atPath: destination.path) { return destination }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DesktopWallpaperIssue.storageUnavailable
        }
        if let alias = await aliases?.destination(for: destination), FileManager.default.isReadableFile(atPath: alias.path) {
            try Task.checkCancellation()
            return alias
        }
        guard let image = await TransitioningWallpaperPreview.previewImage(for: asset),
              image.width == asset.width, image.height == asset.height else {
            throw DesktopWallpaperIssue.sourceUnavailable
        }
        try Task.checkCancellation()
        let encoded = try autoreleasepool {
            let prepared = try crop(image, to: size)
            try Task.checkCancellation()
            let bytes = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw DesktopWallpaperIssue.storageUnavailable
            }
            CGImageDestinationAddImage(encoder, prepared, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
            guard CGImageDestinationFinalize(encoder) else { throw DesktopWallpaperIssue.storageUnavailable }
            return bytes as Data
        }

        let saved = try store(encoded, at: destination, in: directory, limit: storageLimit)
        if saved != destination { await aliases?.remember(saved, for: destination) }
        return saved
    }

    private static func store(_ data: Data, at destination: URL, in directory: URL, limit: Int) throws -> URL {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let lock = directory.appending(path: ".write-lock")
            let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
            guard descriptor >= 0 else { throw DesktopWallpaperIssue.storageUnavailable }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX) == 0 else { throw DesktopWallpaperIssue.storageUnavailable }
            // Closing the descriptor releases the lock. Other processes count and write under this same lock.
            try Task.checkCancellation()
            if FileManager.default.isReadableFile(atPath: destination.path) { return destination }
            // A locked-down frame may still belong to a different Space.
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw DesktopWallpaperIssue.storageUnavailable
            }

            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            var remaining = limit
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let values = try entry.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, let size = values.fileSize else { continue }
                if size == data.count, values.isSymbolicLink != true, isManagedFrame(entry),
                   let existing = try? Data(contentsOf: entry, options: .mappedIfSafe), existing == data {
                    return entry
                }
                remaining = size <= remaining ? remaining - size : -1
            }
            guard data.count <= remaining else { throw DesktopWallpaperIssue.storageLimitReached }
            try Task.checkCancellation()
            // macOS may retain the file URL in an inactive Space. Never evict or overwrite a committed frame.
            try data.write(to: destination, options: .atomic)
            return destination
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as DesktopWallpaperIssue {
            throw issue
        } catch {
            throw DesktopWallpaperIssue.storageUnavailable
        }
    }

    private static func isManagedFrame(_ url: URL) -> Bool {
        guard url.pathExtension == "jpg" else { return false }
        let name = url.deletingPathExtension().lastPathComponent.utf8
        return name.count == 64 && name.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func crop(_ source: CGImage, to size: DesktopPixelSize) throws -> CGImage {
        guard size.width > 0, size.height > 0, source.width >= size.width, source.height >= size.height else {
            throw DesktopWallpaperIssue.insufficientResolution
        }
        let width = CGFloat(size.width)
        let height = CGFloat(size.height)
        let imageWidth = CGFloat(source.width)
        let imageHeight = CGFloat(source.height)
        let scale = max(width / imageWidth, height / imageHeight)
        let coveredWidth = imageWidth * scale
        let coveredHeight = imageHeight * scale
        let sourceProfile = source.colorSpace.flatMap { profile in
            profile.model == .rgb && profile.supportsOutput
                && !CGColorSpaceUsesExtendedRange(profile) && !CGColorSpaceUsesITUR_2100TF(profile)
                && profile.copyICCData() != nil ? profile : nil
        }
        guard let colorSpace = sourceProfile ?? CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw DesktopWallpaperIssue.storageUnavailable
        }
        canvas.setFillColor(CGColor(gray: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        canvas.draw(source, in: CGRect(x: (width - coveredWidth) / 2, y: (height - coveredHeight) / 2,
                                      width: coveredWidth, height: coveredHeight))
        guard let image = canvas.makeImage() else { throw DesktopWallpaperIssue.storageUnavailable }
        return image
    }
}
