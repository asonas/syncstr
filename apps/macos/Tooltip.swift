import AppKit
import SwiftUI
import os

extension View {
    func syncstrTooltips() -> some View { modifier(TooltipRoot()) }

    func syncstrHelp(_ text: String, detail: Bool = false) -> some View {
        modifier(TooltipTarget(text: text, detail: detail))
    }
}

// Only this stable reference travels through SwiftUI. Pointer events mutate the
// overlay directly, without publishing position or text to the library tree.
@MainActor
private final class TooltipHost {
    weak var overlay: TooltipOverlay?
}

private extension EnvironmentValues {
    @Entry var tooltipHost: TooltipHost?
}

private struct TooltipRoot: ViewModifier {
    @State private var host = TooltipHost()

    func body(content: Content) -> some View {
        content.environment(\.tooltipHost, host)
            .overlay {
                TooltipLayer(host: host)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct TooltipLayer: NSViewRepresentable {
    let host: TooltipHost

    func makeNSView(context: Context) -> TooltipOverlay {
        let overlay = TooltipOverlay(frame: .zero)
        host.overlay = overlay
        return overlay
    }

    func updateNSView(_ overlay: TooltipOverlay, context: Context) {
        overlay.reduceMotion = context.environment.accessibilityReduceMotion
    }
}

private struct TooltipTarget: ViewModifier {
    let text: String
    let detail: Bool
    @Environment(\.tooltipHost) private var host
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .accessibilityHint(Text(verbatim: text))
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    guard let overlay = host?.overlay, overlay.window?.isKeyWindow == true,
                          NSEvent.pressedMouseButtons == 0 else { return }
                    overlay.hover(id, text: text, detail: detail, at: NSEvent.mouseLocation)
                case .ended: host?.overlay?.leave(id)
                }
            }
            .onChange(of: text) { host?.overlay?.update(id, text: text) }
            .onDisappear { host?.overlay?.leave(id) }
    }
}

struct TooltipSession {
    static let delay: Duration = .milliseconds(450)
    static let bridge: Duration = .milliseconds(90)
    static let grace: Duration = .milliseconds(1500)

    enum Action: Equatable { case schedule(Duration), show, replace, move, cancel, none }

    private(set) var target: UUID?
    private(set) var visible = false
    private var warmUntil: ContinuousClock.Instant?

    mutating func enter(_ id: UUID, at now: ContinuousClock.Instant) -> Action {
        if target == id { return visible ? .move : .none }
        target = id
        if visible { return .replace }
        if let warmUntil, now < warmUntil {
            visible = true
            return .show
        }
        return .schedule(Self.delay)
    }

    mutating func leave(_ id: UUID, at now: ContinuousClock.Instant) -> Action {
        guard target == id else { return .none }
        target = nil
        guard visible else { return .cancel }
        warmUntil = now + Self.grace
        return .schedule(Self.bridge)
    }

    mutating func timeout() {
        visible = target != nil
    }
}

// A single non-interactive surface per SwiftUI root, including Settings and sheets.
final class TooltipOverlay: NSView {
    private static let signposter = OSSignposter(subsystem: "Syncstr", category: "Tooltips")
    var magnetic = ProcessInfo.processInfo.environment["SYNCSTR_TOOLTIP_MAGNETIC"] == "1"
    private static let travel: CGFloat = 4
    private let bubble = NSVisualEffectView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var lastLimit = NSSize.zero
    private var session = TooltipSession()
    private var pointer = NSPoint.zero
    private var text = ""
    private var detail = false
    private var timer: Task<Void, Never>?
    private var monitor: Any?
    var reduceMotion = false {
        didSet { if reduceMotion { bubble.layer?.removeAnimation(forKey: "snap") } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        bubble.isHidden = true
        bubble.material = .toolTip
        bubble.blendingMode = .withinWindow
        bubble.state = .active
        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = 6
        bubble.layer?.masksToBounds = true
        label.font = .toolTipsFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .labelColor
        label.isSelectable = false
        label.lineBreakMode = .byCharWrapping
        bubble.addSubview(label)
        addSubview(bubble)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dismiss()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            if event.window === self?.window { self?.dismiss() }
            return event
        }
    }

