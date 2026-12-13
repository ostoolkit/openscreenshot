import AppKit
import Foundation

/// Action requested by an external `openscreenshot://` URL.
enum ExternalCaptureAction: String {
    case targetWindow = "target-window"
    case captureWindow = "capture-window"
    case recordWindow = "record-window"
}

/// Parsed external capture request delivered via `openscreenshot://...`.
struct ExternalCaptureRequest: Equatable {
    let action: ExternalCaptureAction
    let windowID: CGWindowID
    let sessionID: String?
    let outputDir: URL?
    let callbackURL: URL?
    let countdownOverride: Int?
    let suppressOverlay: Bool

    static func parse(_ url: URL) -> ExternalCaptureRequest? {
        guard url.scheme?.lowercased() == "openscreenshot" else { return nil }
        let hostOrPath = (url.host ?? "").isEmpty
            ? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            : (url.host ?? "")
        guard let action = ExternalCaptureAction(rawValue: hostOrPath.lowercased()) else {
            return nil
        }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = comps?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name.lowercased() }?.value
        }

        guard let rawWid = value("windowId") ?? value("window_id"),
              let widNum = UInt32(rawWid),
              widNum != 0 else {
            return nil
        }

        let sessionID = value("session").flatMap { $0.isEmpty ? nil : $0 }
        let outputDir = value("out").flatMap { raw -> URL? in
            guard !raw.isEmpty else { return nil }
            if raw.hasPrefix("file://"), let fileURL = URL(string: raw) {
                return fileURL
            }
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        let callbackURL = value("callback").flatMap { URL(string: $0) }
        let countdownOverride = value("countdown").flatMap { Int($0) }
        let suppressOverlay: Bool = {
            if let raw = value("suppressOverlay") ?? value("suppress_overlay") {
                return raw == "1" || raw.lowercased() == "true"
            }
            return callbackURL != nil
        }()

        return ExternalCaptureRequest(
            action: action,
            windowID: CGWindowID(widNum),
            sessionID: sessionID,
            outputDir: outputDir,
            callbackURL: callbackURL,
            countdownOverride: countdownOverride,
            suppressOverlay: suppressOverlay
        )
    }

    /// Build the callback URL appending capture status, file path, and kind.
    func buildCallbackURL(status: String, file: URL? = nil, kind: CaptureKind? = nil) -> URL? {
        guard let callbackURL,
              var comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = comps.queryItems ?? []
        if let sessionID, !items.contains(where: { $0.name == "session" }) {
            items.append(URLQueryItem(name: "session", value: sessionID))
        }
        items.append(URLQueryItem(name: "status", value: status))
        if let file {
            items.append(URLQueryItem(name: "file", value: file.path))
        }
        if let kind {
            items.append(URLQueryItem(name: "kind", value: kind.rawValue))
        }
        comps.queryItems = items
        return comps.url
    }
}

/// Outer edge chosen for the Target Window floating toolbar.
enum ToolbarEdge: Equatable {
    case bottom
    case top
    case right
    case left
    case insetBottom

    var isVertical: Bool {
        self == .left || self == .right
    }
}

struct ToolbarPlacementResult: Equatable {
    let edge: ToolbarEdge
    /// Frame in global AppKit coordinates (bottom-left origin).
    let frame: NSRect
}

/// Computes the cleanest outside position (bottom, top, right, or left) for a
/// floating toolbar around a highlighted window within a screen's visible frame.
enum ToolbarPlacement {
    static func compute(
        windowFrame: NSRect,
        visibleFrame: NSRect,
        horizontalSize: NSSize,
        verticalSize: NSSize,
        gap: CGFloat = 14,
        screenMargin: CGFloat = 10
    ) -> ToolbarPlacementResult {
        let safeVisible = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let clampedWindow = windowFrame.intersection(visibleFrame)
        let anchor = clampedWindow.isEmpty ? windowFrame : clampedWindow

        let bottomSpace = anchor.minY - safeVisible.minY
        let topSpace = safeVisible.maxY - anchor.maxY
        let rightSpace = safeVisible.maxX - anchor.maxX
        let leftSpace = anchor.minX - safeVisible.minX

        let neededH = horizontalSize.height + gap
        let neededW = verticalSize.width + gap

        let chosenEdge: ToolbarEdge
        if bottomSpace >= neededH {
            chosenEdge = .bottom
        } else if topSpace >= neededH {
            chosenEdge = .top
        } else if rightSpace >= neededW && rightSpace >= leftSpace {
            chosenEdge = .right
        } else if leftSpace >= neededW {
            chosenEdge = .left
        } else {
            // None of the four edges fit with full clearance; if at least one
            // edge has partial room (>= 48pt), use the roomiest outside edge,
            // otherwise float cleanly inset at the bottom of the window.
            let candidates: [(ToolbarEdge, CGFloat)] = [
                (.bottom, bottomSpace - horizontalSize.height),
                (.top, topSpace - horizontalSize.height),
                (.right, rightSpace - verticalSize.width),
                (.left, leftSpace - verticalSize.width),
            ]
            if let best = candidates.max(by: { $0.1 < $1.1 }), best.1 >= 0 {
                chosenEdge = best.0
            } else {
                chosenEdge = .insetBottom
            }
        }

        let size = chosenEdge.isVertical ? verticalSize : horizontalSize
        var origin: NSPoint

        switch chosenEdge {
        case .bottom:
            origin = NSPoint(
                x: anchor.midX - size.width / 2,
                y: anchor.minY - gap - size.height
            )
        case .top:
            origin = NSPoint(
                x: anchor.midX - size.width / 2,
                y: anchor.maxY + gap
            )
        case .right:
            origin = NSPoint(
                x: anchor.maxX + gap,
                y: anchor.midY - size.height / 2
            )
        case .left:
            origin = NSPoint(
                x: anchor.minX - gap - size.width,
                y: anchor.midY - size.height / 2
            )
        case .insetBottom:
            origin = NSPoint(
                x: anchor.midX - size.width / 2,
                y: anchor.minY + 18
            )
        }

        // Clamp strictly inside safeVisible so the toolbar never clips off screen.
        let maxX = max(safeVisible.minX, safeVisible.maxX - size.width)
        let maxY = max(safeVisible.minY, safeVisible.maxY - size.height)
        origin.x = min(max(origin.x, safeVisible.minX), maxX)
        origin.y = min(max(origin.y, safeVisible.minY), maxY)

        return ToolbarPlacementResult(
            edge: chosenEdge,
            frame: NSRect(origin: origin, size: size)
        )
    }
}
