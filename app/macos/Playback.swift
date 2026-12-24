import AVKit
import Combine
import SwiftUI

@MainActor
final class Playback: ObservableObject {
    static let autoplayDelay = 5
    let player = AVPlayer()
    @Published private(set) var next: Video?
    @Published private(set) var recommendations: [Video] = []
    @Published private(set) var countdown: Int?
    @Published private(set) var finished = false
    @Published private(set) var waiting = false
    @Published private(set) var error: String?
    @Published private(set) var hasSidecar = false
    @Published private(set) var subtitle: String?
    @Published private(set) var subtitlesEnabled = false
    @Published private(set) var playing = false
    @Published private(set) var hasStarted = false
    @Published private(set) var wantsPlayback = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var seekLimit: Double = 0
    @Published private(set) var volume: Double = 1
    @Published private(set) var muted = false
    @Published private(set) var audioTracks: [AVMediaSelectionOption] = []
    @Published private(set) var captionTracks: [AVMediaSelectionOption] = []
    @Published private(set) var preferredPreviewAsset: AVURLAsset?

    private let api: CatalogueAPI
    private let stallDelay: Duration
    private let makeStartupOutput: () -> AVPlayerItemVideoOutput
    private var periodic: Any?
    private var completion: NSObjectProtocol?
    private var failedCompletion: NSObjectProtocol?
    private var trackSelectionObserver: NSObjectProtocol?
    private var observation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var active: Session?
    private var sequence = UUID()
    private var writes: Task<Void, Never>?
    private var switching: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var stallWatch: Task<Void, Never>?
    private var fileWatch: Task<Void, Never>?
    private var completedSource: PlaybackSource?
    private var streamOutput: AVPlayerItemVideoOutput?
    private var decodedPosition: Double?
    private var userSeek: UUID?
    private var retriedHTTPItem = false
    var mediaControls: PlayerMediaControls?
    private var localHTTPFallback: URL?
    private var progressiveStart: ProgressiveStart?
    private weak var interruptedItem: AVPlayerItem?
    private var autoplay: Task<Void, Never>?
    private var nextQuery: [String: String] = [:]
    private var endingLookup: Task<NextVideo?, Never>?
    private var subtitleLoad: Task<Void, Never>?
    private var cues: [SubtitleCue] = []
    private var trackLoad: Task<Void, Never>?
    private var audioGroup: AVMediaSelectionGroup?
    private var preferredAudio: AVMediaSelectionOption?
    private var captionGroup: AVMediaSelectionGroup?
    @Published private var selectedAudio: AVMediaSelectionOption?
    @Published private var selectedCaption: AVMediaSelectionOption?
    private var captionPreference: CaptionPreference = .automatic
    private var lastCaptionPreference: CaptionPreference?
    private var checkpoint: Double = 0

    private enum CaptionPreference {
        case automatic, disabled, sidecar
        case embedded(AVMediaSelectionOption)
    }

    private struct ProgressiveStart {
        let output: AVPlayerItemVideoOutput
        var target: Double
        var seeking = true
        var retried = false
        var firstFrame: CMTime?
        var advancingSince: ContinuousClock.Instant?
    }

    private struct Session {
        let video: Video
        var source: PlaybackSource
        let playlist: String?
        let start: Double
        let autoNext: Bool
    }

    var onNext: ((Video) -> Void)?
    var trackPanelPresented = false
    let dismissTrackPanel = PassthroughSubject<Void, Never>()
    var playlistID: String? { active?.playlist }

    init(api: CatalogueAPI, stallDelay: Duration = .seconds(8), makeStartupOutput: @escaping () -> AVPlayerItemVideoOutput = {
        AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    }) {
        self.api = api
        self.stallDelay = stallDelay
        self.makeStartupOutput = makeStartupOutput
        player.actionAtItemEnd = .pause
    }

