[![Русский](https://img.shields.io/badge/%D0%A0%D0%A3%D0%A1%D0%A1%D0%9A%D0%98%D0%99-181717?style=for-the-badge)](README.ru.md)

# Nebofon

Nebofon is a macOS menu bar app that chooses landscape wallpapers based on local weather and daylight at a location you select. It keeps the current picture while the conditions stay the same. You can apply wallpapers automatically on a specific display or on all connected displays.

## Get started

1. On a Mac with Apple silicon and macOS 15 or later, download [Nebofon for macOS](https://github.com/vkupyansky/nebofon/releases/latest/download/Nebofon-macOS-arm64.zip).
2. Unzip the app, move it to Applications and open it. If macOS blocks the app, use System Settings → Privacy & Security → Open Anyway.
3. Open the sun-and-cloud icon in the menu bar, select a location, and preview the image. Turn on automatic wallpapers in Settings if you want the app to change your desktop.

Choose a folder in Sources to add your own JPEG, HEIC/HEIF or PNG photos and MOV, MP4 or M4V videos. The preview can play local videos. Desktop wallpaper uses a still image cropped proportionally to the display.

## Weather and privacy

Online mode sends the selected coordinates to [Open-Meteo](https://open-meteo.com/). Offline mode uses recent cached weather when available and calculates daylight locally. The map uses Apple Maps.

## Build from source

Install the Apple Command Line Tools with Swift 6, then run these commands from the repository root.

```sh
bash build-app.sh
bash scripts/check-mac.sh
```

The build prints the path to the ZIP. The check runs the tests and verifies the packaged app.

## Photo credits

The [photo catalog](CatalogPhotos/credits.json) lists the credits, original publications and terms for the bundled photos. Import sample credit. Image courtesy of the Earth Science and Remote Sensing Unit, NASA Johnson Space Center. [ISS030-E-110900](https://eol.jsc.nasa.gov/Collections/EarthObservatory/articles/AuroraandManicouaganCrater.htm) · [Usage terms](https://eol.jsc.nasa.gov/FAQ/default.htm)
