import AppKit
import CoreGraphics

/// A display in the current graphical session.
public struct CaptureDisplay: Identifiable, Sendable {
    /// The current ID to pass to ScreenCaptureKit.
    public let id: CGDirectDisplayID
    /// The system display UUID, when available. Use this to look up a display after reconnecting.
    public let persistentID: String?
    public let name: String
    public let bounds: CGRect
    public let isPrimary: Bool
    public let isMirrored: Bool
}

public enum CaptureDisplays {
    /// Lists the displays in the current graphical session without requesting recording access.
    @MainActor
    public static func connected() -> [CaptureDisplay] {
        let numberKey = NSDeviceDescriptionKey("NSScreenNumber")
        let primary = CGMainDisplayID()
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[numberKey] as? NSNumber else { return nil }
            let id = number.uint32Value
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            let persistentID = uuid.flatMap { CFUUIDCreateString(nil, $0) as String? }
            return CaptureDisplay(id: id, persistentID: persistentID,
                                  name: screen.localizedName, bounds: CGDisplayBounds(id),
                                  isPrimary: id == primary, isMirrored: CGDisplayIsInMirrorSet(id) != 0)
        }.sorted { $0.id < $1.id }
    }
}

@MainActor
public enum ScreenRecordingPermission {
    /// Checks the current process's access without prompting the user.
    public static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Returns true if permission is already granted or the request grants it.
    @discardableResult
    public static func request() -> Bool {
        isGranted || CGRequestScreenCaptureAccess()
    }
}
