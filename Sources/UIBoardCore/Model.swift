import CoreGraphics
import Foundation

public struct Mark: Equatable {
    public var rect: CGRect
    public var note: String
    public var frame: Int

    public init(rect: CGRect, note: String = "", frame: Int = 0) {
        self.rect = rect
        self.note = note
        self.frame = frame
    }

    public var isPin: Bool { rect.size == .zero }
}

public enum DeviceSource: String, Equatable, Sendable {
    case adb
    case ios
}

/// Android: `serial` is the adb serial, `model` the `model:` of `adb devices -l`.
/// iOS: `serial` is the ProductType ("iPhone12,1", empty if unknown), `model` the DeviceName; never the UDID.
public struct DeviceFacts: Equatable {
    public var serial: String
    public var model: String?
    public var densityDpi: Int?       // Android only
    public var activity: String?      // Android only
    public var hierarchyXML: Data?    // Android only
    public var source: DeviceSource
    public var scale: Double?         // iOS only: effective points-to-pixels factor, e.g. 2, 3, 2.88

    public init(
        serial: String,
        model: String? = nil,
        densityDpi: Int? = nil,
        activity: String? = nil,
        hierarchyXML: Data? = nil,
        source: DeviceSource = .adb,
        scale: Double? = nil
    ) {
        self.serial = serial
        self.model = model
        self.densityDpi = densityDpi
        self.activity = activity
        self.hierarchyXML = hierarchyXML
        self.source = source
        self.scale = scale
    }
}

public struct Frame {
    public var image: CGImage
    public var facts: DeviceFacts?

    public init(image: CGImage, facts: DeviceFacts? = nil) {
        self.image = image
        self.facts = facts
    }

    public var size: CGSize { CGSize(width: image.width, height: image.height) }

    public static func label(at index: Int) -> String {
        var n = index + 1
        var label = ""
        while n > 0 {
            n -= 1
            label = String(UnicodeScalar(UInt8(65 + n % 26))) + label
            n /= 26
        }
        return label
    }
}

public struct Review {
    public var frames: [Frame]
    public var marks: [Mark]
    public var refs: [CGImage]
    public var figmaURL: String

    public init(frames: [Frame], marks: [Mark] = [], refs: [CGImage] = [], figmaURL: String = "") {
        self.frames = frames
        self.marks = marks
        self.refs = refs
        self.figmaURL = figmaURL
    }

    public init(runtime: CGImage, facts: DeviceFacts? = nil, marks: [Mark] = [], refs: [CGImage] = [], figmaURL: String = "") {
        self.init(frames: [Frame(image: runtime, facts: facts)], marks: marks, refs: refs, figmaURL: figmaURL)
    }

    public var runtime: CGImage { frames[0].image }
    public var facts: DeviceFacts? { frames[0].facts }
    public var pixelSize: CGSize { frames[0].size }
}

public struct AdbDevice: Equatable, Identifiable {
    public var id: String
    public var model: String?
    public var state: String

    public init(id: String, model: String?, state: String) {
        self.id = id
        self.model = model
        self.state = state
    }

    public var isOnline: Bool { state == "device" }

    /// Why a device can't be captured, in plain words; nil when it can.
    public var statusHint: String? {
        switch state {
        case "device": nil
        case "unauthorized": "Unauthorized — tap “Allow USB debugging” on the phone."
        case "authorizing", "connecting": "Connecting — wait a moment and click Refresh."
        case "offline": "Offline — reconnect the USB cable or toggle USB debugging."
        case "recovery", "sideload", "bootloader", "rescue": "In \(state) mode — boot into Android normally to capture."
        case _ where state.hasPrefix("no permissions"): "No permissions — reconnect USB and allow USB debugging on the phone."
        default: "Device is \(state) — reconnect and try again."
        }
    }
}

public enum IOSDeviceState: Equatable, Sendable {
    case ready
    case developerModeDisabled
    case untrusted
    case unavailable(String)
}

public struct IOSDevice: Equatable, Identifiable, Sendable {
    public var id: String               // UDID: only for talking to the device, never exported
    public var name: String?            // DeviceName, e.g. "Carl’s iPhone"
    public var productType: String?     // e.g. "iPhone12,1"
    public var productVersion: String?  // e.g. "27.2"
    public var state: IOSDeviceState

