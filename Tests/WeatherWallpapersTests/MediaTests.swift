import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WeatherWallpapers

struct MediaTests {
    @Test func bundledWeatherPhotosDecodeAtDesktopSizeAndCarryCredits() async {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let photos = await WallpaperCatalog.bundledPhotos(in: root.appending(path: "CatalogPhotos"))
        #expect(Set(photos.compactMap(\.weather)).isSuperset(of: [.rain, .snow, .storm]))
        let display = PreviewDisplay(canvasWidth: 3600, canvasHeight: 2338, nativeWidth: 3024, nativeHeight: 1964)
        for photo in photos {
            #expect(photo.photoCredit?.sourceURL.scheme == "https")
            #expect(photo.photoCredit?.licenseURL?.scheme == "https")
            #expect(display.canFill(sourceWidth: photo.width, sourceHeight: photo.height))
            let image = await TransitioningWallpaperPreview.previewImage(for: photo)
            #expect(image?.width == photo.width && image?.height == photo.height)
        }
    }

    @Test func missingWeatherChoosesOnlyByLight() {
        let day = asset("fog-day", weather: .fog, phase: .day)
        let dawn = asset("dawn", weather: nil, phase: .dawn)
        #expect(WallpaperCatalog.select(from: [dawn, day], weather: .unknown, phase: .day) == day)
    }

