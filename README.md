# Pandora USB Microscope

Pandora USB Microscope is a native macOS app for USB microscopes and other standard video capture devices. It focuses on the everyday inspection workflow: live preview, quick snapshots, annotated captures, and short videos with optional narration.

The app is built as an Xcode project using Swift, SwiftUI, AppKit, and AVFoundation. It uses native macOS controls and is configured for App Store-style sandboxing.

## Features

- Live preview from USB microscopes, built-in cameras, Continuity Camera, and other AVFoundation video devices.
- Camera picker and resolution picker with persisted selections.
- Snapshot capture as PNG, JPEG, or TIFF, with the default image type set in Settings.
- Video recording to MOV with the same color adjustments and annotations visible in the preview.
- Optional microphone recording for narrated microscope videos.
- Audio source picker and live input level meter.
- Line, arrow, rectangle, ellipse, polygon, text, and freehand annotations.
- Select drawn annotations to move them, drag handles to reshape them, edit label text inline, change label font size and color, or delete the selected shape.
- Clear button for removing all current annotations.
- Hardware auto-exposure and auto-white-balance controls when the selected device exposes them.
- Image adjustments for brightness, contrast, saturation, hue, gamma, sharpness, and monochrome viewing.
- Session tray showing the current day snapshots and recordings.
- Open, export, and delete actions for saved session items.
- Double-click a saved item to open it with the system default image or video app.

## Storage

Captures are stored by date under:

```text
~/Pictures/Microscope Sessions/YYYY-MM-DD/
```

In a sandboxed build, macOS may map that path into the app container while still presenting the user-facing Pictures location through the standard system APIs.

Snapshots include a JSON sidecar with device, resolution, format, and timestamp metadata. Video recordings are saved as MOV files.

## Settings

Use `Pandora USB Microscope > Settings` to choose the default snapshot image type used for new captures.

## Privacy

The app asks for camera access before previewing a microscope or camera. Microphone access is requested only when the user enables `Record Audio`.

The project declares:

- `NSCameraUsageDescription`
- `NSMicrophoneUsageDescription`
- `com.apple.security.device.camera`
- `com.apple.security.device.audio-input`
- `com.apple.security.assets.pictures.read-write`
- user-selected file read/write entitlements for export flows

## Requirements

- macOS 14.0 or later
- Xcode with the macOS SDK
- A USB microscope or camera that appears as an AVFoundation capture device

## Build

Open `PandoraUSBMicroscope.xcodeproj` in Xcode and build the `PandoraUSBMicroscope` scheme.

Command-line Debug build:

```sh
xcodebuild \
  -project PandoraUSBMicroscope.xcodeproj \
  -scheme PandoraUSBMicroscope \
  -configuration Debug \
  -derivedDataPath /private/tmp/PandoraUSBMicroscopeDerivedData \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=YES \
  build
```

Command-line Release build with store validation:

```sh
xcodebuild \
  -project PandoraUSBMicroscope.xcodeproj \
  -scheme PandoraUSBMicroscope \
  -configuration Release \
  -derivedDataPath /private/tmp/PandoraUSBMicroscopeDerivedData \
  build
```

For App Store distribution, select a valid Apple Developer Team and distribution signing identity in Xcode before archiving.

## Project Layout

```text
PandoraUSBMicroscope.xcodeproj/  Xcode project
PandoraUSBMicroscope/            App source, assets, plist, and entitlements
Design/                          Source design assets
```

Important source files:

- `CaptureController.swift` owns AVFoundation device discovery, preview, snapshots, recordings, audio capture, and session actions.
- `MainWindowView.swift` defines the native SwiftUI control surface.
- `AnnotationCanvasView.swift` handles drawing and editing preview annotations.
- `SessionStore.swift` manages snapshot, sidecar, and recording file storage.
- `Models.swift` contains app models and user-facing enum labels.

## License

Pandora USB Microscope is released under the MIT License. See `LICENSE`.
