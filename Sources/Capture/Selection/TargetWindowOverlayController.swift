import AppKit
import SwiftUI

/// Transparent, non-activating panel that highlights a targeted window and hosts
/// the smartly positioned outside quick-action toolbar.
/// `sharingType = .none` ensures ScreenCaptureKit never captures this chrome.
final class TargetWindowPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sharingType = .none
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Actions offered on the outside toolbar around the highlighted target window.
enum TargetWindowAction {
    case screenshotWindow
    case screenshotSelection
    case recordWindow
    case recordSelection
    case cancel
}

/// Presents a live highlight frame around a specific window (identified by
/// `CGWindowID`) plus an adaptive quick-action toolbar placed outside the window
/// on whichever side (bottom, top, right, or left) has room.
@MainActor
final class TargetWindowOverlayController {
    static var current: TargetWindowOverlayController?

    private var panel: TargetWindowPanel?
    private var keyMonitor: Any?
    private let completion: (TargetWindowAction) -> Void
    private var finished = false

    private init(completion: @escaping (TargetWindowAction) -> Void) {
        self.completion = completion
    }

    static func show(window: WindowInfo, completion: @escaping (TargetWindowAction) -> Void) {
        if let existing = current {
            existing.finish(.cancel)
        }
        let controller = TargetWindowOverlayController(completion: completion)
        current = controller
        controller.present(window: window)
    }

    static func dismissIfVisible() {
        current?.finish(.cancel)
    }

    private func present(window: WindowInfo) {
        let appKitFrame = window.appKitFrame
        let screen = NSScreen.screens.first { $0.frame.intersects(appKitFrame) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]

        let horizontalSize = NSSize(width: 424, height: 64)
        let verticalSize = NSSize(width: 96, height: 306)
        let placement = ToolbarPlacement.compute(
            windowFrame: appKitFrame,
            visibleFrame: screen.visibleFrame,
            horizontalSize: horizontalSize,
            verticalSize: verticalSize
        )

        let p = TargetWindowPanel(screen: screen)
        let view = TargetWindowOverlayView(
            screen: screen,
            windowInfo: window,
            placement: placement,
            onAction: { [weak self] action in
                self?.finish(action)
            }
        )
        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        p.makeKey()
        panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.finish(.cancel)
                return nil
            case 36, 76: // Return
                self.finish(.screenshotWindow)
                return nil
            default:
                let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
                switch chars {
                case "w":
                    self.finish(.screenshotWindow)
                    return nil
                case "s":
                    self.finish(.screenshotSelection)
                    return nil
                case "r":
                    self.finish(.recordWindow)
                    return nil
                case "v":
                    self.finish(.recordSelection)
                    return nil
                default:
                    return event
                }
            }
        }
    }

    private func finish(_ action: TargetWindowAction) {
        guard !finished else { return }
        finished = true
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil

        let panel = self.panel
        self.panel = nil
        let completion = self.completion
        DispatchQueue.main.async {
            panel?.orderOut(nil)
            panel?.contentView = nil
            Self.current = nil
            completion(action)
        }
    }
}

private struct TargetWindowOverlayView: View {
    let screen: NSScreen
    let windowInfo: WindowInfo
    let placement: ToolbarPlacementResult
    let onAction: (TargetWindowAction) -> Void

    private var screenSize: CGSize { screen.frame.size }

    private func localRect(fromGlobal r: NSRect) -> CGRect {
        CGRect(
            x: r.minX - screen.frame.minX,
            y: screen.frame.maxY - r.maxY,
            width: r.width,
            height: r.height
        )
    }

    var body: some View {
        let winLocal = localRect(fromGlobal: windowInfo.appKitFrame)
        let barLocal = localRect(fromGlobal: placement.frame)

        ZStack(alignment: .topLeading) {
            // Subtle dim outside the target window; clicking backdrop cancels.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: screenSize))
                path.addRoundedRect(in: winLocal, cornerSize: CGSize(width: 12, height: 12))
            }
            .fill(Color.black.opacity(0.28), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .onTapGesture {
                onAction(.cancel)
            }

            // Crisp highlight glow around the target window.
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor, lineWidth: 2.5)
                .shadow(color: Color.accentColor.opacity(0.55), radius: 10)
                .frame(width: winLocal.width, height: winLocal.height)
                .offset(x: winLocal.minX, y: winLocal.minY)
                .allowsHitTesting(false)

            // Target badge along top edge of highlight (if room).
            if !windowInfo.ownerName.isEmpty {
                let badgeText = windowInfo.title.isEmpty
                    ? windowInfo.ownerName
                    : "\(windowInfo.ownerName) — \(windowInfo.title)"
                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.92), in: Capsule())
                    .frame(maxWidth: min(360, max(120, winLocal.width - 24)), alignment: .leading)
                    .offset(
                        x: max(10, winLocal.minX + 12),
                        y: winLocal.minY > 34 ? winLocal.minY - 28 : winLocal.minY + 10
                    )
                    .allowsHitTesting(false)
            }

            // Adaptive outside toolbar.
            toolbarContent
                .frame(width: barLocal.width, height: barLocal.height)
                .offset(x: barLocal.minX, y: barLocal.minY)
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var toolbarContent: some View {
        let buttons = Group {
            actionButton(
                symbol: "rectangle.dashed",
                title: "Record Area",
                tint: .red
            ) { onAction(.recordSelection) }

            actionButton(
                symbol: "record.circle.fill",
                title: "Record Win",
                tint: .red
            ) { onAction(.recordWindow) }

            actionButton(
                symbol: "viewfinder",
                title: "Snap Area",
                tint: .white
            ) { onAction(.screenshotSelection) }

            actionButton(
                symbol: "macwindow",
                title: "Snap Win",
                tint: .white
            ) { onAction(.screenshotWindow) }
        }

        if placement.edge.isVertical {
            VStack(spacing: 4) {
                buttons
                Divider().frame(width: 56)
                cancelButton
            }
            .padding(6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.38), radius: 16, y: 6)
        } else {
            HStack(spacing: 4) {
                buttons
                Divider().frame(height: 28)
                cancelButton
            }
            .padding(6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.38), radius: 16, y: 6)
        }
    }

    private func actionButton(
        symbol: String,
        title: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .frame(width: 82, height: 48)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    private var cancelButton: some View {
        Button(action: { onAction(.cancel) }) {
            VStack(spacing: 3) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text("Esc")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(width: placement.edge.isVertical ? 82 : 44, height: placement.edge.isVertical ? 38 : 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
