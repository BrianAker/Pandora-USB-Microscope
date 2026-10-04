import AppKit
import AudioToolbox
import AVFoundation
import CoreText
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

final class CaptureController: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published private(set) var devices: [CameraDevice] = []
    @Published private(set) var audioDevices: [AudioDevice] = []
    @Published private(set) var formats: [CameraFormat] = []
    @Published private(set) var selectedDeviceID: String?
    @Published private(set) var selectedAudioDeviceID: String?
    @Published private(set) var selectedFormatID: String?
    @Published private(set) var authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingElapsed: TimeInterval = 0
    @Published private(set) var statusMessage = "Looking for cameras..."
    @Published private(set) var hardwareAutoExposure = false
    @Published private(set) var hardwareAutoWhiteBalance = false
    @Published private(set) var autoExposureAvailable = false
    @Published private(set) var autoWhiteBalanceAvailable = false
    @Published private(set) var audioAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var recordAudio = false
    @Published private(set) var audioCaptureActive = false
    @Published private(set) var audioLevel: Double = 0
    @Published private(set) var audioLevelDecibels: Double?
    @Published private(set) var previewImage: CGImage?

    @Published var snapshotFormat: SnapshotFormat {
        didSet {
            defaults.set(snapshotFormat.rawValue, forKey: AppPreferenceKey.defaultSnapshotFormat)
        }
    }
    @Published var zoomMode: ZoomMode = .fit
    @Published var zoomScale = 1.0
    @Published var adjustments = ImageAdjustmentSettings.defaults {
        didSet { updateRenderState() }
    }
    @Published var selectedAnnotationTool: AnnotationTool = .line
    @Published var polygonCornerCount = 5
    @Published var selectedAnnotationID: CanvasAnnotation.ID? {
        didSet { syncPolygonCornerCountWithSelection() }
    }
    @Published var annotations: [CanvasAnnotation] = [] {
        didSet { updateRenderState() }
    }
    @Published var captures: [SessionCapture] = []
    @Published var selectedCaptureID: SessionCapture.ID?

    var selectedAnnotationIsPolygon: Bool {
        selectedAnnotation?.tool == .polygon
    }

    var selectedAnnotationHasEditableText: Bool {
        selectedAnnotation?.supportsEditableText == true
    }

    var selectedAnnotationText: String {
        selectedAnnotation?.effectiveText ?? ""
    }

    var selectedAnnotationTextFontSize: Double {
        selectedAnnotation?.effectiveTextFontSize ?? CanvasAnnotation.defaultTextFontSize
    }

    var selectedAnnotationTextColor: AnnotationColor {
        selectedAnnotation?.effectiveTextColor ?? .yellow
    }

    private let sessionQueue = DispatchQueue(label: "PandoraUSBMicroscope.capture-session")
    private let videoOutputQueue = DispatchQueue(label: "PandoraUSBMicroscope.video-output")
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let sessionStore: SessionStore
    private let defaults = UserDefaults.standard
#if DEBUG
    private let usesSnapshotTestMode: Bool
#endif
    private let pixelBufferLock = NSLock()
    private let renderStateLock = NSLock()
    private let previewFrameInterval: TimeInterval = 1.0 / 30.0

    private var currentDevice: AVCaptureDevice?
    private var latestPixelBuffer: CVPixelBuffer?
    private var latestAudioFormatDescription: CMFormatDescription?
    private var lastAudioLevelPublish = Date.distantPast
    private var lastPreviewFramePublish = Date.distantPast
    private var renderState = RenderState(adjustments: .defaults, annotations: [])
    private var processedRecording: ProcessedRecording?
    private var recordingStartDate: Date?
    private var recordingTimer: Timer?

    override init() {
        let processInfo = ProcessInfo.processInfo
        sessionStore = SessionStore(environment: processInfo.environment)
#if DEBUG
        usesSnapshotTestMode = Self.snapshotTestModeEnabled(
            arguments: processInfo.arguments,
            environment: processInfo.environment
        )
#endif
        snapshotFormat = Self.loadSnapshotFormatPreference()
        super.init()
        captures = sessionStore.loadCurrentSessionCaptures()
        selectedCaptureID = captures.first?.id

#if DEBUG
        if usesSnapshotTestMode {
            configureSnapshotTestMode()
            return
        }
#endif

        configureVideoOutput()
        configureAudioOutput()
        installDeviceObservers()
        refreshDevices()
        refreshAudioDevices()
        requestCameraAccessIfNeeded()
    }

    private static func loadSnapshotFormatPreference(defaults: UserDefaults = .standard) -> SnapshotFormat {
        guard let rawValue = defaults.string(forKey: AppPreferenceKey.defaultSnapshotFormat),
              let format = SnapshotFormat(rawValue: rawValue) else {
            return .png
        }

        return format
    }

#if DEBUG
    private static func snapshotTestModeEnabled(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--pandora-ui-test-snapshot") || environment["PANDORA_UI_TEST_SNAPSHOT_MODE"] == "1"
    }

    private func configureSnapshotTestMode() {
        let deviceID = "pandora-ui-test-camera"
        let formatID = "\(deviceID)-640x480"
        let testDevice = CameraDevice(
            id: deviceID,
            name: "Snapshot Test Camera",
            uniqueID: deviceID,
            modelID: "PandoraUITestCamera",
            manufacturer: "Pandora",
            deviceType: "Test Video",
            isConnected: true
        )
        let testFormat = CameraFormat(
            id: formatID,
            deviceID: deviceID,
            formatIndex: 0,
            width: 640,
            height: 480,
            minFrameRate: 30,
            maxFrameRate: 30
        )

        devices = [testDevice]
        formats = [testFormat]
        selectedDeviceID = deviceID
        selectedFormatID = formatID
        authorizationStatus = .authorized
        isRunning = true
        statusMessage = "Previewing Snapshot Test Camera."

        guard let pixelBuffer = Self.makeSnapshotTestPixelBuffer(width: 640, height: 480) else {
            statusMessage = "Could not create snapshot test frame."
            isRunning = false
            return
        }

        pixelBufferLock.lock()
        latestPixelBuffer = pixelBuffer
        pixelBufferLock.unlock()
        previewImage = makePreviewImage(from: pixelBuffer, adjustments: adjustments)
    }

    private static func makeSnapshotTestPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess,
              let pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pixels = baseAddress.assumingMemoryBound(to: UInt8.self)
        let safeWidth = max(width - 1, 1)
        let safeHeight = max(height - 1, 1)

        for y in 0..<height {
            let row = pixels.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let offset = x * 4
                row[offset] = UInt8((x * 255) / safeWidth)
                row[offset + 1] = UInt8((y * 255) / safeHeight)
                row[offset + 2] = 210
                row[offset + 3] = 255
            }
        }

        return pixelBuffer
    }
