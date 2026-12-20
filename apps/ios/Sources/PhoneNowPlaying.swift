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
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(AppearanceColors.separator, lineWidth: 1 / displayScale)
        }
        .accessibilityHidden(true)
    }
}

struct PhoneNowPlaying: View {
    @ObservedObject var library: Library
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var metadataSize = 18.0

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                if let track = library.current {
                    VStack(spacing: 0) {
                        PhoneArtwork(url: track.coverArt.flatMap { library.artworkURL(for: $0) })
                            .frame(width: artworkSize(in: geometry.size))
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
                                .tint(.secondary)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .frame(height: 6)
                                .disabled(!library.canSeek)
                                .accessibilityLabel("Playback Position")
                                .accessibilityValue(Text(verbatim: "\(time(library.position)) / \(time(library.duration))"))
                            HStack {
                                Text(time(library.position))
                                Spacer()
                                Text(verbatim: "−\(time(max(0, library.duration - library.position)))")
                            }
                            .font(.caption).monospacedDigit().foregroundStyle(PhoneStyle.secondary)
                        }
                        .padding(.leading, 32)
                        .padding(.trailing, 20)
                        .padding(.bottom, 32)

                        HStack(spacing: 32) {
                            Button { library.previous() } label: {
                                RegenIcon(name: "filled-skip-back", size: 36).frame(width: 64, height: 64)
                                    .contentShape(Rectangle())
                            }
                            .disabled(!library.canGoPrevious).accessibilityLabel("Previous Track")
                            Button { library.togglePlayback() } label: {
                                RegenIcon(name: !library.loading && library.playing ? "filled-pause" : "filled-play", size: 48)
                                    .frame(width: 64, height: 64).contentShape(Rectangle())
                            }
                            .disabled(library.current == nil || library.loading)
                            .accessibilityLabel(library.loading ? String(localized: "Play") : library.playbackAction)
                            .accessibilityIdentifier("player-toggle")
                            Button { library.next() } label: {
                                RegenIcon(name: "filled-skip-forward", size: 36).frame(width: 64, height: 64)
                                    .contentShape(Rectangle())
                            }
                            .disabled(!library.canGoNext).accessibilityLabel("Next Track")
                        }
                        .buttonStyle(.plain)
                        VStack(spacing: 16) {
                            Toggle("Shuffle", isOn: Binding(
                                get: { library.shuffled }, set: { library.setShuffle($0) }
                            ))
                            Picker("Repeat", selection: $library.repeatMode) {
                                ForEach(PlaybackRepeat.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }.pickerStyle(.menu)
                            HStack(spacing: 8) {
                                Text("Volume")
                                Slider(value: Binding(
                                    get: { library.volume }, set: { library.setVolume($0) }
                                ), in: 0...1)
                                    .accessibilityLabel("Volume")
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 32)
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
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Playback Queue").font(.headline)
                            ForEach(library.queue) { queued in
                                Button { library.play(queued) } label: {
                                    HStack {
                                        Text(queued.title).frame(maxWidth: .infinity, alignment: .leading)
                                        if library.current?.id == queued.id { RegenIcon(name: "activity", size: 20) }
                                    }.frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(library.current?.id == queued.id ? .isSelected : [])
                            }
                        }.padding(20)
                    }
                    .padding(.top, 64)
                    .padding(.bottom, 32)
                } else {
                    ContentUnavailableView {
                        Label { Text("Choose a Song") } icon: { RegenIcon(name: "music", size: 48) }
                    } description: {
                        Text("Choose music from your library or search.")
                    }
                }
            }
        }
        .modifier(OfflineSaveRemoval(library: library))
        .background(PhoneStyle.graphite)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func artworkSize(in size: CGSize) -> CGFloat {
        min(max(0, size.width - 40), dynamicTypeSize.isAccessibilitySize ? 120 : max(120, size.height - 280))
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(max(0, seconds))
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}
