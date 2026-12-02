import AppKit
import AVFoundation
import SwiftUI

@MainActor
enum PlayerKeyboard {
    static func handle(_ event: NSEvent, in window: NSWindow, model: CatalogueModel) -> Bool {
        guard event.type == .keyDown, (event.window ?? NSApp.keyWindow) === window,
              window.attachedSheet == nil, model.playerVideo != nil,
              !(window.firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }

        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ":
            if !event.isARepeat { model.playback.togglePlayback() }
        case "\u{F702}", "\u{F703}":
            if !event.isARepeat {
                let offset = event.charactersIgnoringModifiers == "\u{F702}" ? -10.0 : 10.0
                Task { await model.playback.seek(model.playback.position + offset) }
            }
        case "f":
            if !event.isARepeat && !model.fullScreenTransitioning { model.toggleFullScreen?() }
        case "\u{1B}":
            if !event.isARepeat && !model.fullScreenTransitioning {
                if model.fullScreen { model.toggleFullScreen?() }
                else { Task { await model.closePlayer() } }
            }
        default:
            return false
        }
        return true
    }
}

@MainActor
final class WindowedControlsVisibility: ObservableObject {
    @Published private(set) var visible = true

    private let idleDelay: Duration
    private var deadline = ContinuousClock.now
    private var pointerLocation: CGPoint?
    private var editing = false
    private var hideTask: Task<Void, Never>?

    init(idleDelay: Duration = .milliseconds(2500)) {
        self.idleDelay = idleDelay
    }

    func reveal() {
        if !visible { visible = true }
        deadline = .now + idleDelay
        guard !editing, hideTask == nil else { return }
        // Track pointer movement by updating the deadline of a single idle task.
        hideTask = Task { [weak self] in
            while let deadline = self?.deadline {
                do { try await ContinuousClock().sleep(until: deadline) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.deadline <= .now {
                    visible = false
                    hideTask = nil
                    return
                }
            }
        }
    }

    func pointerMoved(to location: CGPoint) {
        guard location != pointerLocation else { return }
        pointerLocation = location
        reveal()
    }

    func pointerExited() {
        pointerLocation = nil
    }

    func setEditing(_ editing: Bool) {
        self.editing = editing
        if editing { cancelHide() }
        reveal()
    }

    func reset() {
        cancelHide()
        pointerLocation = nil
        editing = false
        if !visible { visible = true }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }
}

struct PlayerControls: View {
    @ObservedObject var playback: Playback
    let title: String
    let fullScreen: Bool
    let back: () -> Void
    let toggleFullScreen: () -> Void
    let onEditingChanged: (Bool) -> Void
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
            HStack(spacing: 6) {
                iconButton("Revenir à la fiche", "chevron.left", action: back)
                iconButton("Reculer de 10 secondes", "gobackward.10") { skip(-10) }
                    .disabled(playback.seekLimit <= 0 || playback.finished)
                iconButton(playback.playing || playback.waiting ? "Mettre en pause" : "Lire",
                           playback.playing || playback.waiting ? "pause.fill" : "play.fill",
                           action: playback.togglePlayback)
                    .disabled(playback.finished || playback.error != nil)
                iconButton("Avancer de 10 secondes", "goforward.10") { skip(10) }
                    .disabled(playback.seekLimit <= 0 || playback.finished)
                Text(title).lineLimit(1).font(CinemaPalette.display(16))
                    .foregroundStyle(CinemaPalette.light)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .layoutPriority(-1)
                iconButton(playback.muted ? "Rétablir le son" : "Couper le son",
                           playback.muted || playback.volume == 0 ? "speaker.slash" : "speaker.wave.2", action: playback.toggleMute)
                Slider(value: Binding(get: { playback.muted ? 0 : playback.volume }, set: playback.setVolume),
                       onEditingChanged: onEditingChanged)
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
        .background {
            LinearGradient(colors: [CinemaPalette.background.opacity(fullScreen ? 0.89 : 0.81), .black],
                           startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .top) {
            LinearGradient(colors: [CinemaPalette.frame, .clear], startPoint: .leading, endPoint: .trailing).frame(height: 1)
        }
        .onDisappear { scrub = nil }
    }

    private var tracks: some View {
        Menu {
            if playback.audioTracks.count > 1 {
                Section("Pistes audio") {
                    ForEach(playback.audioTracks.indices, id: \.self) { index in
                        track(playback.audioTracks[index], captions: false)
                    }
                }
            }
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
        } label: {
            Label("Audio et sous-titres", systemImage: playback.audioTracks.count > 1 ? "waveform" : "captions.bubble")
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
        onEditingChanged(editing)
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
