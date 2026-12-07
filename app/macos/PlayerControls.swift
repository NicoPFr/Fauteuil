import AppKit
import AVFoundation
import MediaPlayer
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
final class PlayerControlsVisibility: ObservableObject {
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

// Use the system media session so headphone buttons follow the current film.
@MainActor
final class PlayerMediaControls {
    private weak var playback: Playback?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var metadata: [String: Any] = [:]

    init(playback: Playback) { self.playback = playback }

    func begin(_ video: Video, position: Double, duration: Double?) {
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { $0.setPlaying(true) }
        register(center.pauseCommand) { $0.setPlaying(false) }
        register(center.togglePlayPauseCommand) { $0.togglePlayback() }
        metadata = [MPMediaItemPropertyTitle: video.title,
                    MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue]
        if let channel = video.channel, !channel.isEmpty { metadata[MPMediaItemPropertyArtist] = channel }
        update(position: position, duration: duration, rate: 0)
    }

    func update(position: Double, duration: Double?, rate: Float) {
        guard !targets.isEmpty else { return }
        if position.isFinite { metadata[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position }
        if let duration, duration.isFinite, duration > 0 { metadata[MPMediaItemPropertyPlaybackDuration] = duration }
        metadata[MPNowPlayingInfoPropertyPlaybackRate] = rate
        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = metadata
        info.playbackState = rate > 0 ? .playing : .paused
    }

    func end() {
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
        metadata.removeAll()
        let info = MPNowPlayingInfoCenter.default()
        info.playbackState = .stopped
        info.nowPlayingInfo = nil
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (Playback) -> Void) {
        command.isEnabled = true
        let target = command.addTarget { [weak playback] _ in
            Task { @MainActor in
                if let playback { action(playback) }
            }
            return .success
        }
        targets.append((command, target))
    }
}

struct PlayerPointerTracking: NSViewRepresentable {
    let hideCursor: Bool
    let moved: (CGPoint) -> Void
    let exited: () -> Void

    func makeNSView(context: Context) -> PlayerPointerView { PlayerPointerView() }

    func updateNSView(_ view: PlayerPointerView, context: Context) {
        view.moved = moved
        view.exited = exited
        view.setCursorHidden(hideCursor)
    }

    static func dismantleNSView(_ view: PlayerPointerView, coordinator: ()) { view.stopTracking() }
}

@MainActor
final class PlayerPointerView: NSView {
    var moved: ((CGPoint) -> Void)?
    var exited: (() -> Void)?
    private var monitor: Any?
    private var cursorHidden = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopTracking()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                                             .otherMouseDragged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window === self.window {
                let point = self.convert(event.locationInWindow, from: nil)
                if self.bounds.contains(point) {
                    self.setCursorHidden(false)
                    self.moved?(point)
                }
            }
            return event
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) { windowResignedKey() }

    @objc private func windowResignedKey() {
        setCursorHidden(false)
        exited?()
    }

    func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        setCursorHidden(false)
    }

    func setCursorHidden(_ hidden: Bool) {
        let inside = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        let hide = hidden && inside && window?.isKeyWindow == true && NSApp.isActive
        guard cursorHidden != hide else { return }
        cursorHidden = hide
        NSCursor.setHiddenUntilMouseMoves(hide)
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
                iconButton(playback.wantsPlayback ? "Mettre en pause" : "Lire",
                           playback.wantsPlayback ? "pause.fill" : "play.fill",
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
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 16).fill(CinemaPalette.background.opacity(0.76))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(CinemaPalette.frame).allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.35), radius: 15, y: 4)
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
