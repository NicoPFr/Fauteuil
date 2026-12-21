import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@main
@MainActor
final class CinemaApp: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var window: NSWindow?
    private var hosting: NSHostingView<CinemaSeasonWindow>?
    private let atmosphere = CinemaAtmosphere()
    private let updates = AppUpdates()
    private var server: Process?
    private var serverLifetime: FileHandle?
    private var displaySleepAssertion: Process?
    private var keyboardMonitor: Any?
    private var episodeChecks: Task<Void, Never>?
    private var historyChecks: Task<Void, Never>?
    private var instanceLock: Int32 = -1
    private var terminationPending = false
    private var ready = false
    private var pendingEpisode: (profile: String, id: String)?
    private let api = CatalogueAPI(origin: URL(string: "http://127.0.0.1:8765")!, token: UUID().uuidString + UUID().uuidString)
    private lazy var model = CatalogueModel(api: api)

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard acquireInstanceLock() else {
            handleRunningCopy()
            return
        }
        startApplication()
    }

    private func handleRunningCopy() {
        let copy = Bundle.main.bundleURL
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: AppDeployment.identifier)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        guard instances.count == 1, let running = instances.first, AppDeployment.bundled,
              AppDeployment.canOfferInstallation(for: copy, manual: false),
              AppDeployment.offer(for: copy, includeInstalledCopy: false) != nil else {
            instances.first?.activate()
            NSApp.terminate(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Fauteuil est déjà ouvert"
        alert.informativeText = "Quitte la copie en cours pour installer cette version. Ta position de lecture sera conservée."
        alert.addButton(withTitle: "Quitter et continuer")
        alert.addButton(withTitle: "Garder Fauteuil ouvert").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else {
            running.activate()
            NSApp.terminate(nil)
            return
        }
        _ = running.terminate()
        Task {
            let deadline = ContinuousClock.now + .seconds(15)
            repeat {
                if acquireInstanceLock() {
                    startApplication()
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            let failure = NSAlert()
            failure.messageText = "Fauteuil est toujours ouvert"
            failure.informativeText = "Quitte Fauteuil depuis son menu, puis ouvre la nouvelle version."
            failure.addButton(withTitle: "OK")
            _ = failure.runModal()
            NSApp.terminate(nil)
        }
    }

    private func startApplication() {
        startDisplaySleepAssertion()
        model.playback.mediaControls = PlayerMediaControls(playback: model.playback)
        atmosphere.advanceCalendar(forceIcon: true)
        EpisodeAlertCenter.systemCenter?.delegate = self
        makeWindow()
        Task {
            if let window, await updates.offerInstallation(in: window, relaunch: restart) { return }
            startCatalogue()
            await checkForUpdates(manual: false)
        }
    }

    private func startDisplaySleepAssertion() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-d", "-w", String(getpid())]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // The PID binding also releases the assertion if Fauteuil exits unexpectedly.
        try? process.run()
        displaySleepAssertion = process
    }

    private func startCatalogue() {
        do {
            let process = try launchServer()
            self.server = process
            process.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.ready, !self.terminationPending else { return }
                    self.ready = false
                    self.model.failure = "La médiathèque locale s’est arrêtée. Relance Fauteuil."
                }
            }
            Task { await waitForServer(process) }
        } catch {
            model.loading = false
            model.report(error)
        }
    }

    private func makeWindow() {
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 820)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(1280, screen.width * 0.94), height: min(850, screen.height * 0.92)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.contentMinSize = NSSize(width: 480, height: 340)
        window.title = "Fauteuil"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.acceptsMouseMovedEvents = true
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        let hosting = NSHostingView(rootView: CinemaSeasonWindow(model: model, atmosphere: atmosphere))
        window.contentView = hosting
        self.window = window
        self.hosting = hosting
        // Keep playback shortcuts independent of the visibility of the control bar.
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window else { return event }
            return PlayerKeyboard.handle(event, in: window, model: self.model) ? nil : event
        }
        model.importFiles = { [weak self] in self?.showImportPanel() }
        model.toggleFullScreen = { [weak self] in self?.toggleMainWindowFullScreen() }
        window.center()
        window.setFrameUsingName("FauteuilMainWindow")
        window.setFrameAutosaveName("FauteuilMainWindow")
        installMenus()
        window.makeKeyAndOrderFront(nil)
    }

    private func launchServer() throws -> Process {
        let resources = Bundle.main.resourceURL!
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let runtime = resources.appendingPathComponent("runtime/" + architecture)
        let process = Process()
        process.currentDirectoryURL = resources
        var environment = ProcessInfo.processInfo.environment
        environment["CINEMA_IMPORT_TOKEN"] = api.token
        environment.removeValue(forKey: "CINEMA_PORT")
        #if FAUTEUIL_COMPILED_BACKEND
        let service = runtime.appendingPathComponent("bin/fauteuil-service")
        guard FileManager.default.isExecutableFile(atPath: service.path) else {
            throw CatalogueAPI.Failure(text: "Cette copie de Fauteuil est incomplète. Remplace-la par l’archive correspondant à ton Mac.")
        }
        process.executableURL = service
        environment["FAUTEUIL_RUNTIME"] = runtime.path
        // Closing the window process also closes this pipe after a force quit.
        let lifetime = Pipe()
        process.standardInput = lifetime
        environment["FAUTEUIL_LIFETIME_STDIN"] = "1"
        #else
        let bundledPython = runtime.appendingPathComponent("bin/python3")
        let requiresBundle = Bundle.main.object(forInfoDictionaryKey: "FauteuilBundledRuntime") as? Bool == true
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                          "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3", "/usr/bin/python3"]
        let hasBundle = FileManager.default.isExecutableFile(atPath: bundledPython.path)
        if requiresBundle && !hasBundle {
            throw CatalogueAPI.Failure(text: "Cette copie de Fauteuil est incomplète. Remplace-la par l’archive correspondant à ton Mac.")
        }
        guard let python = hasBundle ? bundledPython.path : candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw CatalogueAPI.Failure(text: "Python 3 est nécessaire au service local de Fauteuil.")
        }
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-m", "fauteuil"]
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["PYTHONUTF8"] = "1"
        if hasBundle {
            environment["FAUTEUIL_RUNTIME"] = runtime.path
            environment.removeValue(forKey: "PYTHONHOME")
            environment.removeValue(forKey: "PYTHONPATH")
            environment["PYTHONNOUSERSITE"] = "1"
        }
        #endif
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        #if FAUTEUIL_COMPILED_BACKEND
        serverLifetime = lifetime.fileHandleForWriting
        #endif
        return process
    }

    private func waitForServer(_ process: Process) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        while process.isRunning && !terminationPending && ProcessInfo.processInfo.systemUptime < deadline {
            let health: APIReply? = try? await api.get("api/health", timeout: 0.6)
            if health?.ok == true, process.isRunning, !terminationPending {
                ready = true
                await model.reload()
                await openPendingEpisode()
                model.refreshFeed()
                historyChecks = Task {
                    while !Task.isCancelled {
                        await model.refreshYouTubeHistory()
                        let interval = model.youtubeHistory?.syncState == "syncing" ? 15 : 60
                        do { try await Task.sleep(for: .seconds(interval)) }
                        catch { break }
                    }
                }
                episodeChecks = Task {
                    while !Task.isCancelled {
                        await model.refreshEpisodes()
                        do { try await Task.sleep(for: .seconds(300)) }
                        catch { break }
                    }
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if !terminationPending {
            model.loading = false
            model.failure = "Impossible de démarrer la médiathèque locale. Ferme les autres instances de Fauteuil et réessaie."
        }
    }

    private func acquireInstanceLock() -> Bool {
        let path = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("io.github.nicopfr.fauteuil.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return false }
        instanceLock = fd
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        atmosphere.advanceCalendar()
        if window?.isKeyWindow == true, model.playerVideo == nil { atmosphere.playEntrance() }
        if ready, [.home, .subscriptions].contains(model.destination) { model.refreshFeed() }
        if ready { Task { await checkForUpdates(manual: false) } }
    }

    func applicationDidResignActive(_ notification: Notification) { atmosphere.stopSound() }

    func windowDidBecomeKey(_ notification: Notification) {
        if model.playerVideo == nil { atmosphere.playEntrance() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { model.playerVideo == nil ? [.banner, .list] : [.list] }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let fields = response.notification.request.content.userInfo
        guard let profile = fields["profile"] as? String, let id = fields["episode"] as? String else { return }
        await showEpisode(profile: profile, id: id)
    }

    private func showEpisode(profile: String, id: String) async {
        pendingEpisode = (profile, id)
        await openPendingEpisode()
    }

    private func openPendingEpisode() async {
        guard ready, let pendingEpisode, let profile = model.profiles?.active else { return }
        self.pendingEpisode = nil
        guard pendingEpisode.profile == profile else { return }
        await model.episodeAlerts.reload(api)
        guard model.profiles?.active == profile,
              let alert = model.episodeAlerts.items.first(where: { $0.id == pendingEpisode.id }) else { return }
        if model.playerVideo != nil { await model.closePlayer() }
        model.openEpisodeAlert(alert)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillEnterFullScreen(_ notification: Notification) { model.fullScreenTransitioning = true }
    func windowWillExitFullScreen(_ notification: Notification) { model.fullScreenTransitioning = true }
    func windowDidEnterFullScreen(_ notification: Notification) { settleFullScreen(true) }
    func windowDidExitFullScreen(_ notification: Notification) { settleFullScreen(false) }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { settleFullScreen(false) }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { settleFullScreen(true) }

    private func settleFullScreen(_ fullScreen: Bool) {
        model.fullScreen = fullScreen
        model.fullScreenTransitioning = false
    }

    @objc private func toggleMainWindowFullScreen() {
        guard let window, !model.fullScreenTransitioning else { return }
        window.toggleFullScreen(nil)
    }

    @objc private func showImportPanel() {
        guard ready, let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Ajouter des vidéos à Fauteuil"
        panel.prompt = "Ajouter"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["mp4", "mov", "m4v", "webm"].compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self else { return }
            Task { await self.model.addFiles(panel.urls) }
        }
    }

    private func installMenus() {
        let main = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            menu.addItem(item)
        }
        let app = section("Fauteuil")
        add(app, "À propos de Fauteuil", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", target: NSApp)
        if AppDeployment.bundled, AppDeployment.canOfferInstallation(for: Bundle.main.bundleURL, manual: true) {
            add(app, "Installer dans Applications…", #selector(installFromMenu), "", target: self)
        }
        add(app, "Rechercher des mises à jour…", #selector(checkForUpdatesFromMenu), "", target: self)
        app.addItem(.separator())
        add(app, "Quitter Fauteuil", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        let file = section("Fichier")
        add(file, "Ajouter des vidéos…", #selector(showImportPanel), "o", target: self)
        add(file, "Fermer la fenêtre", #selector(NSWindow.performClose(_:)), "w", target: window)
        let edit = section("Édition")
        add(edit, "Annuler", Selector(("undo:")), "z")
        add(edit, "Couper", #selector(NSText.cut(_:)), "x")
        add(edit, "Copier", #selector(NSText.copy(_:)), "c")
        add(edit, "Coller", #selector(NSText.paste(_:)), "v")
        add(edit, "Tout sélectionner", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        add(edit, "Rechercher dans Fauteuil", #selector(focusSearch), "f", target: self)
        let view = section("Présentation")
        let fullscreen = NSMenuItem(title: "Basculer en plein écran", action: #selector(toggleMainWindowFullScreen), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.command, .control]
        fullscreen.target = self
        view.addItem(fullscreen)
        NSApp.mainMenu = main
    }

    @objc private func installFromMenu() {
        guard let window, !terminationPending, model.orangeCapture.phase == .idle else { return }
        Task { _ = await updates.offerInstallation(in: window, manual: true, relaunch: restart) }
    }

    @objc private func checkForUpdatesFromMenu() {
        Task { await checkForUpdates(manual: true) }
    }

    private func checkForUpdates(manual: Bool) async {
        guard let window, window.isVisible, !terminationPending,
              manual || model.playing == nil else { return }
        await updates.check(in: window, manual: manual, relaunch: restart)
    }

    private func restart(at destination: URL) throws {
        try AppDeployment.prepareRelaunch(destination, serverPID: server?.processIdentifier)
        NSApp.terminate(nil)
    }

    @objc private func focusSearch() {
        guard window?.attachedSheet == nil else { return }
        Task {
            if model.playerVideo != nil { await model.closePlayer() }
            model.focusSearch = UUID()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if server == nil { return true }
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.playing != nil || model.orangeCapture.phase != .idle else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        let finish = { [weak self] in
            guard let self, self.terminationPending else { return }
            self.terminationPending = false
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await model.orangeCapture.finish()
            await model.playback.close()
            finish()
        }
        if model.orangeCapture.phase == .idle {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let displaySleepAssertion, displaySleepAssertion.isRunning { displaySleepAssertion.terminate() }
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        episodeChecks?.cancel()
        historyChecks?.cancel()
        try? serverLifetime?.close()
        if let server, server.isRunning { server.terminate() }
        if instanceLock >= 0 { close(instanceLock) }
    }

    static func main() {
        if AppDeployment.handleRelaunch() { return }
        let app = NSApplication.shared
        let delegate = CinemaApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
