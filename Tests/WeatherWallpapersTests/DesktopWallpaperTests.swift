import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WeatherWallpapers

@MainActor
struct DesktopWallpaperTests {
    @Test(arguments: ["Карелия", "Финляндия"], [false, true])
    func incompleteFolderKeepsSelectedSeriesWhenOpeningAndRetrying(series: String, folderExists: Bool) async throws {
        let name = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let temporary = makeTemporaryFolder()
        let folder = temporary.appending(path: series, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if folderExists { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defaults.set(folder, forKey: "folder")
        defaults.set(series, forKey: "series")
        defaults.set(true, forKey: "offline")

        let model = AppModel(defaults: defaults, cache: WeatherCache(directory: temporary))
        model.setWindowVisible(true)
        defer { model.setWindowVisible(false) }
        for _ in 0..<100 where model.importing || !model.scannedStock { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.scannedStock)
        #expect((model.folderError == nil) == folderExists)
        #expect(model.selectedSeries == series)
        #expect(!model.isSeriesAvailable(series))
        #expect(model.matchingSeries == (series == "Финляндия" ? nil : series))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try writeFixture(in: folder)
        model.setFolder(folder)
        for _ in 0..<50 where model.importing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isSeriesAvailable(series))
        #expect(model.selectedSeries == series)
        #expect(model.matchingSeries == series)
    }

    @Test func builtinSelectionRemainsScopedWhenStartingWithLidClosed() throws {
        let name = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "offline")
        let folder = makeTemporaryFolder()
        let cache = WeatherCache(directory: folder)
        let builtIn = display(id: 1, width: 2, height: 2)
        let external = display(id: 2, width: 4, height: 2)
        let controller = DesktopWallpaperController(directory: folder, workspace: TestWallpaperWorkspace(displays: [builtIn, external]))

        let open = AppModel(defaults: defaults, cache: cache, desktopController: controller, initialDisplays: [builtIn, external])
        open.setDesktopEnabled(true)
        #expect(defaults.string(forKey: "desktopTargetID") == builtIn.stableID)
        let closed = AppModel(defaults: defaults, cache: cache, desktopController: controller, initialDisplays: [external])
        #expect(closed.desktopTargetID == builtIn.stableID)
        open.setDesktopEnabled(false)
    }

    @Test func closingPausesImportUntilWindowReopens() async throws {
        let name = "WeatherWallpapersTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let directory = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try writeFixture(in: directory)
        defaults.set(directory, forKey: "folder")
        defaults.set(true, forKey: "offline")

        let model = AppModel(defaults: defaults, cache: WeatherCache(directory: directory))
        model.setWindowVisible(true)
        try #require(model.importing)
        model.setWindowVisible(false)
        #expect(!model.importing)
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.importedRevision == 0)

