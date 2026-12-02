import AVKit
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
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var seekLimit: Double = 0
    @Published private(set) var volume: Double = 1
    @Published private(set) var muted = false
    @Published private(set) var audioTracks: [AVMediaSelectionOption] = []
    @Published private(set) var captionTracks: [AVMediaSelectionOption] = []

    private let api: CatalogueAPI
    private let makeStartupOutput: () -> AVPlayerItemVideoOutput
    private var periodic: Any?
    private var completion: NSObjectProtocol?
    private var failedCompletion: NSObjectProtocol?
    private var observation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var active: Session?
    private var sequence = UUID()
    private var writes: Task<Void, Never>?
    private var switching: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var progressiveStart: ProgressiveStart?
    private weak var interruptedItem: AVPlayerItem?
    private var autoplay: Task<Void, Never>?
    private var nextQuery: [String: String] = [:]
    private var endingLookup: Task<NextVideo?, Never>?
    private var subtitleLoad: Task<Void, Never>?
    private var cues: [SubtitleCue] = []
    private var trackLoad: Task<Void, Never>?
    private var audioGroup: AVMediaSelectionGroup?
    private var chosenAudioLanguage: String?
    private var captionGroup: AVMediaSelectionGroup?
    private var checkpoint: Double = 0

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
        let source: PlaybackSource
        let playlist: String?
        let start: Double
        let autoNext: Bool
    }

    var onNext: ((Video) -> Void)?

    init(api: CatalogueAPI, makeStartupOutput: @escaping () -> AVPlayerItemVideoOutput = {
        AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    }) {
        self.api = api
        self.makeStartupOutput = makeStartupOutput
        player.actionAtItemEnd = .pause
    }

    func open(_ video: Video, source: PlaybackSource, start: Double, playlist: String?, preferences: PlaybackPreferences) {
        reset()
        let session = Session(video: video, source: source, playlist: playlist, start: start, autoNext: preferences.autoplay)
        active = session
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
        attach(url, at: start, revision: revision, progressive: source.progressive == true)
        loadSidecar(path: source.path, revision: revision, progressive: source.progressive == true)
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
                let seconds = self.player.currentTime().seconds
                self.updateTimeline(seconds)
                self.updateSubtitle(at: seconds)
                if self.endingLookup == nil, self.duration > 0, self.duration - seconds <= 30 {
                    self.endingLookup = self.lookupEnding()
                }
                if self.player.rate > 0, abs(seconds - self.checkpoint) >= 5 {
                    self.checkpoint = seconds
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
                self.playing = status == .playing && self.startupDeadline == nil && !self.finished
                self.waiting = status == .waitingToPlayAtSpecifiedRate
                    || self.startupDeadline != nil
                    || (item != nil && self.interruptedItem === item && self.switching != nil)
            }
        }
    }

    private func attach(_ url: URL, at start: Double, revision: UUID, progressive: Bool = false) {
        if let completion { NotificationCenter.default.removeObserver(completion) }
        if let failedCompletion { NotificationCenter.default.removeObserver(failedCompletion) }
        observation?.invalidate()
        let item = AVPlayerItem(url: url)
        if progressive {
            let output = makeStartupOutput()
            item.add(output)
            progressiveStart = ProgressiveStart(output: output, target: start)
            item.preferredForwardBufferDuration = 1.5
        }
        player.automaticallyWaitsToMinimizeStalling = progressive
        player.replaceCurrentItem(with: item)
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
                    // Set the default audio rendition before the initial HLS seek.
                    if progressive { await tracks.value }
                    guard self.sequence == revision, self.player.currentItem === item,
                          self.interruptedItem !== item else { return }
                    // An event playlist can otherwise open at its live edge, past the first frame.
                    if start > 0 || progressive {
                        let duration = item.duration.seconds
                        let target = duration.isFinite && duration > 0 ? min(start, max(0, duration - 0.5)) : start
                        let tolerance = start > 0 ? CMTime(seconds: 0.15, preferredTimescale: 600) : .zero
                        let positioned = await self.player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                                                toleranceBefore: tolerance, toleranceAfter: tolerance)
                        guard self.sequence == revision, self.player.currentItem === item,
                              self.interruptedItem !== item else { return }
                        if !positioned {
                            self.recoverStream(item, from: start)
                            return
                        }
                        self.progressiveStart?.target = target
                    }
                    guard self.sequence == revision, self.player.currentItem === item,
                          self.interruptedItem !== item else { return }
                    self.progressiveStart?.seeking = false
                    self.player.play()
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
                if let first = startup.firstFrame, displayed > first {
                    finishStartup(item)
                    return
                }
                startup.firstFrame = displayed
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
            if positioned {
                progressiveStart?.seeking = false
                player.play()
            } else {
                recoverStream(item, from: target)
            }
        }
    }

    private func finishStartup(_ item: AVPlayerItem) {
        stopFrameCheck()
        item.preferredForwardBufferDuration = 0
        startupDeadline?.cancel()
        startupDeadline = nil
        hasStarted = true
        playing = player.timeControlStatus == .playing
        waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }

    private func stopFrameCheck() {
        if let output = progressiveStart?.output { player.currentItem?.remove(output) }
        progressiveStart = nil
    }

    private func recoverStream(_ item: AVPlayerItem, from minimumStart: Double,
                               message: String = "La vidéo ne peut pas être lue. Réessaie depuis sa fiche.") {
        // A failing item can report both a status change and an end-of-playback error.
        guard interruptedItem !== item else { return }
        interruptedItem = item
        stopFrameCheck()
        startupDeadline?.cancel()
        startupDeadline = nil
        item.cancelPendingSeeks()
        player.pause()
        guard let active, active.source.progressive == true, switching == nil else {
            waiting = false
            error = message
            return
        }
        let position = hasStarted ? player.currentTime().seconds : checkpoint
        let start = position.isFinite ? max(minimumStart, position) : minimumStart
        waiting = true
        let revision = sequence
        switching = Task {
            do {
                let file: PlaybackSource = try await api.post("api/play", body: ["id": active.video.id, "start": start, "wait_for_file": true], timeout: 1_820)
                guard sequence == revision else { return }
                guard let url = api.url(for: file.mediaUrl), url.host == api.origin.host, url.port == api.origin.port else {
                    throw CatalogueAPI.Failure(text: "Le fichier vidéo est indisponible.")
                }
                attach(url, at: start, revision: revision)
                loadSidecar(path: file.path, revision: revision)
            } catch {
                guard sequence == revision else { return }
                waiting = false
                self.error = error.localizedDescription
            }
        }
    }

    private func record(closing: Bool = false, ended: Bool = false) {
        guard let active else { return }
        let starting = startupDeadline != nil || (interruptedItem != nil && interruptedItem === player.currentItem)
        let time = starting ? checkpoint : player.currentTime().seconds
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
        subtitlesEnabled.toggle()
        updateSubtitle(at: player.currentTime().seconds)
    }

    func togglePlayback() {
        guard player.currentItem?.status == .readyToPlay, startupDeadline == nil, !finished else { return }
        if player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate { player.pause() }
        else { player.play() }
    }

    func seek(_ seconds: Double) async {
        guard player.currentItem?.status == .readyToPlay, startupDeadline == nil, seekLimit > 0, seconds.isFinite else { return }
        let target = min(seekLimit, max(0, seconds))
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.2, preferredTimescale: 600)
        if await player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) {
            updateTimeline(player.currentTime().seconds)
            updateSubtitle(at: position)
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
                let choice = chosenAudioLanguage.flatMap { language in
                    audible.options.first { $0.extendedLanguageTag == language }
                }
                if let option = choice ?? audible.defaultOption,
                   item.currentMediaSelection.selectedMediaOption(in: audible) != option { item.select(option, in: audible) }
            }
        }
        trackLoad = task
        return task
    }

    func isTrackSelected(_ track: AVMediaSelectionOption, captions: Bool) -> Bool {
        guard let group = captions ? captionGroup : audioGroup else { return false }
        return player.currentItem?.currentMediaSelection.selectedMediaOption(in: group) == track
    }

    func selectTrack(_ track: AVMediaSelectionOption?, captions: Bool) {
        guard let group = captions ? captionGroup : audioGroup else { return }
        if captions && track != nil && subtitlesEnabled { toggleSubtitles() }
        if !captions { chosenAudioLanguage = track?.extendedLanguageTag }
        player.currentItem?.select(track, in: group)
        objectWillChange.send()
    }

    private func loadSidecar(path: String, revision: UUID, progressive: Bool = false) {
        subtitleLoad?.cancel()
        trackLoad?.cancel()
        audioGroup = nil
        captionGroup = nil
        audioTracks = []
        captionTracks = []
        var parts = URLComponents(url: api.origin.appendingPathComponent("api/subtitle"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "path", value: path)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { return }
        subtitleLoad = Task {
            for delay in progressive ? [0, 1, 3, 8] : [0] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard sequence == revision, !Task.isCancelled else { return }
                guard let (data, response) = try? await api.session.data(from: url),
                      sequence == revision, !Task.isCancelled,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let vtt = String(data: data, encoding: .utf8) else { continue }
                cues = SubtitleCue.parse(vtt)
                hasSidecar = !cues.isEmpty
                if hasSidecar { return }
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
        guard !finished else { return }
        if let active, active.source.progressive == true, switching == nil,
           let item = player.currentItem, let duration = active.source.duration,
           player.currentTime().seconds < duration - 2 {
            recoverStream(item, from: active.start)
            return
        }
        finished = true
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
        trackLoad?.cancel()
        chosenAudioLanguage = nil
        audioGroup = nil
        captionGroup = nil
        audioTracks = []
        captionTracks = []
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
        startupDeadline?.cancel()
        startupDeadline = nil
        stopFrameCheck()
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