    @Test func interruptedJPEGDoesNotReplaceAWorkingFrame() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let original = root.appending(path: "Пример ночной съёмки/Северное сияние с МКС__night.jpg")
        let bytes = try Data(contentsOf: original)
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let truncated = dir.appending(path: "Кадр__night.jpg")
        try bytes.prefix(50_000).write(to: truncated)
        let candidates = try await WallpaperCatalog.importFolder(dir)
        let candidate = try #require(candidates.first)
        #expect(await TransitioningWallpaperPreview.previewImage(for: candidate) == nil)
    }

    @Test func jpegWithTrailingPaddingStillDecodes() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let original = root.appending(path: "Пример ночной съёмки/Северное сияние с МКС__night.jpg")
        var bytes = try Data(contentsOf: original)
        bytes.append(contentsOf: repeatElement(0, count: 65))
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try bytes.write(to: dir.appending(path: "Кадр.jpg"))
        let candidates = try await WallpaperCatalog.importFolder(dir)
        let asset = try #require(candidates.first)
        let image = await TransitioningWallpaperPreview.previewImage(for: asset)
        #expect(image?.width == 4256 && image?.height == 2832)
    }

    @Test func rotatedHEICKeepsOrientedDimensionsAndProfile() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let original = root.appending(path: "Пример ночной съёмки/Северное сияние с МКС__night.jpg")
        let source = try #require(CGImageSourceCreateWithURL(original as CFURL, nil))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ] as CFDictionary
        let photo = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options))
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(
            data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(photo, in: CGRect(x: 0, y: 0, width: photo.width, height: photo.height))
        let displayP3Photo = try #require(context.makeImage())
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Кадр.heic")
        let encoder = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, displayP3Photo, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(encoder))

        let frames = try await WallpaperCatalog.importFolder(directory)
        let asset = try #require(frames.first)
        #expect(asset.width == photo.height)
        #expect(asset.height == photo.width)
        let full = try #require(await TransitioningWallpaperPreview.previewImage(for: asset))
        #expect(full.width == asset.width)
        #expect(full.height == asset.height)
        #expect(full.colorSpace?.isWideGamutRGB == true)
        let preview = try #require(await TransitioningWallpaperPreview.decodeImage(for: asset, maximumSide: 320))
        #expect(preview.width < preview.height)
        #expect(preview.height == 320)
        #expect(preview.colorSpace?.isWideGamutRGB == true)
    }

    @Test func heicDecodesThePrimaryImageEvenWhenItIsNotFirst() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let original = root.appending(path: "Пример ночной съёмки/Северное сияние с МКС__night.jpg")
        let source = try #require(CGImageSourceCreateWithURL(original as CFURL, nil))
        let encoded = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(encoded, UTType.heic.identifier as CFString, 2, nil))
        for side in [160, 240] {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: side
            ] as CFDictionary
            let photo = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options))
            CGImageDestinationAddImage(encoder, photo, nil)
        }
        try #require(CGImageDestinationFinalize(encoder))

        var bytes = encoded as Data
        let item = try #require(bytes.range(of: Data("pitm".utf8)))
        let itemID = item.upperBound + 4
        // Version 0 of the HEIF PrimaryItemBox stores its 16-bit item ID after four version/flags bytes.
        try #require(itemID + 1 < bytes.endIndex && bytes[item.upperBound] == 0)
        try #require(bytes[itemID] == 0 && bytes[itemID + 1] == 1)
        bytes[itemID + 1] = 2
        let heic = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        try #require(CGImageSourceGetPrimaryImageIndex(heic) == 1)

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try bytes.write(to: directory.appending(path: "Кадры.heic"))
        let frames = try await WallpaperCatalog.importFolder(directory)
        let asset = try #require(frames.first)
        #expect(asset.width == 240)
        let image = try #require(await TransitioningWallpaperPreview.previewImage(for: asset))
        #expect(image.width == asset.width && image.height == asset.height)
        let preview = try #require(await TransitioningWallpaperPreview.decodeImage(for: asset, maximumSide: 120))
        #expect(preview.width == 120 && preview.height == 80)
    }

    @Test func selectionUsesBothWeatherAndLight() {
        let clear = asset("clear", weather: .clear, phase: .day)
        let fog = asset("fog", weather: .fog, phase: .day)
        let cloudy = asset("cloudy", weather: .cloudy, phase: .day)
        let night = asset("night", weather: nil, phase: .night)
        let candidates = [clear, fog, cloudy, night]

        #expect(WallpaperCatalog.select(from: candidates, weather: .clear, phase: .day) == clear)
        #expect(WallpaperCatalog.select(from: candidates, weather: .fog, phase: .day) == fog)
        #expect(WallpaperCatalog.select(from: candidates, weather: .rain, phase: .day) == cloudy)
        #expect(WallpaperCatalog.select(from: candidates, weather: .fog, phase: .night) == night)
    }

    @Test func overcastWinterTwilightPrefersARealSnowyFrameOverClearSunset() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let photos = await WallpaperCatalog.bundledPhotos(in: root.appending(path: "CatalogPhotos"))
        let winter = try #require(photos.first(where: { $0.snowCovered && $0.weather == .cloudy && $0.phase == .dusk }))
        let clear = asset("clear-sunset", weather: .clear, phase: .dusk, source: .apple)
        let clearNight = asset("clear-night", weather: .clear, phase: .night)
        let cloudyDay = asset("cloudy-day", weather: .cloudy, phase: .day, source: .apple)
        let options = photos + [clear, cloudyDay, clearNight]
        let winterMatches = WallpaperCatalog.bestMatches(from: options, weather: .cloudy, phase: .dusk, snowCover: true)
        #expect(Set(winterMatches.map(\.url.lastPathComponent)) == ["lamar-valley-winter-dusk.jpg", "grand-teton-winter-dusk.jpg"])
        let coldDusk = try #require(WallpaperCatalog.select(from: options, weather: .cloudy, phase: .dusk, snowCover: true))
        #expect(coldDusk.phase == .dusk && coldDusk.weather == .cloudy && coldDusk.snowCovered)
        #expect(WallpaperCatalog.select(from: options, weather: .cloudy, phase: .dusk, snowCover: false) == cloudyDay)
        let coldNight = try #require(WallpaperCatalog.select(from: options, weather: .cloudy, phase: .night, snowCover: true))
        let mildNight = try #require(WallpaperCatalog.select(from: options, weather: .cloudy, phase: .night, snowCover: false))
        #expect(coldNight.phase == .night && coldNight.weather == .cloudy && coldNight.snowCovered)
        #expect(mildNight.phase == .night && mildNight.weather == .cloudy && !mildNight.snowCovered)
        #expect(WallpaperCatalog.select(from: [clearNight, cloudyDay], weather: .clear, phase: .day) == cloudyDay)
        let full = try #require(await TransitioningWallpaperPreview.previewImage(for: winter))
        #expect(full.width == 3840 && full.height == 2560)
    }

    @Test func nightCatalogKeepsClearOptionsWithAndWithoutSnow() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let photos = await WallpaperCatalog.bundledPhotos(in: root.appending(path: "CatalogPhotos"))
        for snow in [true, false] {
            let matches = WallpaperCatalog.bestMatches(from: photos, weather: .clear, phase: .night, snowCover: snow)
            #expect(matches.count >= (snow ? 1 : 2))
            #expect(!matches.contains { $0.url.lastPathComponent == "selawik-moon-night-2.jpg" })
            #expect(!matches.contains { $0.url.lastPathComponent == "monument-valley-winter-night.jpg" })
            #expect(Set(matches.map(\.preferenceID)).count == matches.count)
            #expect(matches.allSatisfy { $0.weather == .clear && $0.phase == .night && $0.snowCovered == snow })
        }
    }

    @Test func stockTakesPriorityInAnEqualMatchAndFolderCanFillStockGaps() {
        let stock = asset("stock", weather: .cloudy, phase: .day)
        let localCloudy = asset("local-cloudy", weather: .cloudy, phase: .day, source: .folder)
        let localRain = asset("local-rain", weather: .rain, phase: .day, source: .folder)

        #expect(WallpaperCatalog.select(from: [localCloudy, stock], weather: .cloudy, phase: .day) == stock)
        #expect(WallpaperCatalog.select(from: [stock, localRain], weather: .rain, phase: .day) == localRain)
    }

    @Test func folderScanReadsRecursiveTagsAndOnlyUsableLocalMedia() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let nested = base.appending(path: "Карелия/СНЕГ")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let photo = nested.appending(path: "Берег__NIGHT.PNG")
        try makeTinyImage(at: photo)
        try fm.createSymbolicLink(at: base.appending(path: "linked.png"), withDestinationURL: photo)
        try Data("damaged".utf8).write(to: base.appending(path: "broken__clear__day.jpg"))
        try Data("damaged".utf8).write(to: base.appending(path: "broken.mp4"))
        try Data("unsupported".utf8).write(to: base.appending(path: "ignored.md"))

        let files = try await WallpaperCatalog.importFolder(base)
        #expect(files.count == 1)
        let imported = try #require(files.first)
        #expect(imported.title == "Берег")
        #expect(imported.series == "Карелия")
        #expect(imported.weather == .snow)
        #expect(imported.phase == .night)
        #expect(imported.source == .folder)
        #expect(imported.kind == .photo)
        #expect(imported.width == 4 && imported.height == 3)
    }

    @Test func missingFolderReportsAnError() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        await #expect(throws: CocoaError.self) {
            try await WallpaperCatalog.importFolder(missing)
        }
    }

    private func makeTinyImage(at url: URL) throws {
        let context = try #require(CGContext(
            data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }

    private func asset(
        _ name: String, weather: WeatherCondition?, phase: LightPhase?,
        source: WallpaperSource = .apple
    ) -> WallpaperAsset {
        WallpaperAsset(
            url: URL(filePath: "/\(name).jpg"), title: name, series: "Fixture",
            source: source, kind: .photo, width: 1920, height: 1080,
            weather: weather, phase: phase
        )
    }
}
