import SwiftUI

struct RegenIcon: View {
    let name: String
    var size: CGFloat = 24

    var body: some View {
        Image("regen-\(name)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct PhoneArtwork: View {
    let url: URL?
    var radius = ArtworkRadius.detail
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        MusicImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            PhoneStyle.carbon.overlay {
                GeometryReader { geometry in
                    RegenIcon(name: "music", size: min(48, geometry.size.width * 0.5))
                        .foregroundStyle(PhoneStyle.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay {
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(AppearanceColors.separator, lineWidth: 1 / displayScale)
        }
        .accessibilityHidden(true)
    }
}

struct PhoneNowPlaying: View {
    @ObservedObject var library: Library
    /// Whether the window, not the sheet, is wider than tall. The iPad sheet
    /// stays taller than wide even in a landscape window.
    var landscape = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var metadataSize = 20.0

    // Phone landscape has no design. Long credits there stay on one line
    // each so the transport remains on screen; VoiceOver reads them in full.
    private var short: Bool { verticalSizeClass == .compact && !dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        GeometryReader { geometry in
            if let track = library.current {
                // A wide window shows the queue beside the player. Narrow and
                // tall windows keep one column with the queue below.
                if geometry.size.width >= 700 && landscape
                    && !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        ScrollView {
                            deck(track, in: CGSize(width: geometry.size.width / 2, height: geometry.size.height))
                                .frame(maxWidth: 440).frame(maxWidth: .infinity)
                                .padding(.vertical, short ? 16 : 32)
                        }
                        .frame(width: geometry.size.width / 2)
                        Divider()
                        ScrollView { queue.padding(20) }
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            deck(track, in: geometry.size)
                            queue.padding(20)
                        }
                        .frame(maxWidth: 440).frame(maxWidth: .infinity)
                        .padding(.top, 64)
                        .padding(.bottom, 32)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label { Text("Choose a Song") } icon: { RegenIcon(name: "music", size: 48) }
                } description: {
                    Text("Choose music from your library or search.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(OfflineSaveRemoval(library: library))
        .background(PhoneStyle.graphite)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func deck(_ track: Track, in size: CGSize) -> some View {
        VStack(spacing: 0) {
            PhoneArtwork(url: track.coverArt.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.player)
                .frame(width: artworkSize(in: size))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).fontWeight(.bold)
                    Text(track.artist ?? String(localized: "Unknown Artist"))
                        .foregroundStyle(PhoneStyle.secondary)
                }
                .font(.system(size: metadataSize))
                .lineLimit(short ? 1 : nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if library.showsOfflineSaveControls {
                    Menu {
                        if library.isLocalCopyRemovalPending(track) {
                            Text("Waiting to Remove Saved Copy")
                        } else if let request = library.saveRequest(for: [track], scope: "track:" + track.id),
                           [.waiting, .wifi, .saving].contains(request.state) {
                            (request.state == .wifi ? Text("Waiting for Wi-Fi") : request.state == .saving ? Text("Saving") : Text("Waiting to Connect"))
                            Button(request.trackCount > 1 ? String(localized: "Cancel Album Save") : String(localized: "Cancel Save")) { library.transfer.cancelSave(request) }
                        } else if library.localFiles[track.id] == nil
                                    || library.saveRequest(for: [track], scope: "track:" + track.id)?.state == .failed {
                            if let request = library.saveRequest(for: [track], scope: "track:" + track.id), let failure = request.trackFailures[track.id] { Text(failure) }
                            Button(library.saveRequest(for: [track], scope: "track:" + track.id)?.state == .failed ? String(localized: "Retry Save") : String(localized: "Save to This Device")) {
                                Task { await library.transfer.requestSave([track], scope: "track:" + track.id) }
                            }
                        } else {
                            Text("Saved")
                        }
                        if library.canRemoveLocalCopy(track) && !library.isLocalCopyRemovalPending(track) {
                            Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = [track] }
                        }
                    } label: {
                        // The original SVG has a 3 pt transparent inset on its right.
                        RegenIcon(name: "dots")
                            .offset(x: 3)
                            .frame(width: 44, height: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Track Actions")
                }
            }
            .frame(minHeight: 52)
            .padding(.leading, 32)
            .padding(.trailing, 20)
            .padding(.bottom, 20)

            VStack(spacing: 8) {
                Slider(value: Binding(get: { min(library.position, max(library.duration, 1)) }, set: { library.seek(to: $0) }),
                       in: 0...max(library.duration, 1))
                    .sliderThumbVisibility(.hidden)
                    .tint(PhoneStyle.signal)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .frame(height: 6)
                    .disabled(!library.canSeek)
                    .accessibilityLabel("Playback Position")
                    .accessibilityValue("\(time(library.position)) / \(time(library.duration))")
                HStack {
                    Text(time(library.position))
                    Spacer()
                    Text("−\(time(max(0, library.duration - library.position)))")
                }
                .font(.caption).monospacedDigit().foregroundStyle(PhoneStyle.secondary)
            }
            .padding(.leading, 32)
            .padding(.trailing, 20)
            .padding(.bottom, short ? 16 : 32)

            transport
            HStack(spacing: 8) {
                RegenIcon(name: "volume", size: 22).foregroundStyle(PhoneStyle.secondary)
                Slider(value: Binding(
                    get: { library.volume }, set: { library.setVolume($0) }
                ), in: 0...1)
                    .tint(PhoneStyle.secondary)
                    .accessibilityLabel("Volume")
            }
            .frame(maxWidth: 280)
            .padding(.horizontal, 20)
            .padding(.top, short ? 16 : 32)
            if library.loading {
                ProgressView(library.playbackLoadingLabel).padding(.top, 16)
            }
            if let failure = library.playbackFailure {
                Text(failure).padding(.horizontal, 20).padding(.top, 16)
                Button("Try Again", action: library.resumePlayback).padding()
                if let id = library.failedDiagnosticID {
                    PlaybackDiagnosticCopyButton(attemptID: id, recorder: library.diagnostics).id(id)
                }
            }
        }
    }

    private var transport: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                shuffleButton
                Spacer(minLength: 8)
                previousButton
                Spacer(minLength: 8)
                toggleButton
                Spacer(minLength: 8)
                nextButton
                Spacer(minLength: 8)
                repeatButton
            }
            VStack(spacing: 16) {
                HStack(spacing: 32) { previousButton; toggleButton; nextButton }
                HStack(spacing: 32) { shuffleButton; repeatButton }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    private var previousButton: some View {
        Button { library.previous() } label: {
            RegenIcon(name: "filled-skip-back", size: 36).frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .disabled(!library.canGoPrevious).accessibilityLabel("Previous Track")
    }

    private var toggleButton: some View {
        Button { library.togglePlayback() } label: {
            RegenIcon(name: !library.loading && library.playing ? "filled-pause" : "filled-play", size: 48)
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(PhoneStyle.button, in: Circle())
                .contentShape(Circle())
        }
        .disabled(library.current == nil || library.loading)
        .accessibilityLabel(library.loading ? String(localized: "Play") : library.playbackAction)
        .accessibilityIdentifier("player-toggle")
    }

    private var nextButton: some View {
        Button { library.next() } label: {
            RegenIcon(name: "filled-skip-forward", size: 36).frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .disabled(!library.canGoNext).accessibilityLabel("Next Track")
    }

    private var shuffleButton: some View {
        Button { library.setShuffle(!library.shuffled) } label: {
            Image(systemName: "shuffle").font(.system(size: 18, weight: .medium))
                .foregroundStyle(library.shuffled ? PhoneStyle.signal : AppearanceColors.primary)
                .frame(width: 44, height: 44)
                .background(PhoneStyle.carbon, in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel("Shuffle")
        .accessibilityAddTraits(library.shuffled ? .isSelected : [])
        .accessibilityIdentifier("player-shuffle")
    }

    private var repeatButton: some View {
        Button { library.repeatMode = library.repeatMode.next } label: {
            RegenIcon(name: "repeat", size: 20)
                .foregroundStyle(library.repeatMode == .off ? AppearanceColors.primary : PhoneStyle.signal)
                .frame(width: 44, height: 44)
                .background(PhoneStyle.carbon, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if library.repeatMode == .one {
                        Text("1").font(.system(size: 11, weight: .bold)).foregroundStyle(PhoneStyle.signal)
                            .padding(.trailing, 6).padding(.top, 4)
                    }
                }
                .contentShape(Circle())
        }
        .accessibilityLabel("Repeat")
        .accessibilityValue(library.repeatMode.title)
        .accessibilityIdentifier("player-repeat")
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Playback Queue").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(library.queue.enumerated()), id: \.element.id) { index, queued in
                let current = library.current?.id == queued.id
                Button { library.play(queued) } label: {
                    HStack(spacing: 16) {
                        Group {
                            if current {
                                RegenIcon(name: library.playing ? "activity" : "filled-play", size: 20)
                            } else {
                                Text("\(index + 1)").font(.footnote).monospacedDigit()
                                    .foregroundStyle(PhoneStyle.secondary)
                            }
                        }
                        .frame(width: 24)
                        PhoneArtwork(url: queued.coverArt.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.queue)
                            .frame(width: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(queued.title).font(.subheadline.weight(.semibold))
                            Text(queued.artist ?? String(localized: "Unknown Artist")).font(.footnote)
                                .foregroundStyle(current ? Color.white : PhoneStyle.secondary)
                        }
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let duration = queued.duration {
                            Text(time(duration)).font(.footnote).monospacedDigit()
                                .foregroundStyle(current ? Color.white : PhoneStyle.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 58)
                    .foregroundStyle(current ? Color.white : AppearanceColors.primary)
                    .background(current ? PhoneStyle.button : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .bottom) {
                        if !current { Divider() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }

    private func artworkSize(in size: CGSize) -> CGFloat {
        min(max(0, size.width - 40), dynamicTypeSize.isAccessibilitySize ? 120 : min(362, max(96, size.height - 320)))
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(max(0, seconds))
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}
