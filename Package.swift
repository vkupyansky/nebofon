// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WeatherWallpapers",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "WeatherWallpapers", targets: ["WeatherWallpapers"])],
    targets: [
        .executableTarget(name: "WeatherWallpapers"),
        .testTarget(name: "WeatherWallpapersTests", dependencies: ["WeatherWallpapers"])
    ]
)
