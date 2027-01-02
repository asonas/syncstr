import AppKit
import Testing

@MainActor
struct TooltipTests {
    @Test
    func delayBelongsToTheFirstTargetThatStaysHovered() {
        var session = TooltipSession()
        let a = UUID(), b = UUID()
        let start = ContinuousClock.now
        #expect(session.enter(a, at: start) == .schedule(.milliseconds(450)))
        #expect(session.enter(a, at: start + .milliseconds(200)) == .none)
        #expect(session.leave(a, at: start + .milliseconds(250)) == .cancel)
        #expect(session.enter(b, at: start + .milliseconds(300)) == .schedule(.milliseconds(450)))
        #expect(!session.visible)
        session.timeout()
        #expect(session.enter(b, at: start + .seconds(1)) == .move)
        #expect(session.enter(a, at: start + .seconds(3)) == .replace)
        #expect(session.leave(b, at: start + .seconds(3)) == .none)
        #expect(session.visible && session.target == a)
    }

    @Test
    func gapsHoldTheBubbleAndTheGracePeriodStartsOnExit() {
        var session = TooltipSession()
        let a = UUID(), b = UUID()
        let start = ContinuousClock.now
        _ = session.enter(a, at: start)
        session.timeout()
        let exit = start + .seconds(10)
        #expect(session.leave(a, at: exit) == .schedule(.milliseconds(90)))
        #expect(session.visible)
        #expect(session.enter(b, at: exit + .milliseconds(50)) == .replace)
        _ = session.leave(b, at: exit + .milliseconds(100))
        session.timeout()
        #expect(!session.visible)
        #expect(session.enter(a, at: exit + .milliseconds(1599)) == .show)
        _ = session.leave(a, at: exit + .seconds(2))
        session.timeout()
        #expect(session.enter(b, at: exit + .milliseconds(3500)) == .schedule(.milliseconds(450)))
    }

    @Test
    func positioningFlipsBothAxesAndClampsInsideTheVisibleWindow() {
        let bounds = NSRect(x: 100, y: 30, width: 400, height: 240)
        let size = NSSize(width: 120, height: 36)
        #expect(TooltipOverlay.origin(cursor: NSPoint(x: 120, y: 250), size: size, in: bounds)
                == NSPoint(x: 132, y: 196))
        #expect(TooltipOverlay.origin(cursor: NSPoint(x: 495, y: 32), size: size, in: bounds)
                == NSPoint(x: 363, y: 50))
        #expect(TooltipOverlay.origin(cursor: NSPoint(x: 280, y: 124), size: bounds.size, in: bounds)
                == bounds.origin)
    }

    @Test
    func liveOverlayReusesItsLabelAndHonorsReduceMotion() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.center()
        let overlay = TooltipOverlay(frame: frame)
        window.contentView = overlay
        let bubble = try #require(overlay.subviews.first as? NSVisualEffectView)
        let label = try #require(bubble.subviews.first as? NSTextField)
        let a = UUID(), b = UUID()
        let p = window.convertPoint(toScreen: NSPoint(x: 100, y: 120))
        let q = window.convertPoint(toScreen: NSPoint(x: 620, y: 20))
        overlay.magnetic = true
        let entered = ContinuousClock.now
        overlay.hover(a, text: "First", detail: false, at: p)
        #expect(bubble.isHidden)
        for _ in 0..<1000 where bubble.isHidden { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!bubble.isHidden)
        #expect(entered.duration(to: .now) >= TooltipSession.delay)
        let firstHeight = bubble.frame.height
        overlay.leave(a)
        let title = String(repeating: "夜空の向こう", count: 10) + "\nArtist"
        overlay.hover(b, text: title, detail: false, at: q)
        #expect(label.stringValue == title)
        #expect(bubble.frame.height > firstHeight)
        #expect(frame.contains(bubble.frame))
        #expect(bubble.layer?.animation(forKey: "snap") != nil)
        overlay.reduceMotion = true
        #expect(bubble.layer?.animation(forKey: "snap") == nil)
        overlay.hover(a, text: "Back", detail: false, at: p)
        overlay.leave(b)
        try await Task.sleep(for: .milliseconds(140))
        #expect(bubble.layer?.animation(forKey: "snap") == nil)
        #expect(overlay.subviews.count == 1 && !bubble.isHidden)
        #expect(overlay.hitTest(bubble.frame.origin) == nil)
        #expect(label.stringValue == "Back")
        overlay.update(a, text: "Updated")
        #expect(label.stringValue == "Updated")
        let exited = ContinuousClock.now
        overlay.leave(a)
        for _ in 0..<1000 where !bubble.isHidden { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bubble.isHidden)
        #expect(exited.duration(to: .now) >= TooltipSession.bridge)
    }
}
