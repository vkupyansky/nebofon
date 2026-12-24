import Testing
@testable import WeatherWallpapers

struct DisplayTests {
    @Test func acceptsFourKForScaledRetinaPanelAndRejectsUpscaling() {
        let screen = PreviewDisplay(canvasWidth: 3600, canvasHeight: 2338, nativeWidth: 3024, nativeHeight: 1964)
        #expect(screen.canFill(sourceWidth: 3840, sourceHeight: 2160))
        #expect(screen.canFill(sourceWidth: 3024, sourceHeight: 1964))
        #expect(!screen.canFill(sourceWidth: 2160, sourceHeight: 3840))
        #expect(!screen.canFill(sourceWidth: 4000, sourceHeight: 1800))
        #expect(!screen.canFill(sourceWidth: 214, sourceHeight: 130))
    }
}
