import AppKit
import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var controller: CaptureController

    var body: some View {
        NavigationSplitView {
            SidebarControlsView()
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            VStack(spacing: 0) {
                TopToolBarView()
                Divider()
                PreviewStageView()
                Divider()
                SessionTrayView()
            }
        }
        .frame(minWidth: 1120, minHeight: 760)
    }
}

private struct SidebarControlsView: View {
    @EnvironmentObject private var controller: CaptureController

    var body: some View {
        Form {
            Section("Device") {
                Picker("Camera", selection: Binding(
                    get: { controller.selectedDeviceID ?? "" },
                    set: { controller.selectDevice(id: $0.isEmpty ? nil : $0) }
                )) {
                    Text("No Camera").tag("")
                    ForEach(controller.devices) { device in
                        Text(device.displayName).tag(device.id)
                    }
                }
                .disabled(controller.isRecording)

                Button {
                    controller.refreshDevices()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(controller.isRecording)
            }

            Section("Capture") {
                Button {
                    controller.captureSnapshot()
                } label: {
                    Label("Capture Snapshot", systemImage: "camera")
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!controller.isRunning)

                Button {
                    controller.toggleRecording()
                } label: {
                    Label(
                        controller.isRecording ? "Stop Recording" : "Record MOV",
                        systemImage: controller.isRecording ? "stop.circle.fill" : "record.circle"
                    )
                }
                .tint(controller.isRecording ? .red : .accentColor)
                .disabled(!controller.isRunning)

                Toggle(isOn: Binding(
                    get: { controller.recordAudio },
                    set: { controller.setRecordAudio($0) }
                )) {
                    Label("Record Audio", systemImage: controller.recordAudio ? "mic.fill" : "mic")
                }
                .toggleStyle(.checkbox)
                .disabled(controller.isRecording)

                Picker("Audio Source", selection: Binding(
                    get: { controller.selectedAudioDeviceID ?? "" },
                    set: { controller.selectAudioDevice(id: $0.isEmpty ? nil : $0) }
                )) {
                    Text("Default Microphone").tag("")
                    ForEach(controller.audioDevices) { device in
                        Text(device.displayName).tag(device.id)
                    }
                }
                .disabled(controller.isRecording || !controller.recordAudio)

                if controller.recordAudio {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(
                            controller.audioCaptureActive ? "Audio ready" : "Waiting for microphone access",
                            systemImage: controller.audioCaptureActive ? "checkmark.circle" : "mic.badge.xmark"
                        )
                        .foregroundColor(controller.audioCaptureActive ? .secondary : .orange)

                        ProgressView(value: controller.audioLevel, total: 1)
                            .disabled(!controller.audioCaptureActive)

                        Text(Self.audioLevelText(controller.audioLevelDecibels))
                            .foregroundColor(.secondary)
                    }
                    .font(.caption)
                }

                if controller.isRecording {
                    Text(Self.recordingTime(controller.recordingElapsed))
                        .font(.system(.title3, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            Section("Resolution") {
                Picker("Format", selection: Binding(
                    get: { controller.selectedFormatID ?? "" },
                    set: { controller.selectFormat(id: $0.isEmpty ? nil : $0) }
                )) {
                    Text("Automatic").tag("")
                    ForEach(controller.formats) { format in
                        Text(format.label).tag(format.id)
                    }
                }
                .disabled(controller.isRecording)
            }

            Section("Device Controls") {
                Toggle("Auto Exposure", isOn: Binding(
                    get: { controller.hardwareAutoExposure },
                    set: { controller.setAutoExposure($0) }
                ))
                .disabled(!controller.autoExposureAvailable)

                Toggle("Auto White Balance", isOn: Binding(
                    get: { controller.hardwareAutoWhiteBalance },
                    set: { controller.setAutoWhiteBalance($0) }
                ))
                .disabled(!controller.autoWhiteBalanceAvailable)

                if !controller.autoExposureAvailable && !controller.autoWhiteBalanceAvailable {
                    Text("Selected camera does not expose automatic exposure or white balance controls.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Color") {
                AdjustmentSlider("Brightness", value: $controller.adjustments.brightness, range: -1...1)
                AdjustmentSlider("Contrast", value: $controller.adjustments.contrast, range: 0...4)
                AdjustmentSlider("Saturation", value: $controller.adjustments.saturation, range: 0...4)
                AdjustmentSlider("Hue", value: $controller.adjustments.hue, range: -3.14159...3.14159)
                AdjustmentSlider("Gamma", value: $controller.adjustments.gamma, range: 0.25...3)
                AdjustmentSlider("Sharpness", value: $controller.adjustments.sharpness, range: 0...2)

                Button {
                    controller.resetAdjustments()
                } label: {
                    Label("Reset Defaults", systemImage: "arrow.counterclockwise")
                }
            }

            Section("Status") {
                Text(controller.statusMessage)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private static func audioLevelText(_ decibels: Double?) -> String {
        guard let decibels else { return "Input level: waiting for samples" }
        return "Input level: \(Int(decibels.rounded())) dB"
    }

    private static func recordingTime(_ elapsed: TimeInterval) -> String {
        let totalSeconds = Int(elapsed.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

private struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) {
        self.title = title
        _value = value
        self.range = range
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value, format: .number.precision(.fractionLength(2)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range)
        }
    }
}

private struct TopToolBarView: View {
    @EnvironmentObject private var controller: CaptureController

    var body: some View {
        HStack(spacing: 12) {
            Picker("Tool", selection: $controller.selectedAnnotationTool) {
                ForEach(AnnotationTool.allCases) { tool in
                    Text(tool.label).tag(tool)
                }
            }
            .pickerStyle(.menu)
            .frame(minWidth: 160, idealWidth: 160, maxWidth: 160, alignment: .leading)
            .layoutPriority(2)

            if controller.selectedAnnotationTool == .polygon || controller.selectedAnnotationIsPolygon {
                Stepper("Corners: \(controller.polygonCornerCount)", value: $controller.polygonCornerCount, in: 3...12)
                    .frame(width: 150)
            }

            if controller.selectedAnnotationHasEditableText {
                ColorPicker("Text Color", selection: Binding(
                    get: { controller.selectedAnnotationTextColor.toolbarColor },
                    set: { controller.setSelectedAnnotationTextColor(AnnotationColor(toolbarColor: $0)) }
                ))
                .labelsHidden()
                .help("Text Color")

                Stepper(
                    "Font: \(Int(controller.selectedAnnotationTextFontSize.rounded())) pt",
                    value: Binding(
                        get: { controller.selectedAnnotationTextFontSize },
                        set: { controller.setSelectedAnnotationTextFontSize($0) }
                    ),
                    in: 10...72,
                    step: 1
                )
                .frame(width: 130)
                .layoutPriority(2)
            }

            Spacer(minLength: 0)

            Button {
                controller.clearAnnotations()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .disabled(controller.annotations.isEmpty)

            Button(role: .destructive) {
                controller.deleteSelectedAnnotation()
            } label: {
                Label("Delete Shape", systemImage: "trash.circle")
            }
            .disabled(controller.selectedAnnotationID == nil)

            Picker("Zoom", selection: $controller.zoomMode) {
                ForEach(ZoomMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)

            Slider(value: $controller.zoomScale, in: 1...8) {
                Text("Zoom")
            }
            .disabled(controller.zoomMode != .custom)
            .frame(minWidth: 72, idealWidth: 180, maxWidth: 180)
            .layoutPriority(-1)

            Button {
                NSApplication.shared.keyWindow?.toggleFullScreen(nil)
            } label: {
                Label("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Spacer()

            if controller.isRecording {
                Label("Recording", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SessionTrayView: View {
    @EnvironmentObject private var controller: CaptureController

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Session")
                    .font(.headline)
                Spacer()
                Button {
                    controller.revealSelectedCapture()
                } label: {
                    Label("Reveal", systemImage: "magnifyingglass")
                }
                .disabled(controller.selectedCaptureID == nil)

                Button {
                    controller.openSelectedCapture()
                } label: {
                    Label("Open", systemImage: "arrow.up.right.square")
                }
                .disabled(controller.selectedCaptureID == nil)

                Button {
                    controller.exportSelectedCaptures()
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(controller.captures.isEmpty)

                Button(role: .destructive) {
                    controller.deleteSelectedCapture()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(controller.selectedCaptureID == nil)

                Button(role: .destructive) {
                    controller.deleteAllCaptures()
                } label: {
                    Label("Delete All", systemImage: "trash.slash")
                }
                .disabled(controller.captures.isEmpty)
            }

            if controller.captures.isEmpty {
                ContentUnavailableView("No Session Media", systemImage: "photo.on.rectangle")
                    .frame(height: 96)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(controller.captures) { capture in
                            CaptureThumbnailView(
                                capture: capture,
                                isSelected: capture.id == controller.selectedCaptureID
                            )
                            .highPriorityGesture(
                                TapGesture(count: 2)
                                    .onEnded {
                                        controller.selectedCaptureID = capture.id
                                        controller.openCapture(capture)
                                    }
                            )
                            .onTapGesture {
                                controller.selectedCaptureID = capture.id
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 118)
            }
        }
        .padding(10)
    }
}

private struct CaptureThumbnailView: View {
    let capture: SessionCapture
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if capture.kind == .snapshot, let image = NSImage(contentsOf: capture.imageURL) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else if capture.kind == .recording {
                    ZStack {
                        Color.black.opacity(0.08)
                        Image(systemName: "video.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 126, height: 78)
            .clipped()
            .background(Color.black.opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 3 : 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(capture.imageURL.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
            Text(capture.kind == .recording ? "MOV - \(capture.resolution)" : capture.resolution)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: 132)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var controller: CaptureController

    var body: some View {
        Form {
            Section("Snapshots") {
                Picker("Default Image Type", selection: $controller.snapshotFormat) {
                    ForEach(SnapshotFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Storage") {
                Text("Default sessions are stored in ~/Pictures/Microscope Sessions/YYYY-MM-DD.")
            }

            Section("Distribution") {
                Text("App Store builds should use the app sandbox, camera entitlement, and a Developer Team signing identity.")
            }
        }
        .padding()
        .frame(width: 460)
    }
}

private extension AnnotationColor {
    var toolbarColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    init(toolbarColor color: Color) {
        let resolved = NSColor(color).usingColorSpace(.deviceRGB) ?? .systemYellow
        self.init(
            red: Double(resolved.redComponent),
            green: Double(resolved.greenComponent),
            blue: Double(resolved.blueComponent),
            alpha: Double(resolved.alphaComponent)
        )
    }
}
