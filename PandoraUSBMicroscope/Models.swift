import CoreGraphics
import Foundation

enum AppPreferenceKey {
    static let defaultSnapshotFormat = "DefaultSnapshotFormat"
}

struct CameraDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let uniqueID: String
    let modelID: String
    let manufacturer: String
    let deviceType: String
    let isConnected: Bool

    var displayName: String {
        if manufacturer.isEmpty {
            return name
        }
        return "\(name) - \(manufacturer)"
    }
}

struct AudioDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let uniqueID: String
    let manufacturer: String
    let isConnected: Bool

    var displayName: String {
        if manufacturer.isEmpty {
            return name
        }
        return "\(name) - \(manufacturer)"
    }
}

struct CameraFormat: Identifiable, Hashable {
    let id: String
    let deviceID: String
    let formatIndex: Int
    let width: Int32
    let height: Int32
    let minFrameRate: Double
    let maxFrameRate: Double

    var resolutionText: String {
        "\(width)x\(height)"
    }

    var label: String {
        let fps = maxFrameRate > 0 ? String(format: "%.0f fps", maxFrameRate) : "fps reported by device"
        return "\(resolutionText) @ \(fps)"
    }
}

enum SnapshotFormat: String, CaseIterable, Identifiable, Codable {
    case png
    case jpeg
    case tiff

    var id: String { rawValue }

    var label: String {
        switch self {
        case .png:
            return "PNG"
        case .jpeg:
            return "JPEG"
        case .tiff:
            return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png:
            return "png"
        case .jpeg:
            return "jpg"
        case .tiff:
            return "tiff"
        }
    }
}

enum ZoomMode: String, CaseIterable, Identifiable {
    case fit
    case actualSize
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fit:
            return "Fit"
        case .actualSize:
            return "100%"
        case .custom:
            return "Custom"
        }
    }
}

enum AnnotationTool: String, CaseIterable, Identifiable, Codable {
    case line
    case rectangle
    case ellipse
    case angle
    case polygon
    case freehand
    case text
    case arrow
    case ruler
    case scaleBar
    case crosshair

    var id: String { rawValue }

    var label: String {
        switch self {
        case .line:
            return "Line"
        case .rectangle:
            return "Rectangle"
        case .ellipse:
            return "Ellipse"
        case .angle:
            return "Angle"
        case .polygon:
            return "Polygon"
        case .freehand:
            return "Freehand"
        case .text:
            return "Text"
        case .arrow:
            return "Arrow"
        case .ruler:
            return "Ruler"
        case .scaleBar:
            return "Scale Bar"
        case .crosshair:
            return "Crosshair"
        }
    }
}

enum MeasurementUnit: String, CaseIterable, Identifiable, Codable {
    case micrometers
    case millimeters
    case centimeters
    case inches

    var id: String { rawValue }

    var label: String {
        switch self {
        case .micrometers:
            return "um"
        case .millimeters:
            return "mm"
        case .centimeters:
            return "cm"
        case .inches:
            return "inch"
        }
    }
}

struct ImageAdjustmentSettings: Codable, Equatable {
    var brightness: Double = 0
    var contrast: Double = 1
    var saturation: Double = 1
    var hue: Double = 0
    var gamma: Double = 1
    var sharpness: Double = 0

    static let defaults = ImageAdjustmentSettings()

    mutating func reset() {
        self = .defaults
    }
}

struct CalibrationProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var unit: MeasurementUnit
    var pixelsPerUnit: Double
    var cameraIdentity: String
    var resolution: String
    var zoomProfile: String
}

struct AnnotationPoint: Codable, Hashable {
    var x: Double
    var y: Double

    init(_ point: CGPoint, in size: CGSize) {
        if size.width > 0, size.height > 0 {
            x = point.x / size.width
            y = point.y / size.height
        } else {
            x = 0
            y = 0
        }
    }

    func point(in size: CGSize) -> CGPoint {
        CGPoint(x: x * size.width, y: y * size.height)
    }
}

struct AnnotationColor: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let yellow = AnnotationColor(red: 1, green: 0.8, blue: 0, alpha: 1)
}

struct CanvasAnnotation: Codable, Identifiable, Hashable {
    static let defaultTextFontSize = 18.0
    static let defaultAngleFontSize = 13.0

    var id = UUID()
    var tool: AnnotationTool
    var points: [AnnotationPoint]
    var text: String?
    var polygonSides: Int?
    var textFontSize: Double?
    var textColor: AnnotationColor?
    var textIsAutomatic: Bool?
    var created = Date()

    var supportsEditableText: Bool {
        tool == .text || tool == .angle
    }

    var defaultText: String {
        switch tool {
        case .angle:
            return "angle"
        case .text:
            return "Label"
        default:
            return ""
        }
    }

    var effectiveText: String {
        guard let text, !text.isEmpty else { return defaultText }
        return text
    }

    var usesAutomaticText: Bool {
        textIsAutomatic ?? (tool == .angle && (text == nil || text == "angle"))
    }

    var defaultFontSize: Double {
        tool == .angle ? Self.defaultAngleFontSize : Self.defaultTextFontSize
    }

    var effectiveTextFontSize: Double {
        textFontSize ?? defaultFontSize
    }

    var effectiveTextColor: AnnotationColor {
        textColor ?? .yellow
    }

    static func lineAngleText(from start: CGPoint, to end: CGPoint) -> String {
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard dx != 0 || dy != 0 else { return "0°" }

        var degrees = atan2(dy, dx) * 180 / CGFloat.pi
        degrees = degrees.truncatingRemainder(dividingBy: 180)
        if degrees < 0 {
            degrees += 180
        }

        let roundedDegrees = Int(degrees.rounded())
        return "\(roundedDegrees == 180 ? 0 : roundedDegrees)°"
    }
}

enum SessionCaptureKind: Hashable {
    case snapshot
    case recording
}

struct SessionCapture: Identifiable, Hashable {
    var id = UUID()
    var imageURL: URL
    var sidecarURL: URL?
    var created: Date
    var deviceName: String
    var resolution: String
    var kind: SessionCaptureKind = .snapshot
}

struct CaptureSidecar: Codable {
    struct Device: Codable {
        var name: String
        var identity: String
    }

    struct Resolution: Codable {
        var width: Int32
        var height: Int32
        var frameRate: Double
    }

    var image: String
    var created: Date
    var device: Device
    var resolution: Resolution?
    var calibration: CalibrationProfile?
    var adjustments: ImageAdjustmentSettings
    var annotations: [CanvasAnnotation]
}
