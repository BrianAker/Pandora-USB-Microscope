import AppKit
import Foundation

struct SessionStore {
    private let fileManager: FileManager
    private let overrideSessionDirectory: URL?
    private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff"]

    init(fileManager: FileManager = .default, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.fileManager = fileManager
        overrideSessionDirectory = Self.overrideSessionDirectory(from: environment)
    }

    func currentSessionDirectory() throws -> URL {
        if let overrideSessionDirectory {
            try fileManager.createDirectory(at: overrideSessionDirectory, withIntermediateDirectories: true)
            return overrideSessionDirectory
        }

        guard let picturesDirectory = fileManager.urls(for: .picturesDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let directory = picturesDirectory
            .appendingPathComponent("Microscope Sessions", isDirectory: true)
            .appendingPathComponent(dayFormatter.string(from: Date()), isDirectory: true)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func overrideSessionDirectory(from environment: [String: String]) -> URL? {
        guard let path = environment["PANDORA_SESSION_DIRECTORY"],
              !path.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func nextCaptureURL(format: SnapshotFormat) throws -> URL {
        let directory = try currentSessionDirectory()
        let existing = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let nextNumber = existing
            .map { $0.deletingPathExtension().lastPathComponent }
            .compactMap { name -> Int? in
                guard name.hasPrefix("capture-") else { return nil }
                return Int(name.dropFirst("capture-".count))
            }
            .max()
            .map { $0 + 1 } ?? 1

        let fileName = String(format: "capture-%03d.%@", nextNumber, format.fileExtension)
        return directory.appendingPathComponent(fileName)
    }

    func nextRecordingURL() throws -> URL {
        let directory = try currentSessionDirectory()
        let existing = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let nextNumber = existing
            .map { $0.deletingPathExtension().lastPathComponent }
            .compactMap { name -> Int? in
                guard name.hasPrefix("recording-") else { return nil }
                return Int(name.dropFirst("recording-".count))
            }
            .max()
            .map { $0 + 1 } ?? 1

        let fileName = String(format: "recording-%03d.mov", nextNumber)
        return directory.appendingPathComponent(fileName)
    }

    func loadCurrentSessionCaptures() -> [SessionCapture] {
        guard let directory = try? currentSessionDirectory(),
              let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .isRegularFileKey]
              ) else {
            return []
        }

        return urls
            .compactMap(loadCapture)
            .sorted { $0.created > $1.created }
    }

    func writeSidecar(_ sidecar: CaptureSidecar, for imageURL: URL) throws -> URL {
        let sidecarURL = imageURL.deletingPathExtension().appendingPathExtension("json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sidecar).write(to: sidecarURL, options: .atomic)
        return sidecarURL
    }

    func deleteCapture(_ capture: SessionCapture) {
        try? fileManager.removeItem(at: capture.imageURL)
        if let sidecarURL = capture.sidecarURL {
            try? fileManager.removeItem(at: sidecarURL)
        }
    }

    func exportCaptures(_ captures: [SessionCapture]) {
        guard !captures.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = "Choose Export Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let destination = panel.url else { return }

        for capture in captures {
            let imageDestination = destination.appendingPathComponent(capture.imageURL.lastPathComponent)
            try? fileManager.removeItem(at: imageDestination)
            try? fileManager.copyItem(at: capture.imageURL, to: imageDestination)
            if let sidecarURL = capture.sidecarURL {
                let sidecarDestination = destination.appendingPathComponent(sidecarURL.lastPathComponent)
                try? fileManager.removeItem(at: sidecarDestination)
                try? fileManager.copyItem(at: sidecarURL, to: sidecarDestination)
            }
        }
    }

    private func loadCapture(from url: URL) -> SessionCapture? {
        let extensionName = url.pathExtension.lowercased()
        let baseName = url.deletingPathExtension().lastPathComponent
        guard isRegularFile(url) else { return nil }

        if baseName.hasPrefix("capture-"), imageExtensions.contains(extensionName) {
            return loadSnapshot(from: url)
        }

        if baseName.hasPrefix("recording-"), extensionName == "mov" {
            return SessionCapture(
                imageURL: url,
                sidecarURL: nil,
                created: fileDate(for: url),
                deviceName: "Unknown Camera",
                resolution: "Video",
                kind: .recording
            )
        }

        return nil
    }

    private func loadSnapshot(from url: URL) -> SessionCapture {
        let sidecarURL = url.deletingPathExtension().appendingPathExtension("json")
        if let sidecar = readSidecar(at: sidecarURL) {
            return SessionCapture(
                imageURL: url,
                sidecarURL: sidecarURL,
                created: sidecar.created,
                deviceName: sidecar.device.name,
                resolution: sidecar.resolution.map { "\($0.width)x\($0.height)" } ?? "Image"
            )
        }

        return SessionCapture(
            imageURL: url,
            sidecarURL: fileManager.fileExists(atPath: sidecarURL.path) ? sidecarURL : nil,
            created: fileDate(for: url),
            deviceName: "Unknown Camera",
            resolution: "Image"
        )
    }

    private func readSidecar(at url: URL) -> CaptureSidecar? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CaptureSidecar.self, from: data)
    }

    private func fileDate(for url: URL) -> Date {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else {
            return Date()
        }

        return values.creationDate ?? values.contentModificationDate ?? Date()
    }

    private func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
    }
}