    func hover(_ id: UUID, text: String, detail: Bool, at pointer: NSPoint) {
        guard !text.isEmpty else { return }
        // A save failure inside a track has more specific help than its parent row.
        guard !self.detail || detail || session.target == nil else { return }
        self.detail = detail
        self.pointer = pointer
        self.text = text
        perform(session.enter(id, at: .now))
    }

    func update(_ id: UUID, text: String) {
        guard session.target == id else { return }
        self.text = text
        if session.visible { present() }
    }

    func leave(_ id: UUID) {
        perform(session.leave(id, at: .now))
    }

    private func perform(_ action: TooltipSession.Action) {
        switch action {
        case .none: return
        case .move: present()
        case .cancel: timer?.cancel()
        case .schedule(let duration):
            timer?.cancel()
            timer = Task { [weak self] in
                try? await Task.sleep(for: duration)
                guard !Task.isCancelled, let self else { return }
                session.timeout()
                if session.visible { present() }
                else { bubble.isHidden = true }
            }
        case .show, .replace:
            let interval = Self.signposter.beginInterval("Tooltip switch")
            timer?.cancel()
            present(switching: action == .replace)
            Self.signposter.endInterval("Tooltip switch", interval)
        }
    }

    @objc private func dismiss() {
        timer?.cancel()
        bubble.isHidden = true
        session = TooltipSession()
    }

    static func origin(cursor: NSPoint, size: NSSize, in frame: NSRect) -> NSPoint {
        let x = cursor.x + 12 + size.width <= frame.maxX ? cursor.x + 12 : cursor.x - 12 - size.width
        let y = cursor.y - 18 - size.height >= frame.minY ? cursor.y - 18 - size.height : cursor.y + 18
        return NSPoint(x: max(frame.minX, min(x, frame.maxX - size.width)),
                       y: max(frame.minY, min(y, frame.maxY - size.height)))
    }

    private func present(switching: Bool = false) {
        guard let window else { return }
        let cursor = convert(window.convertPoint(fromScreen: pointer), from: nil)
        var available = bounds
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            available = available.intersection(convert(window.convertFromScreen(screen.visibleFrame), from: nil))
        }
        display(text, at: cursor, in: available, switching: switching)
    }

    private func display(_ text: String, at cursor: NSPoint, in available: NSRect, switching: Bool) {
        let safe = available.insetBy(dx: Self.travel, dy: Self.travel)
        guard safe.width > 16, safe.height > 10 else { bubble.isHidden = true; return }
        let limit = NSSize(width: min(360, safe.width - 16), height: safe.height - 10)
        if label.stringValue != text || limit != lastLimit {
            lastLimit = limit
            label.stringValue = text
            let measured = label.cell?.cellSize(forBounds: NSRect(origin: .zero, size: limit)) ?? limit
            label.frame = NSRect(x: 8, y: 5, width: min(limit.width, ceil(measured.width)),
                                 height: min(limit.height, ceil(measured.height)))
        }
        let size = NSSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let origin = Self.origin(cursor: cursor, size: size, in: safe)
        let previous = bubble.frame.origin
        bubble.frame = NSRect(origin: origin, size: size)
        if bubble.isHidden {
            bubble.layer?.removeAnimation(forKey: "snap")
            bubble.isHidden = false
        } else if switching {
            bubble.layer?.removeAnimation(forKey: "snap")
            if magnetic && !reduceMotion { snap(from: previous, to: origin) }
        }
    }

    private func snap(from previous: NSPoint, to current: NSPoint) {
        let dx = previous.x - current.x, dy = previous.y - current.y
        let scale = Self.travel / max(Self.travel, hypot(dx, dy))
        let spring = CASpringAnimation(keyPath: "position")
        spring.isAdditive = true
        spring.fromValue = NSValue(point: NSPoint(x: dx * scale, y: dy * scale))
        spring.toValue = NSValue(point: .zero)
        spring.stiffness = 3600
        spring.damping = 120
        spring.duration = 0.12
        bubble.layer?.add(spring, forKey: "snap")
    }
}