#endif

    deinit {
        NotificationCenter.default.removeObserver(self)
        recordingTimer?.invalidate()
    }

    func refreshDevices() {
        let avDevices = Self.discoverVideoDevices()
        let cameraDevices = avDevices.map(Self.cameraDevice)
        let preferredID = selectedDeviceID ?? defaults.string(forKey: "SelectedCameraUniqueID")
        let resolvedID = avDevices.first(where: { $0.uniqueID == preferredID })?.uniqueID ?? avDevices.first?.uniqueID

        DispatchQueue.main.async {
            self.devices = cameraDevices
            if self.selectedDeviceID != resolvedID {
                self.selectedDeviceID = resolvedID
            }

            if resolvedID == nil {
                self.formats = []
                self.selectedFormatID = nil
                self.autoExposureAvailable = false
                self.autoWhiteBalanceAvailable = false
                self.hardwareAutoExposure = false
                self.hardwareAutoWhiteBalance = false
                self.audioCaptureActive = false
                self.previewImage = nil
                self.statusMessage = "No video input devices found."
            } else if self.authorizationStatus == .authorized {
                self.configureSession(deviceID: resolvedID)
            }
        }
    }

    func refreshAudioDevices() {
        let avDevices = Self.discoverAudioDevices()
        let audioDevices = avDevices.map(Self.audioDevice)
        let preferredID = selectedAudioDeviceID ?? defaults.string(forKey: "SelectedAudioDeviceUniqueID")
        let preferredDevice = avDevices.first(where: { $0.uniqueID == preferredID }) ?? Self.preferredAudioDevice(from: avDevices)
        let resolvedID = preferredDevice?.uniqueID

        DispatchQueue.main.async {
            self.audioDevices = audioDevices
            if self.selectedAudioDeviceID != resolvedID {
                self.selectedAudioDeviceID = resolvedID
            }

            if resolvedID == nil {
                self.recordAudio = false
                self.audioCaptureActive = false
                self.audioLevel = 0
                self.audioLevelDecibels = nil
            } else if self.recordAudio, self.authorizationStatus == .authorized {
                self.configureSession(deviceID: self.selectedDeviceID)
            }
        }
    }

    func selectDevice(id: String?) {
        guard selectedDeviceID != id else { return }
        selectedDeviceID = id
        if let id {
            defaults.set(id, forKey: "SelectedCameraUniqueID")
        }
        configureSession(deviceID: id)
    }

    func selectAudioDevice(id: String?) {
        guard selectedAudioDeviceID != id else { return }
        selectedAudioDeviceID = id
        if let id {
            defaults.set(id, forKey: "SelectedAudioDeviceUniqueID")
        }
        if recordAudio {
            configureSession(deviceID: selectedDeviceID)
        }
    }

    func selectFormat(id: String?) {
        guard selectedFormatID != id else { return }
        selectedFormatID = id
        if let id, let selectedDeviceID {
            defaults.set(id, forKey: "SelectedFormat.\(selectedDeviceID)")
        }
        applySelectedFormat()
    }

    func captureSnapshot() {
        let format = snapshotFormat
        let adjustmentSnapshot = adjustments
        let annotationSnapshot = annotations
        let deviceName = devices.first(where: { $0.id == selectedDeviceID })?.name ?? "Unknown Camera"
        let deviceID = selectedDeviceID ?? "unknown"
        let selectedFormat = formats.first(where: { $0.id == selectedFormatID })

        guard let pixelBuffer = copyLatestPixelBuffer() else {
            statusMessage = "No video frame is available yet."
            return
        }

        sessionQueue.async {
            do {
                let imageURL = try self.sessionStore.nextCaptureURL(format: format)
                let sourceImage = CIImage(cvPixelBuffer: pixelBuffer)
                let adjustedImage = self.applyAdjustments(adjustmentSnapshot, to: sourceImage)
                let annotatedImage = self.applyAnnotations(annotationSnapshot, to: adjustedImage)
                try self.writeImage(annotatedImage, format: format, to: imageURL)

                let sidecar = CaptureSidecar(
                    image: imageURL.lastPathComponent,
                    created: Date(),
                    device: .init(name: deviceName, identity: deviceID),
                    resolution: selectedFormat.map {
                        .init(width: $0.width, height: $0.height, frameRate: $0.maxFrameRate)
                    },
                    calibration: nil,
                    adjustments: adjustmentSnapshot,
                    annotations: annotationSnapshot
                )
                let sidecarURL = try self.sessionStore.writeSidecar(sidecar, for: imageURL)
                let capture = SessionCapture(
                    imageURL: imageURL,
                    sidecarURL: sidecarURL,
                    created: sidecar.created,
                    deviceName: deviceName,
                    resolution: selectedFormat?.resolutionText ?? "Unknown"
                )

                DispatchQueue.main.async {
                    self.captures.insert(capture, at: 0)
                    self.selectedCaptureID = capture.id
                    self.statusMessage = "Captured \(imageURL.lastPathComponent)."
                }
            } catch {
                self.publishError("Snapshot failed", error: error)
            }
        }
    }

    func toggleRecording() {
        if isRecording {
            statusMessage = "Finishing recording..."
            videoOutputQueue.async {
                self.finishProcessedRecording()
            }
            return
        }

        isRecording = true
        startRecordingTimer()
        statusMessage = "Starting recording..."

        let deviceName = devices.first(where: { $0.id == selectedDeviceID })?.name ?? "Unknown Camera"
        let selectedFormat = formats.first(where: { $0.id == selectedFormatID })
        let includeAudio = recordAudio && audioCaptureActive
        videoOutputQueue.async {
            self.startProcessedRecording(
                deviceName: deviceName,
                resolution: selectedFormat?.resolutionText,
                includeAudio: includeAudio
            )
        }
    }

    func setRecordAudio(_ enabled: Bool) {
        guard !isRecording else { return }
        guard recordAudio != enabled else { return }

        if enabled {
            requestMicrophoneAccessIfNeeded()
        } else {
            recordAudio = false
            audioCaptureActive = false
            audioLevel = 0
            audioLevelDecibels = nil
            statusMessage = "Audio recording disabled."
            configureSession(deviceID: selectedDeviceID)
        }
    }

    func setAutoExposure(_ enabled: Bool) {
        sessionQueue.async {
            guard let device = self.currentDevice else { return }
            let mode = enabled ? Self.preferredAutoExposureMode(for: device) : Self.lockedExposureMode(for: device)

            guard let mode else {
                let controlState = Self.deviceControlState(for: device)
                let message = enabled
                    ? "Auto exposure is not supported by \(device.localizedName)."
                    : "Exposure lock is not supported by \(device.localizedName)."
                DispatchQueue.main.async {
                    self.apply(controlState)
                    self.statusMessage = message
                }
                return
            }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.exposureMode = mode
                let controlState = Self.deviceControlState(for: device)
                DispatchQueue.main.async {
                    self.apply(controlState)
                    self.statusMessage = enabled ? "Auto exposure enabled." : "Exposure locked."
                }
            } catch {
                self.publishError("Could not change exposure", error: error)
            }
        }
    }

    func setAutoWhiteBalance(_ enabled: Bool) {
        sessionQueue.async {
            guard let device = self.currentDevice else { return }
            let mode = enabled ? Self.preferredAutoWhiteBalanceMode(for: device) : Self.lockedWhiteBalanceMode(for: device)

            guard let mode else {
                let controlState = Self.deviceControlState(for: device)
                let message = enabled
                    ? "Auto white balance is not supported by \(device.localizedName)."
                    : "White balance lock is not supported by \(device.localizedName)."
                DispatchQueue.main.async {
                    self.apply(controlState)
                    self.statusMessage = message
                }
                return
            }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.whiteBalanceMode = mode
                let controlState = Self.deviceControlState(for: device)
                DispatchQueue.main.async {
                    self.apply(controlState)
                    self.statusMessage = enabled ? "Auto white balance enabled." : "White balance locked."
                }
            } catch {
                self.publishError("Could not change white balance", error: error)
            }
        }
    }

    func resetAdjustments() {
        adjustments.reset()
    }

    func clearAnnotations() {
        annotations.removeAll()
        selectedAnnotationID = nil
        statusMessage = "Cleared annotations."
    }

    func deleteSelectedAnnotation() {
        guard let selectedAnnotationID,
              let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }) else {
            return
        }

        annotations.remove(at: index)
        self.selectedAnnotationID = nil
        statusMessage = "Deleted annotation."
    }

    func setSelectedAnnotationText(_ text: String) {
        guard let selectedAnnotationID,
              let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }),
              annotations[index].supportsEditableText else {
            return
        }

        guard text != annotations[index].effectiveText else { return }
        annotations[index].text = text
        annotations[index].textIsAutomatic = false
    }

    func setSelectedAnnotationTextFontSize(_ size: Double) {
        guard let selectedAnnotationID,
              let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }),
              annotations[index].supportsEditableText else {
            return
        }

        annotations[index].textFontSize = Self.clampedTextFontSize(size)
    }

    func setSelectedAnnotationTextColor(_ color: AnnotationColor) {
        guard let selectedAnnotationID,
              let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }),
              annotations[index].supportsEditableText else {
            return
        }

        annotations[index].textColor = color
    }

    private var selectedAnnotation: CanvasAnnotation? {
        guard let selectedAnnotationID else { return nil }
        return annotations.first { $0.id == selectedAnnotationID }
    }

    private func syncPolygonCornerCountWithSelection() {
        guard let selectedAnnotation,
              selectedAnnotation.tool == .polygon else {
            return
        }

        polygonCornerCount = Self.clampedPolygonCornerCount(selectedAnnotation.polygonSides ?? selectedAnnotation.points.count)
    }

    private static func clampedPolygonCornerCount(_ count: Int) -> Int {
        max(3, min(count, 12))
    }

    private static func clampedTextFontSize(_ size: Double) -> Double {
        min(max(size, 10), 72)
    }

    func deleteSelectedCapture() {
        guard let selectedCaptureID,
              let index = captures.firstIndex(where: { $0.id == selectedCaptureID }) else { return }
        sessionStore.deleteCapture(captures[index])
        captures.remove(at: index)
        self.selectedCaptureID = captures.first?.id
    }

    func deleteAllCaptures() {
        captures.forEach(sessionStore.deleteCapture)
        captures.removeAll()
        selectedCaptureID = nil
    }

    func revealSelectedCapture() {
        guard let capture = captures.first(where: { $0.id == selectedCaptureID }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([capture.imageURL])
    }

    func openSelectedCapture() {
        guard let capture = captures.first(where: { $0.id == selectedCaptureID }) else { return }
        openCapture(capture)
    }

    func openCapture(_ capture: SessionCapture) {
        NSWorkspace.shared.open(capture.imageURL)
    }

    func exportSelectedCaptures() {
        let selected = captures.filter { capture in
            selectedCaptureID == nil || capture.id == selectedCaptureID
        }
        sessionStore.exportCaptures(selected)
    }

    private func requestCameraAccessIfNeeded() {
        switch authorizationStatus {
        case .authorized:
            configureSession(deviceID: selectedDeviceID)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    self.authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
                    if granted {
                        self.configureSession(deviceID: self.selectedDeviceID)
                    } else {
                        self.statusMessage = "Camera access was denied."
                    }
                }
            }
        case .denied, .restricted:
            statusMessage = "Camera access is not available. Enable camera access in System Settings."
        @unknown default:
            statusMessage = "Camera authorization is in an unknown state."
        }
    }

    private func requestMicrophoneAccessIfNeeded() {
        switch audioAuthorizationStatus {
        case .authorized:
            recordAudio = true
            statusMessage = "Audio recording enabled."
            configureSession(deviceID: selectedDeviceID)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.audioAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                    self.recordAudio = granted
                    if granted {
                        self.statusMessage = "Audio recording enabled."
                        self.configureSession(deviceID: self.selectedDeviceID)
                    } else {
                        self.audioCaptureActive = false
                        self.audioLevel = 0
                        self.audioLevelDecibels = nil
                        self.statusMessage = "Microphone access was denied."
                    }
                }
            }
        case .denied, .restricted:
            recordAudio = false
            audioCaptureActive = false
            audioLevel = 0
            audioLevelDecibels = nil
            statusMessage = "Microphone access is not available. Enable microphone access in System Settings."
        @unknown default:
            recordAudio = false
            audioCaptureActive = false
            audioLevel = 0
            audioLevelDecibels = nil
            statusMessage = "Microphone authorization is in an unknown state."
        }
    }

    private func configureSession(deviceID: String?) {
        guard authorizationStatus == .authorized else { return }

        sessionQueue.async {
            let devices = Self.discoverVideoDevices()
            guard let device = devices.first(where: { $0.uniqueID == deviceID }) ?? devices.first else {
                DispatchQueue.main.async {
                    self.devices = []
                    self.formats = []
                    self.selectedDeviceID = nil
                    self.selectedFormatID = nil
                    self.autoExposureAvailable = false
                    self.autoWhiteBalanceAvailable = false
                    self.hardwareAutoExposure = false
                    self.hardwareAutoWhiteBalance = false
                    self.audioCaptureActive = false
                    self.previewImage = nil
                    self.statusMessage = "No video input devices found."
                }
                return
            }

            do {
                let formatOptions = Self.formatOptions(for: device)
                let persistedFormatID = self.defaults.string(forKey: "SelectedFormat.\(device.uniqueID)")
                let selectedFormat = formatOptions.first(where: { $0.id == persistedFormatID }) ?? formatOptions.first

                self.session.beginConfiguration()

                for input in self.session.inputs {
                    self.session.removeInput(input)
                }

                for output in self.session.outputs {
                    self.session.removeOutput(output)
                }

                if let selectedFormat {
                    try self.configure(device: device, with: selectedFormat)
                }

                let input = try AVCaptureDeviceInput(device: device)
                guard self.session.canAddInput(input) else {
                    throw CocoaError(.featureUnsupported)
                }
                self.session.addInput(input)

                if self.session.canAddOutput(self.videoDataOutput) {
                    self.session.addOutput(self.videoDataOutput)
                }

                let audioWasConfigured = try self.configureAudioCaptureIfNeeded()
                self.session.commitConfiguration()

                if !self.session.isRunning {
                    self.session.startRunning()
                }

                let controlState = Self.deviceControlState(for: device)
                self.currentDevice = device
                DispatchQueue.main.async {
                    self.devices = devices.map(Self.cameraDevice)
                    self.formats = formatOptions
                    self.selectedDeviceID = device.uniqueID
                    self.selectedFormatID = selectedFormat?.id
                    self.apply(controlState)
                    self.audioCaptureActive = audioWasConfigured
                    self.isRunning = self.session.isRunning
                    if !audioWasConfigured {
                        self.audioLevel = 0
                        self.audioLevelDecibels = nil
                    }
                    if self.recordAudio, audioWasConfigured {
                        self.statusMessage = "Previewing \(device.localizedName) with audio ready."
                    } else if self.recordAudio {
                        self.statusMessage = "Previewing \(device.localizedName). Microphone input is unavailable."
                    } else {
                        self.statusMessage = "Previewing \(device.localizedName)."
                    }
                }
            } catch {
                self.session.commitConfiguration()
                self.publishError("Could not start camera", error: error)
            }
        }
    }

    private func configure(device: AVCaptureDevice, with format: CameraFormat) throws {
        guard device.formats.indices.contains(format.formatIndex) else { return }
        let avFormat = device.formats[format.formatIndex]

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = avFormat
        if let frameRateRange = avFormat.videoSupportedFrameRateRanges
            .min(by: { $0.minFrameDuration.seconds < $1.minFrameDuration.seconds }) {
            let frameDuration = frameRateRange.minFrameDuration
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
        }
    }

    private func applySelectedFormat() {
        guard let selectedFormatID,
              let format = formats.first(where: { $0.id == selectedFormatID }) else { return }

        sessionQueue.async {
            guard let device = self.currentDevice else { return }
            do {
                try self.configure(device: device, with: format)
                DispatchQueue.main.async {
                    self.statusMessage = "Using \(format.label)."
                }
            } catch {
                self.publishError("Could not change resolution", error: error)
            }
        }
    }

    private func configureAudioCaptureIfNeeded() throws -> Bool {
        guard recordAudio, audioAuthorizationStatus == .authorized else { return false }
        let audioDevices = Self.discoverAudioDevices()
        guard let audioDevice = audioDevices.first(where: { $0.uniqueID == selectedAudioDeviceID })
            ?? Self.preferredAudioDevice(from: audioDevices) else {
            return false
        }
        guard session.canAddOutput(audioDataOutput) else { return false }

        let audioInput = try AVCaptureDeviceInput(device: audioDevice)
        guard session.canAddInput(audioInput) else { return false }

        session.addInput(audioInput)
        session.addOutput(audioDataOutput)
        return true
    }

    private func configureVideoOutput() {
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
    }

    private func configureAudioOutput() {
        audioDataOutput.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        audioDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
    }

    private func copyLatestPixelBuffer() -> CVPixelBuffer? {
        pixelBufferLock.lock()
        defer { pixelBufferLock.unlock() }
        return latestPixelBuffer
    }

    private func publishPreviewFrame(from pixelBuffer: CVPixelBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastPreviewFramePublish) >= previewFrameInterval else { return }
        lastPreviewFramePublish = now

        let state = renderStateSnapshot()
        guard let previewImage = makePreviewImage(from: pixelBuffer, adjustments: state.adjustments) else { return }

        DispatchQueue.main.async {
            self.previewImage = previewImage
        }
    }

    private func makePreviewImage(from pixelBuffer: CVPixelBuffer, adjustments: ImageAdjustmentSettings) -> CGImage? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        image = applyAdjustments(adjustments, to: image)

        let largestDimension = max(image.extent.width, image.extent.height)
        let maxPreviewDimension: CGFloat = 1920
        if largestDimension > maxPreviewDimension {
            let scale = maxPreviewDimension / largestDimension
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        return ciContext.createCGImage(image, from: image.extent.integral)
    }

    private func startProcessedRecording(deviceName: String, resolution: String?, includeAudio: Bool) {
        guard processedRecording == nil else { return }

        guard let pixelBuffer = copyLatestPixelBuffer() else {
            DispatchQueue.main.async {
                self.isRecording = false
                self.stopRecordingTimer()
                self.statusMessage = "No video frame is available yet."
            }
            return
        }

        do {
            let outputURL = try sessionStore.nextRecordingURL()
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            processedRecording = try makeProcessedRecording(
                outputURL: outputURL,
                width: width,
                height: height,
                deviceName: deviceName,
                resolution: resolution ?? "\(width)x\(height)",
                includeAudio: includeAudio
            )

            DispatchQueue.main.async {
                self.statusMessage = includeAudio
                    ? "Recording \(outputURL.lastPathComponent) with audio."
                    : "Recording \(outputURL.lastPathComponent)."
            }
        } catch {
            DispatchQueue.main.async {
                self.isRecording = false
                self.stopRecordingTimer()
            }
            publishError("Recording failed", error: error)
        }
    }

    private func makeProcessedRecording(
        outputURL: URL,
        width: Int,
        height: Int,
        deviceName: String,
        resolution: String,
        includeAudio: Bool
    ) throws -> ProcessedRecording {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let bitRate = max(2_000_000, width * height * 4)
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else {
            throw CocoaError(.featureUnsupported)
        }
        writer.add(input)

        let audioInput: AVAssetWriterInput?
        if includeAudio {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: Self.defaultAudioSettings,
                sourceFormatHint: latestAudioFormatDescription
            )
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                throw CocoaError(.featureUnsupported)
            }
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )

        guard writer.startWriting() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }

        return ProcessedRecording(
            outputURL: outputURL,
            writer: writer,
            input: input,
            audioInput: audioInput,
            adaptor: adaptor,
            width: width,
            height: height,
            created: Date(),
            deviceName: deviceName,
            resolution: resolution
        )
    }

    private func appendProcessedRecordingFrame(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        guard let recording = processedRecording else { return }

        guard recording.writer.status == .writing else {
            failProcessedRecording(recording.writer.error)
            return
        }

        guard recording.input.isReadyForMoreMediaData else { return }

        if recording.startTime == nil {
            recording.startTime = presentationTime
            recording.writer.startSession(atSourceTime: presentationTime)
        }

        guard let startTime = recording.startTime else { return }
        guard presentationTime >= startTime else { return }

        let state = renderStateSnapshot()
        guard let renderedPixelBuffer = makeRecordingPixelBuffer(
            from: pixelBuffer,
            recording: recording,
            renderState: state
        ) else {
            failProcessedRecording(CocoaError(.fileWriteUnknown))
            return
        }

        if recording.adaptor.append(renderedPixelBuffer, withPresentationTime: presentationTime) {
            recording.didAppendFrame = true
        } else {
            failProcessedRecording(recording.writer.error)
        }
    }

    private func appendProcessedRecordingAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let recording = processedRecording,
              let audioInput = recording.audioInput else {
            return
        }

        guard recording.writer.status == .writing else {
            failProcessedRecording(recording.writer.error)
            return
        }

        guard recording.didAppendFrame,
              let startTime = recording.startTime else {
            return
        }

        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentationTime >= startTime,
              audioInput.isReadyForMoreMediaData else {
            return
        }

        if !audioInput.append(sampleBuffer) {
            failProcessedRecording(recording.writer.error)
        }
    }

    private func updateAudioLevel(from sampleBuffer: CMSampleBuffer) {
        latestAudioFormatDescription = CMSampleBufferGetFormatDescription(sampleBuffer)

        guard let rmsLevel = Self.audioRMSLevel(from: sampleBuffer) else { return }

        let now = Date()
        guard now.timeIntervalSince(lastAudioLevelPublish) >= 0.1 else { return }
        lastAudioLevelPublish = now

        let decibels = rmsLevel > 0 ? 20 * log10(rmsLevel) : -80
        let visibleLevel = min(max((decibels + 60) / 60, 0), 1)

        DispatchQueue.main.async {
            self.audioLevel = visibleLevel
            self.audioLevelDecibels = decibels
        }
    }

    private static func audioRMSLevel(from sampleBuffer: CMSampleBuffer) -> Double? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee,
              streamDescription.mFormatID == kAudioFormatLinearPCM else {
            return nil
        }

        var bufferListSize = 0
        var status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
            blockBufferOut: nil
        )
        guard status == noErr, bufferListSize > 0 else { return nil }

        let rawBufferList = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBufferList.deallocate() }

        let audioBufferList = rawBufferList.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferList,
            bufferListSize: bufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let formatFlags = streamDescription.mFormatFlags
        let isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInteger = (formatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let bitsPerChannel = Int(streamDescription.mBitsPerChannel)
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)

        var squaredTotal = 0.0
        var sampleCount = 0

        for audioBuffer in buffers {
            guard let data = audioBuffer.mData else { continue }
            let byteCount = Int(audioBuffer.mDataByteSize)

            if isFloat, bitsPerChannel == 32 {
                let samples = data.assumingMemoryBound(to: Float.self)
                let count = byteCount / MemoryLayout<Float>.stride
                for index in 0..<count {
                    let value = Double(samples[index])
                    squaredTotal += value * value
                }
                sampleCount += count
            } else if isSignedInteger, bitsPerChannel == 16 {
                let samples = data.assumingMemoryBound(to: Int16.self)
                let count = byteCount / MemoryLayout<Int16>.stride
                for index in 0..<count {
                    let value = Double(samples[index]) / Double(Int16.max)
                    squaredTotal += value * value
                }
                sampleCount += count
            } else if isSignedInteger, bitsPerChannel == 32 {
                let samples = data.assumingMemoryBound(to: Int32.self)
                let count = byteCount / MemoryLayout<Int32>.stride
                for index in 0..<count {
                    let value = Double(samples[index]) / Double(Int32.max)
                    squaredTotal += value * value
                }
                sampleCount += count
            }
        }

        guard sampleCount > 0 else { return nil }
        return sqrt(squaredTotal / Double(sampleCount))
    }

    private func makeRecordingPixelBuffer(
        from sourcePixelBuffer: CVPixelBuffer,
        recording: ProcessedRecording,
        renderState: RenderState
    ) -> CVPixelBuffer? {
        guard let pool = recording.adaptor.pixelBufferPool,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        var outputPixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputPixelBuffer) == kCVReturnSuccess,
              let outputPixelBuffer else {
            return nil
        }

        let targetSize = CGSize(width: recording.width, height: recording.height)
        let targetRect = CGRect(origin: .zero, size: targetSize)
        var image = CIImage(cvPixelBuffer: sourcePixelBuffer)
        if image.extent.size != targetSize {
            let scale = CGAffineTransform(
                scaleX: targetSize.width / max(image.extent.width, 1),
                y: targetSize.height / max(image.extent.height, 1)
            )
            image = image.transformed(by: scale)
        }

        let adjustedImage = applyAdjustments(renderState.adjustments, to: image)
        let annotatedImage = applyAnnotations(renderState.annotations, to: adjustedImage)
        ciContext.render(annotatedImage, to: outputPixelBuffer, bounds: targetRect, colorSpace: colorSpace)
        return outputPixelBuffer
    }

    private func finishProcessedRecording() {
        guard let recording = processedRecording else {
            DispatchQueue.main.async {
                self.isRecording = false
                self.stopRecordingTimer()
            }
            return
        }

        processedRecording = nil

        guard recording.didAppendFrame else {
            recording.writer.cancelWriting()
            DispatchQueue.main.async {
                self.isRecording = false
                self.stopRecordingTimer()
                self.statusMessage = "Recording stopped before a frame was captured."
            }
            return
        }

        recording.input.markAsFinished()
        recording.audioInput?.markAsFinished()
        recording.writer.finishWriting {
            DispatchQueue.main.async {
                self.isRecording = false
                self.stopRecordingTimer()
                if recording.writer.status == .completed {
                    let capture = SessionCapture(
                        imageURL: recording.outputURL,
                        sidecarURL: nil,
                        created: recording.created,
                        deviceName: recording.deviceName,
                        resolution: recording.resolution,
                        kind: .recording
                    )
                    self.captures.insert(capture, at: 0)
                    self.selectedCaptureID = capture.id
                    self.statusMessage = "Saved \(recording.outputURL.lastPathComponent)."
                } else {
                    let message = recording.writer.error?.localizedDescription ?? "Unknown error"
                    self.statusMessage = "Recording failed: \(message)"
                }
            }
        }
    }

    private func failProcessedRecording(_ error: Error?) {
        guard let recording = processedRecording else { return }
        processedRecording = nil
        recording.writer.cancelWriting()

        DispatchQueue.main.async {
            self.isRecording = false
            self.stopRecordingTimer()
            if let error {
                self.statusMessage = "Recording failed: \(error.localizedDescription)"
            } else {
                self.statusMessage = "Recording failed."
            }
        }
    }

    private func writeImage(_ image: CIImage, format: SnapshotFormat, to url: URL) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CocoaError(.featureUnsupported)
        }

        switch format {
        case .png:
            try ciContext.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: colorSpace, options: [:])
        case .jpeg:
            try ciContext.writeJPEGRepresentation(of: image, to: url, colorSpace: colorSpace, options: [:])
        case .tiff:
            try ciContext.writeTIFFRepresentation(of: image, to: url, format: .RGBA8, colorSpace: colorSpace, options: [:])
        }
    }

    private func applyAdjustments(_ settings: ImageAdjustmentSettings, to inputImage: CIImage) -> CIImage {
        var image = inputImage

        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = image
        colorControls.brightness = Float(settings.brightness)
        colorControls.contrast = Float(settings.contrast)
        colorControls.saturation = Float(settings.saturation)
        if let outputImage = colorControls.outputImage {
            image = outputImage
        }

        if settings.hue != 0 {
            let hue = CIFilter.hueAdjust()
            hue.inputImage = image
            hue.angle = Float(settings.hue)
            if let outputImage = hue.outputImage {
                image = outputImage
            }
        }

        if settings.gamma != 1 {
            let gamma = CIFilter.gammaAdjust()
            gamma.inputImage = image
            gamma.power = Float(settings.gamma)
            if let outputImage = gamma.outputImage {
                image = outputImage
            }
        }

        if settings.sharpness != 0 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = image
            sharpen.sharpness = Float(settings.sharpness)
            if let outputImage = sharpen.outputImage {
                image = outputImage
            }
        }

        return image
    }

    private func applyAnnotations(_ annotations: [CanvasAnnotation], to image: CIImage) -> CIImage {
        guard !annotations.isEmpty else { return image }
        let extent = image.extent.integral
        guard let overlay = renderAnnotationOverlay(annotations, size: extent.size) else { return image }

        let overlayImage = CIImage(cgImage: overlay)
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return overlayImage.composited(over: image)
    }

    private func renderAnnotationOverlay(_ annotations: [CanvasAnnotation], size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let imageSize = CGSize(width: CGFloat(width), height: CGFloat(height))
        let lineWidth = max(2, min(imageSize.width, imageSize.height) / 360)
        let textSize = max(13, min(imageSize.width, imageSize.height) / 42)
        let yellow = NSColor.systemYellow

        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(yellow.cgColor)
        context.setFillColor(yellow.cgColor)
        context.setLineWidth(lineWidth)

        for annotation in annotations {
            draw(annotation, in: imageSize, context: context, color: yellow, lineWidth: lineWidth, textSize: textSize)
        }

        return context.makeImage()
    }

    private func draw(
        _ annotation: CanvasAnnotation,
        in size: CGSize,
        context: CGContext,
        color: NSColor,
        lineWidth: CGFloat,
        textSize: CGFloat
    ) {
        let points = annotation.points.map { imagePoint($0, in: size) }
        guard !points.isEmpty else { return }

        switch annotation.tool {
        case .line:
            drawLine(points, context: context, color: color, lineWidth: lineWidth, measurement: true, textSize: textSize)
        case .ruler:
            drawLine(points, context: context, color: color, lineWidth: lineWidth, measurement: true, textSize: textSize)
            drawRulerTicks(points, context: context, color: color, lineWidth: lineWidth)
        case .arrow:
            drawLine(points, context: context, color: color, lineWidth: lineWidth, measurement: false, textSize: textSize)
            drawArrowHead(points, context: context, color: color, lineWidth: lineWidth)
        case .rectangle:
            drawRectangle(points, context: context, color: color, lineWidth: lineWidth)
        case .ellipse:
            drawEllipse(points, context: context, color: color, lineWidth: lineWidth)
        case .angle:
            drawPolyline(points, context: context, color: color, lineWidth: lineWidth)
            if let last = points.last {
                drawText(
                    annotation.effectiveText,
                    at: last,
                    context: context,
                    color: annotation.effectiveTextColor.outputColor,
                    fontSize: outputTextSize(for: annotation, baseTextSize: textSize)
                )
            }
        case .polygon:
            drawPolygon(points, context: context, color: color, lineWidth: lineWidth)
        case .freehand:
            drawPolyline(points, context: context, color: color, lineWidth: lineWidth)
        case .text:
            drawText(
                annotation.effectiveText,
                at: points[0],
                context: context,
                color: annotation.effectiveTextColor.outputColor,
                fontSize: outputTextSize(for: annotation, baseTextSize: textSize)
            )
        case .scaleBar:
            drawLine(points, context: context, color: color, lineWidth: lineWidth, measurement: false, textSize: textSize)
            if let midpoint = midpoint(points) {
                drawText("scale", at: CGPoint(x: midpoint.x, y: midpoint.y + textSize), context: context, color: color, fontSize: textSize)
            }
        case .crosshair:
            drawCrosshair(at: points[0], context: context, color: color, lineWidth: lineWidth)
        }
    }

    private func imagePoint(_ point: AnnotationPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }

    private func drawLine(
        _ points: [CGPoint],
        context: CGContext,
        color: NSColor,
        lineWidth: CGFloat,
        measurement: Bool,
        textSize: CGFloat
    ) {
        guard points.count >= 2 else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.beginPath()
        context.move(to: points[0])
        context.addLine(to: points[1])
        context.strokePath()

        guard measurement, let midpoint = midpoint(points) else { return }
        let length = points[0].distance(to: points[1])
        drawText(
            "\(Int(length.rounded())) px",
            at: CGPoint(x: midpoint.x, y: midpoint.y + textSize),
            context: context,
            color: color,
            fontSize: textSize
        )
    }

    private func drawPolyline(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard let first = points.first else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.beginPath()
        context.move(to: first)
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.strokePath()
    }

    private func drawPolygon(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 3 else {
            drawPolyline(points, context: context, color: color, lineWidth: lineWidth)
            return
        }

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.beginPath()
        context.move(to: points[0])
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.closePath()
        context.strokePath()
    }

    private func drawRectangle(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(CGRect(points[0], points[1]))
    }

    private func drawEllipse(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.strokeEllipse(in: CGRect(points[0], points[1]))
    }

    private func drawArrowHead(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        let start = points[0]
        let end = points[1]
        let angle = atan2(end.y - start.y, end.x - start.x)
        let wingLength = max(14, lineWidth * 7)
        let left = CGPoint(
            x: end.x - wingLength * cos(angle - .pi / 6),
            y: end.y - wingLength * sin(angle - .pi / 6)
        )
        let right = CGPoint(
            x: end.x - wingLength * cos(angle + .pi / 6),
            y: end.y - wingLength * sin(angle + .pi / 6)
        )

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.beginPath()
        context.move(to: left)
        context.addLine(to: end)
        context.addLine(to: right)
        context.strokePath()
    }

    private func drawRulerTicks(_ points: [CGPoint], context: CGContext, color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        let start = points[0]
        let end = points[1]
        let tickCount = 10
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(start.distance(to: end), 1)
        let normal = CGPoint(x: -dy / length, y: dx / length)

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(max(1, lineWidth * 0.75))
        context.beginPath()
        for index in 0...tickCount {
            let ratio = CGFloat(index) / CGFloat(tickCount)
            let base = CGPoint(x: start.x + dx * ratio, y: start.y + dy * ratio)
            let halfTick = (index % 5 == 0 ? 4 : 2.5) * lineWidth
            context.move(to: CGPoint(x: base.x - normal.x * halfTick, y: base.y - normal.y * halfTick))
            context.addLine(to: CGPoint(x: base.x + normal.x * halfTick, y: base.y + normal.y * halfTick))
        }
        context.strokePath()
    }

    private func drawCrosshair(at point: CGPoint, context: CGContext, color: NSColor, lineWidth: CGFloat) {
        let size = max(28, lineWidth * 14)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(max(1, lineWidth * 0.75))
        context.beginPath()
        context.move(to: CGPoint(x: point.x - size, y: point.y))
        context.addLine(to: CGPoint(x: point.x + size, y: point.y))
        context.move(to: CGPoint(x: point.x, y: point.y - size))
        context.addLine(to: CGPoint(x: point.x, y: point.y + size))
        context.strokePath()
    }

    private func drawText(_ text: String, at point: CGPoint, context: CGContext, color: NSColor, fontSize: CGFloat) {
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color
            ]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetImageBounds(line, context)
        let textPosition = CGPoint(
            x: point.x - bounds.width / 2 - bounds.minX,
            y: point.y - bounds.height / 2 - bounds.minY
        )

        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = textPosition
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func outputTextSize(for annotation: CanvasAnnotation, baseTextSize: CGFloat) -> CGFloat {
        baseTextSize * CGFloat(annotation.effectiveTextFontSize / annotation.defaultFontSize)
    }

    private func midpoint(_ points: [CGPoint]) -> CGPoint? {
        guard points.count >= 2 else { return nil }
        return CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
    }

    private func installDeviceObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captureDeviceWasConnected),
            name: AVCaptureDevice.wasConnectedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captureDeviceWasDisconnected),
            name: AVCaptureDevice.wasDisconnectedNotification,
            object: nil
        )
    }

    @objc private func captureDeviceWasConnected() {
        refreshDevices()
    }

    @objc private func captureDeviceWasDisconnected() {
        refreshDevices()
    }

    private func startRecordingTimer() {
        recordingTimer?.invalidate()
        recordingStartDate = Date()
        recordingElapsed = 0
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let recordingStartDate else { return }
            self.recordingElapsed = Date().timeIntervalSince(recordingStartDate)
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingStartDate = nil
        recordingElapsed = 0
    }

    private func publishError(_ prefix: String, error: Error) {
        DispatchQueue.main.async {
            self.statusMessage = "\(prefix): \(error.localizedDescription)"
        }
    }

    private func updateRenderState() {
        let state = RenderState(adjustments: adjustments, annotations: annotations)
        renderStateLock.lock()
        renderState = state
        renderStateLock.unlock()
    }

    private func renderStateSnapshot() -> RenderState {
        renderStateLock.lock()
        defer { renderStateLock.unlock() }
        return renderState
    }

    private func apply(_ controlState: DeviceControlState) {
        autoExposureAvailable = controlState.autoExposureAvailable
        autoWhiteBalanceAvailable = controlState.autoWhiteBalanceAvailable
        hardwareAutoExposure = controlState.hardwareAutoExposure
        hardwareAutoWhiteBalance = controlState.hardwareAutoWhiteBalance
    }

    private struct RenderState {
        let adjustments: ImageAdjustmentSettings
        let annotations: [CanvasAnnotation]
    }

    private final class ProcessedRecording {
        let outputURL: URL
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let audioInput: AVAssetWriterInput?
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let width: Int
        let height: Int
        let created: Date
        let deviceName: String
        let resolution: String

        var startTime: CMTime?
        var didAppendFrame = false

        init(
            outputURL: URL,
            writer: AVAssetWriter,
            input: AVAssetWriterInput,
            audioInput: AVAssetWriterInput?,
            adaptor: AVAssetWriterInputPixelBufferAdaptor,
            width: Int,
            height: Int,
            created: Date,
            deviceName: String,
            resolution: String
        ) {
            self.outputURL = outputURL
            self.writer = writer
            self.input = input
            self.audioInput = audioInput
            self.adaptor = adaptor
            self.width = width
            self.height = height
            self.created = created
            self.deviceName = deviceName
            self.resolution = resolution
        }
    }

    private struct DeviceControlState {
        let autoExposureAvailable: Bool
        let hardwareAutoExposure: Bool
        let autoWhiteBalanceAvailable: Bool
        let hardwareAutoWhiteBalance: Bool
    }

    private static func deviceControlState(for device: AVCaptureDevice) -> DeviceControlState {
        DeviceControlState(
            autoExposureAvailable: preferredAutoExposureMode(for: device) != nil,
            hardwareAutoExposure: isAutoExposureMode(device.exposureMode),
            autoWhiteBalanceAvailable: preferredAutoWhiteBalanceMode(for: device) != nil,
            hardwareAutoWhiteBalance: isAutoWhiteBalanceMode(device.whiteBalanceMode)
        )
    }

    private static func preferredAutoExposureMode(for device: AVCaptureDevice) -> AVCaptureDevice.ExposureMode? {
        [.continuousAutoExposure, .autoExpose].first { device.isExposureModeSupported($0) }
    }

    private static func lockedExposureMode(for device: AVCaptureDevice) -> AVCaptureDevice.ExposureMode? {
        device.isExposureModeSupported(.locked) ? .locked : nil
    }

    private static func isAutoExposureMode(_ mode: AVCaptureDevice.ExposureMode) -> Bool {
        mode == .continuousAutoExposure || mode == .autoExpose
    }

    private static func preferredAutoWhiteBalanceMode(for device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceMode? {
        [.continuousAutoWhiteBalance, .autoWhiteBalance].first { device.isWhiteBalanceModeSupported($0) }
    }

    private static func lockedWhiteBalanceMode(for device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceMode? {
        device.isWhiteBalanceModeSupported(.locked) ? .locked : nil
    }

    private static func isAutoWhiteBalanceMode(_ mode: AVCaptureDevice.WhiteBalanceMode) -> Bool {
        mode == .continuousAutoWhiteBalance || mode == .autoWhiteBalance
    }

    private static var defaultAudioSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 96_000
        ]
    }

    private static func discoverVideoDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
    }

    private static func discoverAudioDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
    }

    private static func preferredAudioDevice(from devices: [AVCaptureDevice]) -> AVCaptureDevice? {
        let defaultMicrophone = AVCaptureDevice.default(.microphone, for: .audio, position: .unspecified)
        return devices.first { $0.uniqueID == defaultMicrophone?.uniqueID }
            ?? defaultMicrophone
            ?? AVCaptureDevice.default(for: .audio)
            ?? devices.first
    }

    private static func cameraDevice(from device: AVCaptureDevice) -> CameraDevice {
        CameraDevice(
            id: device.uniqueID,
            name: device.localizedName,
            uniqueID: device.uniqueID,
            modelID: device.modelID,
            manufacturer: device.manufacturer,
            deviceType: device.deviceType.rawValue,
            isConnected: device.isConnected
        )
    }

    private static func audioDevice(from device: AVCaptureDevice) -> AudioDevice {
        AudioDevice(
            id: device.uniqueID,
            name: device.localizedName,
            uniqueID: device.uniqueID,
            manufacturer: device.manufacturer,
            isConnected: device.isConnected
        )
    }

    private static func formatOptions(for device: AVCaptureDevice) -> [CameraFormat] {
        device.formats.enumerated().map { index, format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let rates = format.videoSupportedFrameRateRanges
            let minRate = rates.map(\.minFrameRate).min() ?? 0
            let maxRate = rates.map(\.maxFrameRate).max() ?? 0
            let id = "\(device.uniqueID)-\(index)-\(dimensions.width)x\(dimensions.height)-\(Int(maxRate.rounded()))"
            return CameraFormat(
                id: id,
                deviceID: device.uniqueID,
                formatIndex: index,
                width: dimensions.width,
                height: dimensions.height,
                minFrameRate: minRate,
                maxFrameRate: maxRate
            )
        }
        .filter { $0.width > 0 && $0.height > 0 }
        .sorted {
            if $0.width == $1.width {
                if $0.height == $1.height {
                    return $0.maxFrameRate > $1.maxFrameRate
                }
                return $0.height > $1.height
            }
            return $0.width > $1.width
        }
    }
}

extension CaptureController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioDataOutput {
            updateAudioLevel(from: sampleBuffer)
            appendProcessedRecordingAudio(sampleBuffer)
            return
        }

        guard output === videoDataOutput else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        pixelBufferLock.lock()
        latestPixelBuffer = pixelBuffer
        pixelBufferLock.unlock()
        publishPreviewFrame(from: pixelBuffer)
        appendProcessedRecordingFrame(pixelBuffer, presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }
}

private extension AnnotationColor {
    var outputColor: NSColor {
        NSColor(
            calibratedRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

private extension CGRect {
    init(_ first: CGPoint, _ second: CGPoint) {
        self.init(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(first.x - second.x),
            height: abs(first.y - second.y)
        )
    }
}
