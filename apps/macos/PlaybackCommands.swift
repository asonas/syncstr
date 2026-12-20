import SwiftUI
#if os(macOS)
import AppKit
#endif

extension FocusedValues {
    @Entry var showingNowPlaying: Binding<Bool>?
}

struct PlaybackCommands: Commands {
    @FocusedBinding(\.showingNowPlaying) private var showingNowPlaying
    @FocusedObject private var library: Library?

    var body: some Commands {
        CommandMenu("Controls") {
            Button(library?.playbackAction ?? String(localized: "Play")) {
                library?.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(library?.current == nil)
            Button("Next Track") { library?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(library?.canGoNext != true)
            Button("Previous Track") { library?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(library?.canGoPrevious != true)
            Button("Toggle Shuffle") {
                if let library { library.setShuffle(!library.shuffled) }
            }
            .keyboardShortcut(.space, modifiers: .option)
            .disabled(library?.connected != true)
            Button("Go to Current Song") {
#if os(macOS)
                NSApp.keyWindow?.makeFirstResponder(nil)
#endif
                showingNowPlaying = true
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(library?.current == nil)
            Divider()
            Button("Increase Volume") {
                if let library { library.setVolume((library.volume * 100 + 10).rounded() / 100) }
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(library == nil || library?.volume == 1)
            Button("Decrease Volume") {
                if let library { library.setVolume((library.volume * 100 - 10).rounded() / 100) }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(library == nil || library?.volume == 0)
            Button("Set Volume to Maximum") { library?.setVolume(1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                .disabled(library == nil || library?.volume == 1)
            Button("Set Volume to Minimum") { library?.setVolume(0) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                .disabled(library == nil || library?.volume == 0)
            Divider()
            Toggle("Shuffle", isOn: Binding(
                get: { library?.shuffled ?? false },
                set: { library?.setShuffle($0) }
            ))
            .disabled(library?.connected != true)
            Picker("Repeat", selection: Binding(
                get: { library?.repeatMode ?? .off },
                set: { library?.repeatMode = $0 }
            )) {
                ForEach(PlaybackRepeat.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .disabled(library?.connected != true)
            Divider()
            Button("Back") {
#if os(macOS)
                NSApp.keyWindow?.makeFirstResponder(nil)
#endif
                showingNowPlaying = false
            }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(showingNowPlaying != true)
        }
    }
}