    func open(_ video: Video, source: PlaybackSource, start: Double, playlist: String?, preferences: PlaybackPreferences) {
        reset()
        let session = Session(video: video, source: source, playlist: playlist, start: start, autoNext: preferences.autoplay)
        active = session
        wantsPlayback = true
        player.defaultRate = preferences.speed
        let revision = sequence
        var query = ["id": source.id ?? video.id]
        if let playlist {
            query["playlist"] = playlist
            if let position = video.position { query["position"] = String(position) }
        } else if let series = video.seriesId {
            query["series"] = series
        }
        nextQuery = query
        guard let url = api.url(for: source.mediaUrl), url.host == api.origin.host, url.port == api.origin.port else {
            error = "Le fichier vidéo est indisponible."
            return
        }
        mediaControls?.begin(video, position: start, duration: source.duration)
        let progressive = source.progressive == true
        if video.local == true, !progressive, source.path.hasPrefix("/"),
           video.id == "local:" + source.path {
            // The catalogue has already validated this path. Read it directly and keep the HTTP source as a fallback.
            localHTTPFallback = url
            attach(URL(fileURLWithPath: source.path), at: start, revision: revision)
        } else {
            attach(url, at: start, revision: revision, progressive: progressive)
        }
        loadSidecar(path: source.path, revision: revision, progressive: progressive)
        checkpoint = start
        periodic = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sequence == revision, !self.finished,
                      let item = self.player.currentItem, self.interruptedItem !== item else { return }
                if self.startupDeadline != nil {
                    self.checkProgressiveStart(item, revision: revision)
                    guard self.startupDeadline == nil else { return }
                }
                // A queued event may still describe the live edge before the initial seek.
                let playhead = self.player.currentTime().seconds
                let seconds = self.sampleStreamPosition() ?? playhead
                self.updateTimeline(seconds)
                self.updateSubtitle(at: seconds)
                if self.endingLookup == nil, self.duration > 0, self.duration - seconds <= 30 {
                    self.endingLookup = self.lookupEnding()
                }
                if self.player.rate > 0, abs(seconds - self.checkpoint) >= 5 {
                    self.checkpoint = seconds
                    self.mediaControls?.update(position: seconds, duration: self.duration, rate: self.player.rate)
                    self.record()
                }
            }
        }
        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let item = player.currentItem
            Task { @MainActor in
                guard let self, self.sequence == revision, self.player.currentItem === item else { return }
                let status = self.player.timeControlStatus
                if status == .playing, self.progressiveStart == nil, let item,
                   self.interruptedItem !== item, self.startupDeadline != nil { self.finishStartup(item) }
                let recovering = item != nil && self.interruptedItem === item && self.switching != nil && self.error == nil
                self.playing = status == .playing && self.startupDeadline == nil && !self.finished
                self.waiting = self.startupDeadline != nil || (self.wantsPlayback && (recovering || status == .waitingToPlayAtSpecifiedRate))
                self.mediaControls?.update(position: self.hasStarted ? self.position : self.checkpoint,
                                           duration: self.duration, rate: self.playing ? self.player.rate : 0)
            }
        }
    }

    private func attach(_ url: URL, at start: Double, revision: UUID, progressive: Bool = false) {
        if let completion { NotificationCenter.default.removeObserver(completion) }
        if let failedCompletion { NotificationCenter.default.removeObserver(failedCompletion) }
        observation?.invalidate()
        stallWatch?.cancel()
        stallWatch = nil
        fileWatch?.cancel()
        fileWatch = nil
        completedSource = nil
        preferredPreviewAsset = nil
        clearFrameOutput()
        clearTrackGroups()
        userSeek = nil
        player.pause()
        let item = AVPlayerItem(url: url)
        if progressive {
            item.automaticallyPreservesTimeOffsetFromLive = false
            let output = makeStartupOutput()
            item.add(output)
            progressiveStart = ProgressiveStart(output: output, target: start)
            item.preferredForwardBufferDuration = 1.5
        }
        player.automaticallyWaitsToMinimizeStalling = progressive
        player.replaceCurrentItem(with: item)
        trackSelectionObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.sequence == revision, self.player.currentItem === item else { return }
                self.updateTrackSelection(for: item)
            }
        }
        waiting = true
        startupDeadline?.cancel()
        startupDeadline = Task { [weak self, weak item] in
            do { try await Task.sleep(for: .seconds(12)) }
            catch { return }
            guard let self, let item, self.sequence == revision, self.player.currentItem === item else { return }
            self.recoverStream(item, from: start, message: "Le lecteur n’a pas démarré. Réessaie depuis la fiche.")
        }
        completion = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sequence == revision, self.player.currentItem === item else { return }
                await self.didFinish()
            }
        }
        failedCompletion = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sequence == revision, self.player.currentItem === item, !self.finished else { return }
                self.recoverStream(item, from: start)
            }
        }
        observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, self.sequence == revision, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.updateTimeline(start)
                    let tracks = self.loadTracks(item, revision: revision)
                    // Set the audio rendition before seeking, including when recovering into the final file.
                    if progressive || self.preferredAudio != nil { await tracks.value }
                    guard self.sequence == revision, self.player.currentItem === item,
                          self.interruptedItem !== item else { return }
                    // An event playlist can otherwise open at its live edge, past the first frame.
                    if start > 0 || progressive {
                        let duration = item.duration.seconds
                        // An open event playlist can report only the duration currently buffered.
                        let target = !progressive && duration.isFinite && duration > 0 ? min(start, max(0, duration - 0.5)) : start
                        let tolerance = !progressive && start > 0 ? CMTime(seconds: 0.15, preferredTimescale: 600) : .zero
                        let positioned = await self.player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                                                toleranceBefore: tolerance, toleranceAfter: tolerance)
                        guard self.sequence == revision, self.player.currentItem === item,
                              self.interruptedItem !== item else { return }
                        guard positioned, !progressive || self.isAtStartupTarget(target) else {
                            self.recoverStream(item, from: start)
                            return
                        }
                        self.progressiveStart?.target = target
                    }
                    guard self.sequence == revision, self.player.currentItem === item,
                          self.interruptedItem !== item else { return }
                    self.progressiveStart?.seeking = false
                    if self.wantsPlayback { self.player.play() }
                    else { self.finishStartup(item) }
                case .failed:
                    self.recoverStream(item, from: start)
                default: break
                }
            }
        }
    }

    private func checkProgressiveStart(_ item: AVPlayerItem, revision: UUID) {
        guard var startup = progressiveStart, !startup.seeking else { return }
        guard player.timeControlStatus == .playing else {
            progressiveStart?.advancingSince = nil
            return
        }
        let presentation = startup.output.itemTime(forHostTime: CACurrentMediaTime())
        if presentation.isNumeric, startup.output.hasNewPixelBuffer(forItemTime: presentation) {
            var displayed = CMTime.invalid
            if startup.output.copyPixelBuffer(forItemTime: presentation, itemTimeForDisplay: &displayed) != nil,
               displayed.isNumeric {
                if let first = startup.firstFrame {
                    if displayed > first { finishStartup(item); return }
                } else {
                    // A successful seek can still be followed by a jump to the end of the buffer.
                    let allowance = max(1.5, Double(player.defaultRate))
                    guard (startup.target - 0.5...startup.target + allowance).contains(displayed.seconds) else {
                        recoverStream(item, from: startup.target)
                        return
                    }
                    startup.firstFrame = displayed
                }
            }
        }
        let now = ContinuousClock.now
        let advancingSince = startup.advancingSince ?? now
        startup.advancingSince = advancingSince
        progressiveStart = startup
        guard !startup.retried, now - advancingSince >= .milliseconds(1250) else { return }

        // A running playhead can still be displaying only the initial frame. Re-prime it once.
        progressiveStart?.retried = true
        progressiveStart?.seeking = true
        progressiveStart?.firstFrame = nil
        progressiveStart?.advancingSince = nil
        player.pause()
        let target = startup.target
        Task { [weak self, weak item] in
            guard let self, let item else { return }
            let positioned = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                              toleranceBefore: .zero, toleranceAfter: .zero)
            guard sequence == revision, player.currentItem === item, interruptedItem !== item else { return }
            if positioned && isAtStartupTarget(target) {
                progressiveStart?.seeking = false
                if wantsPlayback { player.play() }
            } else {
                recoverStream(item, from: target)
            }
        }
    }

    private func isAtStartupTarget(_ target: Double) -> Bool {
        let actual = player.currentTime().seconds
        return actual.isFinite && abs(actual - target) <= 0.5
    }

    private func finishStartup(_ item: AVPlayerItem) {
        streamOutput = progressiveStart?.output
        decodedPosition = progressiveStart.map { _ in item.currentTime().seconds }
        progressiveStart = nil
        item.preferredForwardBufferDuration = 0
        startupDeadline?.cancel()
        startupDeadline = nil
        hasStarted = true
        playing = player.timeControlStatus == .playing
        waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let current = item.currentTime().seconds
        updateTimeline(current)
        mediaControls?.update(position: current, duration: duration, rate: playing ? player.rate : 0)
        watchForStall(item, revision: sequence)
        if active?.source.progressive == true { watchForCompletedFile(item, revision: sequence) }
    }

    // AVPlayer can continue advancing its clock while its video is frozen.
    private func sampleStreamPosition() -> Double? {
        guard let output = streamOutput else { return nil }
        if userSeek == nil, player.timeControlStatus == .playing {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if time.isNumeric, output.hasNewPixelBuffer(forItemTime: time) {
                var presented = CMTime.invalid
                if output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &presented) != nil,
                   presented.isNumeric, presented.seconds >= 0 {
                    decodedPosition = presented.seconds
                }
            }
        }
        return decodedPosition
    }

    private func watchForCompletedFile(_ item: AVPlayerItem, revision: UUID) {
        guard let id = active?.video.id else { return }
        fileWatch?.cancel()
        fileWatch = Task { [weak self, weak item] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, let item, sequence == revision, player.currentItem === item,
                      interruptedItem !== item, !finished else { return }
                let candidate: PlaybackSource? = try? await api.post("api/play",
                    body: ["id": id, "ready_only": true], timeout: 4)
                guard !Task.isCancelled, sequence == revision, player.currentItem === item,
                      interruptedItem !== item, !finished else { return }
                guard let candidate, candidate.progressive != true,
                      let url = api.url(for: candidate.mediaUrl),
                      url.host == api.origin.host, url.port == api.origin.port else { continue }
                let file = AVURLAsset(url: url)
                let measured = try? await file.load(.duration)
                guard !Task.isCancelled, sequence == revision, player.currentItem === item,
                      interruptedItem !== item, !finished else { return }
                // The completed HLS playlist stays readable. Replacing a healthy item here
                // pauses its decoder, reloads the audio tracks and risks jumping on the new clock.
                guard let total = measured?.seconds, total.isFinite, total > 0,
                      duration <= 0 || total >= duration - 2 else { return }
                completedSource = candidate
                preferredPreviewAsset = file
                if !hasSidecar {
                    // The finished download may contain a sidecar that arrived after the HLS startup.
                    loadSidecar(path: candidate.path, revision: revision)
                }
                return
            }
        }
    }

    private func useCompletedFile(_ file: PlaybackSource, url: URL, at start: Double, revision: UUID) {
        checkpoint = start
        active?.source = file
        switching = nil
        loadSidecar(path: file.path, revision: revision)
        attach(url, at: start, revision: revision)
    }

    private func watchForStall(_ item: AVPlayerItem, revision: UUID) {
        stallWatch?.cancel()
        // Unlike AVPlayer's periodic observer, this clock keeps running during a freeze.
        stallWatch = Task { [weak self, weak item] in
            var lastPosition = self?.decodedPosition ?? item?.currentTime().seconds ?? 0
            var lastAdvance = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let item, self.sequence == revision, self.player.currentItem === item,
                      self.interruptedItem !== item, !self.finished else { return }
                let current = self.sampleStreamPosition() ?? item.currentTime().seconds
                let now = ContinuousClock.now
                let stallLimit = self.completedSource == nil ? self.stallDelay : min(self.stallDelay, .seconds(2))
                if !self.wantsPlayback || self.userSeek != nil || (current.isFinite && abs(current - lastPosition) >= 0.05) {
                    if current.isFinite { lastPosition = current }
                    lastAdvance = now
                } else if now - lastAdvance >= stallLimit {
                    self.recoverStream(item, from: self.checkpoint)
                    return
                }
            }
        }
    }

    private func clearFrameOutput() {
        if let output = progressiveStart?.output ?? streamOutput { player.currentItem?.remove(output) }
        progressiveStart = nil
        streamOutput = nil
        decodedPosition = nil
    }

    private func recoverStream(_ item: AVPlayerItem, from minimumStart: Double,
                               message: String = "La vidéo ne peut pas être lue. Réessaie depuis sa fiche.") {
        // A failing item can report both a status change and an end-of-playback error.
        guard interruptedItem !== item else { return }
        interruptedItem = item
        let hadStarted = hasStarted && startupDeadline == nil
        let current = decodedPosition ?? item.currentTime().seconds
        let start = hadStarted && current.isFinite ? max(0, current) : minimumStart
        checkpoint = start
        stallWatch?.cancel()
        stallWatch = nil
        fileWatch?.cancel()
        fileWatch = nil
        clearFrameOutput()
        startupDeadline?.cancel()
        startupDeadline = nil
        item.cancelPendingSeeks()
        player.pause()
        if let fallback = localHTTPFallback {
            localHTTPFallback = nil
            attach(fallback, at: start, revision: sequence)
            return
        }
        guard let active, active.source.progressive == true, switching == nil else {
            if hadStarted, !retriedHTTPItem, let url = (item.asset as? AVURLAsset)?.url, url.scheme == "http" {
                retriedHTTPItem = true
                attach(url, at: start, revision: sequence)
                return
            }
            waiting = false
            wantsPlayback = false
            mediaControls?.end()
            error = message
            return
        }
        if let file = completedSource, let asset = preferredPreviewAsset {
            useCompletedFile(file, url: asset.url, at: start, revision: sequence)
            return
        }
        waiting = true
        let revision = sequence
        switching = Task {
            do {
                let file: PlaybackSource = try await api.post("api/play", body: ["id": active.video.id, "start": start, "wait_for_file": true], timeout: active.video.transferTimeout)
                guard sequence == revision else { return }
                guard let url = api.url(for: file.mediaUrl), url.host == api.origin.host, url.port == api.origin.port else {
                    throw CatalogueAPI.Failure(text: "Le fichier vidéo est indisponible.")
                }
                useCompletedFile(file, url: url, at: start, revision: revision)
            } catch {
                guard sequence == revision else { return }
                switching = nil
                waiting = false
                wantsPlayback = false
                mediaControls?.end()
                self.error = error.localizedDescription
            }
        }
    }

    private func record(closing: Bool = false, ended: Bool = false) {
        guard let active else { return }
        let starting = startupDeadline != nil || (interruptedItem != nil && interruptedItem === player.currentItem)
        let time = starting ? checkpoint : (ended ? player.currentTime().seconds
                                                   : decodedPosition ?? player.currentTime().seconds)
        let duration = active.source.duration ?? player.currentItem?.duration.seconds ?? 0
        guard time.isFinite, duration.isFinite, duration > 0, ended || time > 0 else { return }
        let fields: [String: Any] = [
            "id": active.source.id ?? active.video.id, "path": active.source.path,
            "time": time, "duration": duration, "closing": closing, "ended": ended
        ]
        let previous = writes
        writes = Task { [api] in
            await previous?.value
            for _ in 0..<(closing ? 2 : 1) {
                let reply: APIReply? = try? await api.post("api/progress", body: fields, timeout: closing ? 2 : 4)
                if reply?.ok == true { break }
            }
        }
    }

    func toggleSubtitles() {
        if subtitlesEnabled { selectTrack(nil, captions: true) }
        else { selectSidecar() }
    }

    func selectSidecar() {
        guard hasSidecar else { return }
        setCaptionPreference(.sidecar)
    }

    func toggleCaptionSelection() {
        if subtitlesEnabled || selectedCaption != nil {
            if let selectedCaption, !subtitlesEnabled { lastCaptionPreference = .embedded(selectedCaption) }
            setCaptionPreference(.disabled)
        } else if case .embedded(let previous)? = lastCaptionPreference,
                  let captionGroup, let option = matchingTrack(previous, in: captionGroup) {
            setCaptionPreference(.embedded(option))
        } else if hasSidecar {
            selectSidecar()
        } else if let option = captionGroup?.defaultOption ?? captionTracks.first {
            setCaptionPreference(.embedded(option))
        }
    }

    func togglePlayback() { setPlaying(!wantsPlayback) }

    func setPlaying(_ play: Bool) {
        guard active != nil, hasStarted, !finished, error == nil, play != wantsPlayback else { return }
        wantsPlayback = play
        if play {
            if startupDeadline == nil, let item = player.currentItem, interruptedItem !== item { player.play() }
        } else {
            player.pause()
        }
        mediaControls?.update(position: position, duration: duration, rate: play ? player.rate : 0)
    }

    func seek(_ seconds: Double) async {
        guard let item = player.currentItem, item.status == .readyToPlay, interruptedItem !== item,
              startupDeadline == nil, seekLimit > 0, seconds.isFinite else { return }
        let request = UUID()
        userSeek = request
        let target = min(seekLimit, max(0, seconds))
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.2, preferredTimescale: 600)
        let positioned = await player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
        guard userSeek == request, player.currentItem === item else { return }
        userSeek = nil
        if positioned {
            if streamOutput != nil { decodedPosition = player.currentTime().seconds }
            updateTimeline(player.currentTime().seconds)
            updateSubtitle(at: position)
            mediaControls?.update(position: position, duration: duration, rate: player.rate)
        }
    }

    func setVolume(_ value: Double) {
        let clamped = min(1, max(0, value))
        player.volume = Float(clamped)
        volume = clamped
        if muted { toggleMute() }
    }

    func toggleMute() {
        player.isMuted.toggle()
        muted = player.isMuted
    }

    private func updateTimeline(_ seconds: Double) {
        guard let item = player.currentItem else { return }
        let itemDuration = item.duration.seconds
        let known = active?.source.duration ?? itemDuration
        let total = known.isFinite && known > 0 ? known : 0
        if duration != total { duration = total }
        let ranges = item.seekableTimeRanges.map { $0.timeRangeValue.end.seconds }.filter(\.isFinite)
        let available = active?.source.progressive == true && switching == nil ? (ranges.max() ?? 0) : total
        let limit = min(total, max(0, available))
        if seekLimit != limit { seekLimit = limit }
        if seconds.isFinite && position != seconds { position = seconds }
    }

    private func loadTracks(_ item: AVPlayerItem, revision: UUID) -> Task<Void, Never> {
        trackLoad?.cancel()
        let task = Task {
            async let audio = try? item.asset.loadMediaSelectionGroup(for: .audible)
            async let captions = try? item.asset.loadMediaSelectionGroup(for: .legible)
            let (audible, legible) = await (audio, captions)
            guard sequence == revision, player.currentItem === item, !Task.isCancelled else { return }
            audioGroup = audible
            captionGroup = legible
            audioTracks = audible?.options ?? []
            captionTracks = legible?.options ?? []
            if let audible, audible.options.count > 1 {
                let choice = preferredAudio.flatMap { matchingTrack($0, in: audible) }
                if let option = choice ?? audible.defaultOption,
                   item.currentMediaSelection.selectedMediaOption(in: audible) != option { item.select(option, in: audible) }
            }
            applyCaptionPreference(to: item)
            updateTrackSelection(for: item)
        }
        trackLoad = task
        return task
    }

    func isTrackSelected(_ track: AVMediaSelectionOption, captions: Bool) -> Bool {
        (captions ? selectedCaption : selectedAudio) == track
    }

    func selectTrack(_ track: AVMediaSelectionOption?, captions: Bool) {
        if captions {
            if let track, captionGroup?.options.contains(track) != true { return }
            setCaptionPreference(track.map(CaptionPreference.embedded) ?? .disabled)
        } else {
            guard let item = player.currentItem, let group = audioGroup, let track,
                  group.options.contains(track) else { return }
            preferredAudio = track
            item.select(track, in: group)
            updateTrackSelection(for: item)
        }
    }

    private func setCaptionPreference(_ preference: CaptionPreference) {
        captionPreference = preference
        switch preference {
        case .embedded, .sidecar: lastCaptionPreference = preference
        default: break
        }
        if let item = player.currentItem {
            applyCaptionPreference(to: item)
            updateTrackSelection(for: item)
            updateSubtitle(at: item.currentTime().seconds)
        }
    }

    private func applyCaptionPreference(to item: AVPlayerItem) {
        switch captionPreference {
        case .automatic:
            subtitlesEnabled = false
        case .disabled:
            subtitlesEnabled = false
            if let captionGroup { item.select(nil, in: captionGroup) }
        case .sidecar:
            if let captionGroup { item.select(nil, in: captionGroup) }
            subtitlesEnabled = hasSidecar
        case .embedded(let previous):
            subtitlesEnabled = false
            if let captionGroup { item.select(matchingTrack(previous, in: captionGroup), in: captionGroup) }
        }
    }

    private func updateTrackSelection(for item: AVPlayerItem) {
        let current = item.currentMediaSelection
        let audible = audioGroup.flatMap { current.selectedMediaOption(in: $0) }
        let legible = captionGroup.flatMap { current.selectedMediaOption(in: $0) }
        if selectedAudio != audible { selectedAudio = audible }
        if selectedCaption != legible { selectedCaption = legible }
    }

    private func matchingTrack(_ previous: AVMediaSelectionOption, in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        if let same = group.options.first(where: { $0 == previous }) { return same }
        func language(_ option: AVMediaSelectionOption) -> String? {
            guard let tag = option.extendedLanguageTag ?? option.locale?.identifier else { return nil }
            let canonical = Locale(identifier: tag).identifier(.bcp47)
            return canonical == "und" ? nil : canonical
        }
        let tag = language(previous)
        let roles: [AVMediaCharacteristic] = [.describesVideoForAccessibility,
                                               .transcribesSpokenDialogForAccessibility,
                                               .describesMusicAndSoundForAccessibility,
                                               .containsOnlyForcedSubtitles]
        let candidates = group.options.filter { option in
            language(option) == tag && roles.allSatisfy {
                previous.hasMediaCharacteristic($0) == option.hasMediaCharacteristic($0)
            }
        }
        let named = candidates.filter { $0.displayName == previous.displayName }
        if named.count == 1 { return named.first }
        if tag != nil, candidates.count == 1 { return candidates.first }
        return nil
    }

    private func clearTrackGroups() {
        trackLoad?.cancel()
        if let trackSelectionObserver { NotificationCenter.default.removeObserver(trackSelectionObserver) }
        trackSelectionObserver = nil
        selectedAudio = nil
        selectedCaption = nil
        audioGroup = nil
        captionGroup = nil
        audioTracks = []
        captionTracks = []
    }

    private func loadSidecar(path: String, revision: UUID, progressive: Bool = false) {
        subtitleLoad?.cancel()
        var parts = URLComponents(url: api.origin.appendingPathComponent("api/subtitle"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "path", value: path)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { return }
        var request = URLRequest(url: url)
        request.setValue(api.token, forHTTPHeaderField: "X-Cinema-Import")
        subtitleLoad = Task {
            for delay in progressive ? [0, 1, 3, 8, 12] : [0] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard sequence == revision, !Task.isCancelled else { return }
                guard let (data, response) = try? await api.session.data(for: request),
                      sequence == revision, !Task.isCancelled,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let vtt = String(data: data, encoding: .utf8) else { continue }
                cues = SubtitleCue.parse(vtt)
                hasSidecar = !cues.isEmpty
                if hasSidecar {
                    if case .sidecar = captionPreference { subtitlesEnabled = true }
                    updateSubtitle(at: player.currentTime().seconds)
                    return
                }
            }
        }
    }

    private func updateSubtitle(at seconds: Double) {
        let value = subtitlesEnabled ? cues.last { $0.start <= seconds && $0.end > seconds }?.text : nil
        if subtitle != value { subtitle = value }
    }

    private func lookupEnding() -> Task<NextVideo?, Never> {
        let query = nextQuery
        return Task { [api] in
            let ending: NextVideo? = try? await api.get("api/next", query: query, timeout: 6)
            if let next = ending?.next, !Task.isCancelled {
                Task { await api.warmPlayback(for: next) }
            }
            return ending
        }
    }

    private func didFinish() async {
        guard !finished, let item = player.currentItem, interruptedItem !== item else { return }
        if let active, active.source.progressive == true, switching == nil,
           let duration = active.source.duration,
           (decodedPosition ?? player.currentTime().seconds) < duration - 2 {
            recoverStream(item, from: active.start)
            return
        }
        finished = true
        wantsPlayback = false
        mediaControls?.end()
        waiting = false
        let revision = sequence
        record(closing: true, ended: true)
        let request = endingLookup ?? lookupEnding()
        endingLookup = request
        let following = await request.value
        guard sequence == revision else { return }
        next = following?.next
        recommendations = following?.recommendations ?? []
        guard let next else { return }
        guard active?.autoNext == true else { return }
        countdown = Self.autoplayDelay
        autoplay = Task {
            let clock = ContinuousClock()
            let start = clock.now
            for elapsed in 1...Self.autoplayDelay {
                do { try await clock.sleep(until: start + .seconds(elapsed)) }
                catch { return }
                guard !Task.isCancelled, sequence == revision else { return }
                let seconds = Self.autoplayDelay - elapsed
                if seconds > 0 { countdown = seconds }
            }
            countdown = nil
            onNext?(next)
        }
    }

    func stopAutoplay() {
        autoplay?.cancel()
        countdown = nil
    }

    func close() async {
        if !finished { record(closing: true) }
        reset()
        await writes?.value
    }

    private func reset() {
        sequence = UUID()
        wantsPlayback = false
        mediaControls?.end()
        stallWatch?.cancel()
        stallWatch = nil
        userSeek = nil
        retriedHTTPItem = false
        clearTrackGroups()
        trackPanelPresented = false
        preferredAudio = nil
        captionPreference = .automatic
        lastCaptionPreference = nil
        stopAutoplay()
        endingLookup?.cancel()
        endingLookup = nil
        subtitleLoad?.cancel()
        cues = []
        hasSidecar = false
        subtitle = nil
        subtitlesEnabled = false
        switching?.cancel()
        switching = nil
        localHTTPFallback = nil
        startupDeadline?.cancel()
        startupDeadline = nil
        fileWatch?.cancel()
        fileWatch = nil
        completedSource = nil
        preferredPreviewAsset = nil
        clearFrameOutput()
        player.currentItem?.cancelPendingSeeks()
        if let periodic { player.removeTimeObserver(periodic) }
        periodic = nil
        if let completion { NotificationCenter.default.removeObserver(completion) }
        completion = nil
        if let failedCompletion { NotificationCenter.default.removeObserver(failedCompletion) }
        failedCompletion = nil
        observation?.invalidate()
        controlObservation?.invalidate()
        player.pause()
        player.replaceCurrentItem(with: nil)
        active = nil
        playing = false
        hasStarted = false
        position = 0
        duration = 0
        seekLimit = 0
        next = nil
        recommendations = []
        finished = false
        waiting = false
        error = nil
    }
}

struct NativeVideoView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> VideoSurface {
        VideoSurface(player: player)
    }

    func updateNSView(_ view: VideoSurface, context: Context) {
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }
}

@MainActor
final class VideoSurface: NSView {
    let videoLayer = AVPlayerLayer()

    init(player: AVPlayer) {
        super.init(frame: .zero)
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspect
        wantsLayer = true
    }

    override func makeBackingLayer() -> CALayer { videoLayer }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
