import CoreGraphics
import Foundation
import Testing
@testable import WeatherWallpapers

@Test func previewDecodeKeepsRetinaCoverageWithoutFullSourceDimensions() async throws {
    let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let photos = await WallpaperCatalog.bundledPhotos(in: project.appending(path: "CatalogPhotos", directoryHint: .isDirectory))
    let photo = try #require(photos.first { $0.weather == .rain })
    let raster = PreviewRaster(asset: photo, size: CGSize(width: 800, height: 450), scale: 2)
    let image = try #require(await TransitioningWallpaperPreview.decodeImage(for: photo, maximumSide: raster.maximumSide))

    #expect(image.width >= 1600 && image.height >= 900)
    #expect(image.width < photo.width && image.height < photo.height)
    #expect(max(image.width, image.height) <= raster.maximumSide)
}
