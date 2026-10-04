import Darwin
import XCTest

final class SnapshotCaptureUITests: XCTestCase {
    private var app: XCUIApplication?
    private var sessionDirectory: URL?

    override func setUpWithError() throws {
        continueAfterFailure = false
        sessionDirectory = try makeSessionDirectory()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        if let sessionDirectory {
            try? FileManager.default.removeItem(at: sessionDirectory)
            let parentDirectory = sessionDirectory.deletingLastPathComponent()
            if let remainingItems = try? FileManager.default.contentsOfDirectory(atPath: parentDirectory.path),
               remainingItems.isEmpty {
                try? FileManager.default.removeItem(at: parentDirectory)
            }
        }
        app = nil
        sessionDirectory = nil
    }

    func testCaptureSnapshotSavesImageAndQuits() throws {
        let sessionDirectory = try XCTUnwrap(sessionDirectory)
        let app = XCUIApplication()
        self.app = app

        app.launchArguments = ["--pandora-ui-test-snapshot"]
        app.launchEnvironment = [
            "PANDORA_SESSION_DIRECTORY": sessionDirectory.path,
            "PANDORA_UI_TEST_SNAPSHOT_MODE": "1"
        ]
        app.launch()

        let snapshotButton = app.buttons["Capture Snapshot"]
        XCTAssertTrue(snapshotButton.waitForExistence(timeout: 10), "The Capture Snapshot button should be visible.")
        XCTAssertTrue(snapshotButton.isEnabled, "The Capture Snapshot button should be enabled in snapshot test mode.")

        snapshotButton.click()

        let imageURL = try waitForSnapshot(in: sessionDirectory, timeout: 10)
        let sidecarURL = imageURL.deletingPathExtension().appendingPathExtension("json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path), "Snapshot sidecar should be saved next to the image.")

        let attributes = try FileManager.default.attributesOfItem(atPath: imageURL.path)
        let fileSize = try XCTUnwrap(attributes[.size] as? NSNumber)
        XCTAssertGreaterThan(fileSize.intValue, 0, "Snapshot image should not be empty.")

        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5), "The app should exit after the UI test terminates it.")
    }

    private func makeSessionDirectory() throws -> URL {
        let picturesDirectory = try realUserPicturesDirectory()
        let directory = picturesDirectory
            .appendingPathComponent("Pandora USB Microscope UI Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func realUserPicturesDirectory() throws -> URL {
        guard let passwordEntry = getpwuid(getuid()),
              let homeDirectory = passwordEntry.pointee.pw_dir else {
            throw CocoaError(.fileNoSuchFile)
        }

        return URL(fileURLWithPath: String(cString: homeDirectory), isDirectory: true)
            .appendingPathComponent("Pictures", isDirectory: true)
    }

    private func waitForSnapshot(in directory: URL, timeout: TimeInterval) throws -> URL {
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            if let imageURL = urls.first(where: { url in
                url.lastPathComponent.hasPrefix("capture-") && url.pathExtension.lowercased() == "png"
            }) {
                return imageURL
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline

        XCTFail("Timed out waiting for a saved snapshot in \(directory.path).")
        throw CocoaError(.fileNoSuchFile)
    }
}