    public init(id: String, name: String? = nil, productType: String? = nil, productVersion: String? = nil, state: IOSDeviceState) {
        self.id = id
        self.name = name
        self.productType = productType
        self.productVersion = productVersion
        self.state = state
    }

    public var isReady: Bool { state == .ready }

    /// Why a device can't be captured, in plain words; nil when it can.
    public var statusHint: String? {
        switch state {
        case .ready: nil
        case .developerModeDisabled: "Developer Mode is off — turn it on in Settings › Privacy & Security."
        case .untrusted: "Not trusted — unlock the iPhone and tap “Trust This Computer”."
        case let .unavailable(reason): "Unavailable — \(reason)"
        }
    }
}

public struct ViewHit: Equatable {
    public var resourceId: String
    public var className: String
    public var bounds: CGRect

    public init(resourceId: String, className: String, bounds: CGRect) {
        self.resourceId = resourceId
        self.className = className
        self.bounds = bounds
    }
}

public struct HistoryItem: Equatable, Identifiable {
    public var time: String
    public var dir: URL

    public init(time: String, dir: URL) {
        self.time = time
        self.dir = dir
    }

    public var id: URL { dir }
}

public struct HistoryDay: Equatable, Identifiable {
    public var date: String
    public var items: [HistoryItem]

    public init(date: String, items: [HistoryItem]) {
        self.date = date
        self.items = items
    }

    public var id: String { date }
}

public struct Release: Equatable {
    public var version: String
    public var page: URL
    public var asset: URL

    public init(version: String, page: URL, asset: URL) {
        self.version = version
        self.page = page
        self.asset = asset
    }
}

public enum Palette {
    public static let rgb: [UInt32] = [0xFF3B30, 0x0A84FF, 0xAF52DE, 0xFF9500, 0x34C759, 0xFF2D55]

    public static func rgb(at index: Int) -> UInt32 { rgb[index % rgb.count] }
}

/// What "Report a Problem…" sends: a snapshot of this Mac's diagnostics taken when the form opens, plus what the
/// user types. Everything that leaves the Mac goes through `redacted()` (home folder → `~`, iOS UDIDs → `<udid>`).
public struct ProblemReport: Codable, Equatable, Sendable {
    public let id: String            // 8 hex digits, for the user to quote
    public let time: Date
    public let app: String           // "uiboard", the VictoriaLogs stream
    public let installID: String
    public let appVersion: String
    public let system: String
    public let lastError: String?
    public let adb: String           // which adb UIBoard uses, every candidate's version, the running server's binary
    public let devices: String       // the device menu as the UI sees it, never a UDID
    public let log: String           // tail of the local diagnostic log
    public var description: String   // what happened, typed by the user
    public var name: String?
}

public enum UIBoardError: Error, Equatable, LocalizedError {
    case notImplemented
    case imageDecodeFailed
    case imageEncodeFailed
    case processFailed(status: Int32, stderr: String)
    case timeout(String)
    case exportFailed(String)
    case importFailed(String)
    case updateFailed(String)
    case toolInstallFailed(String)
    case iosScreenOff
    case iosDeveloperModeDisabled
    case iosUntrusted
    case iosCaptureFailed(String)
    case adbCaptureFailed(String)
    case reportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notImplemented: "Not implemented yet."
        case .imageDecodeFailed: "The image could not be decoded."
        case .imageEncodeFailed: "The image could not be encoded as PNG."
        case let .processFailed(status, stderr): "Command failed (\(status)): \(stderr)"
        case let .timeout(command): "Timed out: \(command)"
        case let .exportFailed(reason): "Export failed: \(reason)"
        case let .importFailed(reason): "Import failed: \(reason)"
        case let .updateFailed(reason): "Update failed: \(reason)"
        case let .toolInstallFailed(reason): "Download failed: \(reason)"
        case .iosScreenOff: "The iPhone screen is off. Wake and unlock it, then capture again."
        case .iosDeveloperModeDisabled: "Developer Mode is off on the iPhone. Turn it on in Settings › Privacy & Security › Developer Mode."
        case .iosUntrusted: "The iPhone doesn't trust this Mac yet. Unlock it and tap “Trust This Computer”."
        case let .iosCaptureFailed(reason): "iPhone capture failed: \(reason)"
        case let .adbCaptureFailed(reason): "Android capture failed: \(reason)"
        case let .reportFailed(reason): "Report failed: \(reason)"
        }
    }
}