        model.setWindowVisible(true)
        for _ in 0..<100 where model.importing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.imported.count == 1)
        #expect(model.importedRevision == 1)
    }

    @Test func duplicateScreenNamesAreDistinguishedInEitherDisplayOrder() {
        let geometry = display(id: 2, width: 4, height: 2).geometry
        let first = DesktopDisplay(id: 2, stableID: "A", name: "Display", isBuiltIn: false, geometry: geometry)
        let second = DesktopDisplay(id: 3, stableID: "B", name: "Display", isBuiltIn: false, geometry: geometry)
        let names = DesktopDisplay.withDistinctNames([second, first]).map(\.name)
        #expect(names == ["Display 2", "Display 1"])
    }

    @Test func centersTheCoverCropAndDoesNotUpscale() throws {
        let source = try stripedImage()
        let centered = try DesktopWallpaperImage.crop(source, to: DesktopPixelSize(width: 2, height: 2))
        #expect(centered.width == 2)
        #expect(centered.height == 2)
        let pixelData = try #require(centered.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(pixelData))
        #expect([bytes[0], bytes[1], bytes[2]] == [0, 255, 0])
        #expect(throws: DesktopWallpaperIssue.insufficientResolution) {
            try DesktopWallpaperImage.crop(source, to: DesktopPixelSize(width: 7, height: 2))
        }
    }

    @Test func preservesWideGamutSDRProfile() throws {
        let source = try stripedImage(space: CGColorSpace.displayP3)
        let centered = try DesktopWallpaperImage.crop(source, to: DesktopPixelSize(width: 2, height: 2))
        #expect(centered.colorSpace?.isWideGamutRGB == true)
    }

    @Test func recognizesUnconfirmedSetterWithoutRepeatingTheWrite() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = try writeFixture(in: folder)
        let screen = display(id: 2, width: 4, height: 2)
        let workspace = TestWallpaperWorkspace(displays: [screen])
        workspace.ignoreWrites = true
        let controller = DesktopWallpaperController(directory: folder.appending(path: "wallpapers"), workspace: workspace)

        let result = await controller.apply([DesktopWallpaperRequest(display: screen, asset: asset)])
        #expect(result.applied == 0)
        #expect(result.failures.map(\.issue) == [.changeUnconfirmed])
        #expect(workspace.writes == [2])
    }

    @Test func reappliesAnActiveSpaceWithoutRepeatingAnExistingWallpaper() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = try writeFixture(in: folder)
        let internalDisplay = display(id: 1, width: 2, height: 2)
        let wideDisplay = display(id: 2, width: 4, height: 2)
        let workspace = TestWallpaperWorkspace(displays: [internalDisplay, wideDisplay])
        let controller = DesktopWallpaperController(directory: folder.appending(path: "wallpapers"), workspace: workspace)
        let requests = [DesktopWallpaperRequest(display: internalDisplay, asset: asset),
                        DesktopWallpaperRequest(display: wideDisplay, asset: asset)]

        let initial = await controller.apply(requests)
        #expect(initial == DesktopWallpaperResult(applied: 2))
        let inner = try #require(workspace.currentImage(for: 1))
        let outer = try #require(workspace.currentImage(for: 2))
        #expect(inner != outer)
        let innerImage = try #require(CGImageSourceCreateWithURL(inner as CFURL, nil))
        let outerImage = try #require(CGImageSourceCreateWithURL(outer as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(innerImage, 0, nil)?.width == 2)
        #expect(CGImageSourceCreateImageAtIndex(outerImage, 0, nil)?.width == 4)

        let duplicate = await controller.apply(requests)
        #expect(duplicate == DesktopWallpaperResult(unchanged: 2))
        #expect(workspace.writes == [1, 2])

        workspace.current[2] = nil
        let afterSpaceChange = await controller.apply(requests)
        #expect(afterSpaceChange == DesktopWallpaperResult(applied: 1, unchanged: 1))
        #expect(workspace.writes == [1, 2, 2])
        #expect(workspace.currentImage(for: 2) == outer)
    }

    @Test func preparesRealPhotoAtBothDisplayResolutions() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let photos = await WallpaperCatalog.bundledPhotos(in: root.appending(path: "CatalogPhotos"))
        let photo = try #require(photos.first { $0.weather == .rain })
        let directory = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let screens = [display(id: 1, width: 3024, height: 1964), display(id: 2, width: 1920, height: 1080)]
        let workspace = TestWallpaperWorkspace(displays: screens)
        let controller = DesktopWallpaperController(directory: directory, workspace: workspace)
        let requests = screens.map { DesktopWallpaperRequest(display: $0, asset: photo) }

        #expect(await controller.apply(requests) == DesktopWallpaperResult(applied: 2))
        for screen in screens {
            let frameURL = try #require(workspace.currentImage(for: screen.id))
            let source = try #require(CGImageSourceCreateWithURL(frameURL as CFURL, nil))
            let frame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(frame.width == screen.geometry.wallpaperSize.width)
            #expect(frame.height == screen.geometry.wallpaperSize.height)
        }
        #expect(await controller.apply(requests) == DesktopWallpaperResult(unchanged: 2))
        #expect(workspace.writes == [1, 2])
    }

    @Test func storageLimitKeepsExistingWallpaperAndAllowsCacheHits() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = folder.appending(path: "wallpapers")
        let first = display(id: 1, width: 2, height: 2)
        let second = display(id: 2, width: 4, height: 2)
        let asset = try writeFixture(in: folder)
        let workspace = TestWallpaperWorkspace(displays: [first, second])
        let firstRequest = DesktopWallpaperRequest(display: first, asset: asset)
        let secondRequest = DesktopWallpaperRequest(display: second, asset: asset)
        let initial = DesktopWallpaperController(directory: frames, workspace: workspace)
        try #require(await initial.apply([firstRequest]) == DesktopWallpaperResult(applied: 1))
        let existing = try #require(workspace.currentImage(for: first.id))
        let bytes = try Data(contentsOf: existing)

        let restarted = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: bytes.count)
        let result = await restarted.apply([secondRequest, firstRequest])
        #expect(result.failures.map(\.issue) == [.storageLimitReached])
        #expect(result.unchanged == 1)
        #expect(workspace.writes == [first.id])
        #expect(try Data(contentsOf: existing) == bytes)
        let entries = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
        #expect(entries.filter { $0.pathExtension == "jpg" }.count == 1)
    }

    @Test func concurrentWallpaperWritersShareTheSameLimit() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primary = display(id: 1, width: 4, height: 2)
        let external = display(id: 2, width: 2, height: 2)
        let first = DesktopWallpaperRequest(display: primary, asset: try writeFixture(in: folder))
        let second = DesktopWallpaperRequest(display: external, asset: try writeFixture(in: folder, filename: "other.png"))
        let workspace = TestWallpaperWorkspace(displays: [primary, external])
        let calibration = DesktopWallpaperController(directory: folder.appending(path: "calibration"), workspace: workspace)
        try #require(await calibration.apply([first]) == DesktopWallpaperResult(applied: 1))
        let frame = try #require(workspace.currentImage(for: primary.id))
        let limit = try Data(contentsOf: frame).count

        let frames = folder.appending(path: "wallpapers")
        let firstWriter = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: limit)
        let secondWriter = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: limit)
        async let firstResult = firstWriter.apply([first])
        async let secondResult = secondWriter.apply([second])
        let results = await [firstResult, secondResult]
        #expect(results.map(\.applied).reduce(0, +) == 1)
        #expect(results.flatMap(\.failures).map(\.issue) == [.storageLimitReached])
        let entries = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
        let stored = entries.filter { $0.pathExtension == "jpg" }
        #expect(stored.count == 1)
        #expect(try stored.map { try Data(contentsOf: $0).count }.reduce(0, +) <= limit)
    }

    @Test func aCopiedSourceReusesBothPreparedSizesWithoutGrowingTheStore() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = folder.appending(path: "wallpapers")
        let screens = [display(id: 1, width: 4, height: 2), display(id: 2, width: 2, height: 2)]
        let workspace = TestWallpaperWorkspace(displays: screens)
        let first = try writeFixture(in: folder)
        let copy = try copyFixture(first, to: folder.appending(path: "copied.png"))
        let firstRequests = screens.map { DesktopWallpaperRequest(display: $0, asset: first) }
        let copiedRequests = screens.map { DesktopWallpaperRequest(display: $0, asset: copy) }
        let original = DesktopWallpaperController(directory: frames, workspace: workspace)
        try #require(await original.apply(firstRequests) == DesktopWallpaperResult(applied: 2))
        let originalURLs = workspace.current
        let originalFiles = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jpg" }
        let bytesBefore = try originalFiles.map { try Data(contentsOf: $0).count }.reduce(0, +)

        let restarted = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: bytesBefore)
        for _ in 0..<3 {
            #expect(await restarted.apply(copiedRequests) == DesktopWallpaperResult(unchanged: 2))
        }
        let files = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jpg" }
        #expect(files.count == 2)
        #expect(try files.map { try Data(contentsOf: $0).count }.reduce(0, +) == bytesBefore)
        #expect(workspace.current == originalURLs)
        #expect(workspace.writes == [1, 2])
    }

    @Test func concurrentIdenticalFramesConsumeOneSlotEvenAtTheLimit() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primary = display(id: 1, width: 4, height: 2)
        let external = display(id: 2, width: 4, height: 2)
        let asset = try writeFixture(in: folder)
        let copy = try copyFixture(asset, to: folder.appending(path: "copied.png"))
        let first = DesktopWallpaperRequest(display: primary, asset: asset)
        let second = DesktopWallpaperRequest(display: external, asset: copy)
        let workspace = TestWallpaperWorkspace(displays: [primary, external])
        let calibration = DesktopWallpaperController(directory: folder.appending(path: "calibration"), workspace: workspace)
        try #require(await calibration.apply([first]) == DesktopWallpaperResult(applied: 1))
        let calibratedFrame = try #require(workspace.currentImage(for: primary.id))
        let limit = try Data(contentsOf: calibratedFrame).count

        let frames = folder.appending(path: "wallpapers")
        let firstWriter = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: limit)
        let secondWriter = DesktopWallpaperController(directory: frames, workspace: workspace, storageLimit: limit)
        async let firstResult = firstWriter.apply([first])
        async let secondResult = secondWriter.apply([second])
        let results = await [firstResult, secondResult]
        #expect(results == [DesktopWallpaperResult(applied: 1), DesktopWallpaperResult(applied: 1)])
        #expect(workspace.currentImage(for: primary.id)?.resolvingSymlinksInPath()
                == workspace.currentImage(for: external.id)?.resolvingSymlinksInPath())
        let entries = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
        #expect(entries.filter { $0.pathExtension == "jpg" }.count == 1)
    }

    @Test func inaccessibleSavedFrameIsNotReplaced() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screen = display(id: 1, width: 4, height: 2)
        let asset = try writeFixture(in: folder)
        let workspace = TestWallpaperWorkspace(displays: [screen])
        let controller = DesktopWallpaperController(directory: folder.appending(path: "wallpapers"), workspace: workspace)
        let request = DesktopWallpaperRequest(display: screen, asset: asset)
        try #require(await controller.apply([request]) == DesktopWallpaperResult(applied: 1))
        let frame = try #require(workspace.currentImage(for: screen.id))
        let fileManager = FileManager.default
        let originalAttributes = try fileManager.attributesOfItem(atPath: frame.path)
        let fileNumber = originalAttributes[.systemFileNumber] as? NSNumber
        try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: frame.path)
        guard !fileManager.isReadableFile(atPath: frame.path) else { return }

        let result = await controller.apply([request])
        #expect(result.failures.map(\.issue) == [.storageUnavailable])
        let currentAttributes = try fileManager.attributesOfItem(atPath: frame.path)
        #expect(currentAttributes[.systemFileNumber] as? NSNumber == fileNumber)
    }

    @Test func aDisconnectedDisplayAndBrokenSourceDoNotStopOtherScreens() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = try writeFixture(in: folder)
        let broken = WallpaperAsset(url: folder.appending(path: "gone.png"), title: "Missing", series: "Test",
                                    source: .folder, kind: .photo, width: 6, height: 2, weather: nil, phase: nil)
        let internalDisplay = display(id: 1, width: 2, height: 2)
        let externalDisplay = display(id: 2, width: 4, height: 2)
        let disconnected = display(id: 3, width: 4, height: 2)
        let workspace = TestWallpaperWorkspace(displays: [internalDisplay, externalDisplay])
        let controller = DesktopWallpaperController(directory: folder.appending(path: "wallpapers"), workspace: workspace)

        let result = await controller.apply([DesktopWallpaperRequest(display: disconnected, asset: asset),
                                             DesktopWallpaperRequest(display: externalDisplay, asset: broken),
                                             DesktopWallpaperRequest(display: internalDisplay, asset: asset)])
        #expect(result.applied == 1)
        #expect(result.failures.map(\.issue) == [.displayChanged, .sourceUnavailable])
        #expect(workspace.writes == [1])
    }

    @Test func cancellationStopsOutstandingScreenWrites() async throws {
        let folder = makeTemporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = try writeFixture(in: folder)
        let first = display(id: 1, width: 2, height: 2)
        let second = display(id: 2, width: 4, height: 2)
        let workspace = TestWallpaperWorkspace(displays: [first, second])
        let controller = DesktopWallpaperController(directory: folder.appending(path: "wallpapers"), workspace: workspace)
        workspace.onWrite = { [weak controller] in controller?.cancelPending() }

        let result = await controller.apply([DesktopWallpaperRequest(display: first, asset: asset),
                                             DesktopWallpaperRequest(display: second, asset: asset)])
        #expect(result == DesktopWallpaperResult(applied: 1, wasCancelled: true))
        #expect(workspace.writes == [1])
    }

    private func makeTemporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func display(id: CGDirectDisplayID, width: Int, height: Int) -> DesktopDisplay {
        DesktopDisplay(id: id, stableID: "test-\(id)", name: "Display \(id)", isBuiltIn: id == 1,
                       geometry: PreviewDisplay(canvasWidth: width, canvasHeight: height, nativeWidth: nil, nativeHeight: nil))
    }

    private func writeFixture(in folder: URL, filename: String = "test-stripes.png") throws -> WallpaperAsset {
        let url = folder.appending(path: filename)
        let image = try stripedImage()
        let encoder = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, image, nil)
        try #require(CGImageDestinationFinalize(encoder))
        return WallpaperAsset(url: url, title: "Test stripes", series: "Test", source: .folder, kind: .photo,
                              width: image.width, height: image.height, weather: nil, phase: nil)
    }

    private func copyFixture(_ asset: WallpaperAsset, to url: URL) throws -> WallpaperAsset {
        try FileManager.default.copyItem(at: asset.url, to: url)
        return WallpaperAsset(url: url, title: asset.title, series: asset.series, source: asset.source, kind: asset.kind,
                              width: asset.width, height: asset.height, weather: asset.weather, phase: asset.phase)
    }

    private func stripedImage(space: CFString = CGColorSpace.sRGB) throws -> CGImage {
        let red: [UInt8] = [255, 0, 0, 255]
        let green: [UInt8] = [0, 255, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let row = red + red + green + green + blue + blue
        let provider = try #require(CGDataProvider(data: Data(row + row) as CFData))
        let colorSpace = try #require(CGColorSpace(name: space))
        return try #require(CGImage(width: 6, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: row.count, space: colorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}

@MainActor
private final class TestWallpaperWorkspace: DesktopWallpaperWorkspace {
    let displays: [DesktopDisplay]
    var current: [CGDirectDisplayID: URL] = [:]
    var writes: [CGDirectDisplayID] = []
    var onWrite: (() -> Void)?
    var ignoreWrites = false

    init(displays: [DesktopDisplay]) {
        self.displays = displays
    }

    func display(id: CGDirectDisplayID) -> DesktopDisplay? { displays.first { $0.id == id } }

    func currentImage(for id: CGDirectDisplayID) -> URL? { current[id] }

    func setImage(_ image: URL, for id: CGDirectDisplayID) throws {
        if !ignoreWrites { current[id] = image }
        writes.append(id)
        onWrite?()
    }
}
