import AVFoundation
import SwiftUI

struct PlayerControls: View {
    @ObservedObject var playback: Playback
    let title: String
    let fullScreen: Bool
    let back: () -> Void
    let toggleFullScreen: () -> Void
    @State private var scrub: Double?
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(timeLabel(scrub ?? playback.position)).frame(minWidth: 35, alignment: .leading)
                Slider(value: Binding(get: { min(max(1, playback.duration), scrub ?? playback.position) },
                                      set: changePosition),
                       in: 0...max(1, playback.duration), onEditingChanged: editPosition)
                    .accessibilityLabel("Position de lecture")
                    .accessibilityValue(timeLabel(scrub ?? playback.position))
                    .disabled(playback.seekLimit <= 0 || playback.finished)
                Text(timeLabel(playback.duration)).frame(minWidth: 35, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            HStack(spacing: 5) {
                iconButton("Revenir à la fiche", "chevron.left", action: back)
                iconButton("Reculer de 10 secondes", "gobackward.10") { skip(-10) }
                    .disabled(playback.seekLimit <= 0 || playback.finished)
                iconButton(playback.playing || playback.waiting ? "Mettre en pause" : "Lire",
                           playback.playing || playback.waiting ? "pause.fill" : "play.fill",
                           action: playback.togglePlayback)
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(playback.finished || playback.error != nil)
                iconButton("Avancer de 10 secondes", "goforward.10") { skip(10) }
                    .disabled(playback.seekLimit <= 0 || playback.finished)
                Text(title).lineLimit(1).font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .layoutPriority(-1)
                iconButton(playback.muted ? "Rétablir le son" : "Couper le son",
                           playback.muted || playback.volume == 0 ? "speaker.slash" : "speaker.wave.2", action: playback.toggleMute)
                Slider(value: Binding(get: { playback.muted ? 0 : playback.volume }, set: playback.setVolume))
                    .frame(width: 64).accessibilityLabel("Volume")
                if playback.hasSidecar || !playback.captionTracks.isEmpty || playback.audioTracks.count > 1 {
                    tracks
                }
                iconButton(fullScreen ? "Quitter le plein écran" : "Plein écran",
                           fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           action: toggleFullScreen)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 8)
        .background(fullScreen ? Color.black.opacity(0.92) : CinemaPalette.panel)
        .overlay(alignment: .top) { Rectangle().fill(CinemaPalette.line).frame(height: 1) }
        .onDisappear { scrub = nil }
    }

    private var tracks: some View {
        Menu {
            if playback.hasSidecar || !playback.captionTracks.isEmpty {
                Section("Sous-titres") {
                    Button {
                        if playback.subtitlesEnabled { playback.toggleSubtitles() }
                        playback.selectTrack(nil, captions: true)
                    } label: {
                        let enabled = playback.subtitlesEnabled || playback.captionTracks.contains { playback.isTrackSelected($0, captions: true) }
                        Label("Désactivés", systemImage: enabled ? "circle" : "checkmark")
                    }
                    if playback.hasSidecar {
                        Button {
                            playback.selectTrack(nil, captions: true)
                            if !playback.subtitlesEnabled { playback.toggleSubtitles() }
                        } label: { Label("Sous-titres du fichier", systemImage: playback.subtitlesEnabled ? "checkmark" : "circle") }
                    }
                    ForEach(playback.captionTracks.indices, id: \.self) { index in
                        track(playback.captionTracks[index], captions: true)
                    }
                }
            }
            if playback.audioTracks.count > 1 {
                Section("Piste audio") {
                    ForEach(playback.audioTracks.indices, id: \.self) { index in
                        track(playback.audioTracks[index], captions: false)
                    }
                }
            }
        } label: {
            Label("Audio et sous-titres", systemImage: "captions.bubble")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Audio et sous-titres")
    }

    private func track(_ option: AVMediaSelectionOption, captions: Bool) -> some View {
        Button { playback.selectTrack(option, captions: captions) } label: {
            Label(option.displayName, systemImage: playback.isTrackSelected(option, captions: captions) ? "checkmark" : "circle")
        }
    }

    private func skip(_ delta: Double) {
        Task { await playback.seek(playback.position + delta) }
    }

    private func editPosition(_ editing: Bool) {
        dragging = editing
        if !editing, let target = scrub { commitPosition(target) }
    }

    private func changePosition(_ target: Double) {
        scrub = min(target, playback.seekLimit)
        if !dragging, let scrub { commitPosition(scrub) }
    }

    private func commitPosition(_ target: Double) {
        Task {
            await playback.seek(target)
            if !dragging, scrub == target { scrub = nil }
        }
    }

    private func iconButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 29, height: 29).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func timeLabel(_ seconds: Double) -> String {
        let time = seconds.isFinite ? Int(min(864_000, max(0, seconds))) : 0
        if time >= 3_600 { return String(format: "%d:%02d:%02d", time / 3_600, time / 60 % 60, time % 60) }
        return String(format: "%d:%02d", time / 60, time % 60)
    }
}
