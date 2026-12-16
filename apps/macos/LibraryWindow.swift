import SwiftUI

/// The library owns its window list so relaunch works even when the system closes
/// windows on quit. An explicit window request never replays the launch session.
struct LibraryWindow: View {
    let library: Library
    @Binding var id: UUID?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let id {
                LibraryView(library: library, windowID: id)
                    .background(WindowFrame(id: id))
            } else {
                Color.clear.frame(minWidth: 640, minHeight: 560)
            }
        }
        .onAppear {
            let saved = LibraryWindows.shared.takeLaunchWindows()
            guard id == nil else { return }
            id = saved.first ?? UUID()
            for other in saved.dropFirst() { openWindow(value: other) }
        }
    }
}

private struct WindowFrame: NSViewRepresentable {
    let id: UUID

    func makeNSView(context: Context) -> FrameObserver { FrameObserver(id: id) }
    func updateNSView(_ view: FrameObserver, context: Context) {}

    final class FrameObserver: NSView {
        let id: UUID
        private var name: String { "libraryFrame.v1." + id.uuidString }
        private var ready = false

        init(id: UUID) {
            self.id = id
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            let events = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                          NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification,
                          NSWindow.willCloseNotification]
            for event in events { notifications.removeObserver(self, name: event, object: nil) }
            notifications.removeObserver(self, name: NSApplication.willTerminateNotification, object: nil)
            ready = false
            guard let window else { return }
            LibraryWindows.shared.record(id, focused: window.isKeyWindow)
            for notification in events {
                notifications.addObserver(self, selector: #selector(changed), name: notification, object: window)
            }
            notifications.addObserver(self, selector: #selector(quitting),
                                      name: NSApplication.willTerminateNotification, object: nil)
            // Let SwiftUI finish its initial placement before applying AppKit's saved frame.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window === self.window else { return }
                if let frame = UserDefaults.standard.string(forKey: self.name) {
                    window.setFrame(from: frame)
                }
                self.ready = true
            }
        }

        // AppKit also closes windows when quitting. Only an explicit close should forget one.
        @objc private func quitting() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        }

        @objc private func changed(_ notification: Notification) {
            guard let window else { return }
            if notification.name == NSWindow.willCloseNotification {
                LibraryWindows.shared.close(id)
                UserDefaults.standard.removeObject(forKey: name)
                ready = false
                return
            }
            if notification.name == NSWindow.didBecomeKeyNotification {
                LibraryWindows.shared.record(id, focused: true)
            }
            guard ready, !window.inLiveResize, !window.styleMask.contains(.fullScreen) else { return }
            UserDefaults.standard.set(window.frameDescriptor, forKey: name)
        }
    }
}
