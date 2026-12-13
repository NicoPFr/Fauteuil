import AppKit
import CryptoKit

struct FauteuilRelease {
    let tag: String
    let version: FauteuilVersion
    private static let releaseBase = URL(string: "https://github.com/NicoPFr/Fauteuil/releases")!
    static let latest = releaseBase.appendingPathComponent("latest")

    init?(redirect: URL) {
        let parts = redirect.pathComponents
        guard redirect.scheme == "https", redirect.host == "github.com", redirect.port == nil,
              parts.count == 6, Array(parts.dropLast()) == ["/", "NicoPFr", "Fauteuil", "releases", "tag"],
              let tag = parts.last, tag.hasPrefix("v"), let version = FauteuilVersion(String(tag.dropFirst()))
        else { return nil }
        self.tag = tag
        self.version = version
    }

    func asset(_ name: String) -> URL {
        Self.releaseBase.appendingPathComponent("download").appendingPathComponent(tag).appendingPathComponent(name)
    }

    static func checksum(named asset: String, in manifest: String) -> String? {
        let matches = manifest.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[1] == asset || fields[1] == "*" + asset,
                  fields[0].count == 64, fields[0].allSatisfy({ $0.isASCII && $0.isHexDigit })
            else { return nil }
            return fields[0].lowercased()
        }
        return matches.count == 1 ? matches.first : nil
    }
}

@MainActor
final class AppUpdates {
    private var running = false
    private var offeringInstallation = false
    private var lastCheck: Date?
    private var offeredTag: String?
    private let deferredUpdateKey = "deferredUpdateTag"
    private let session: URLSession

    init() {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 25
        settings.timeoutIntervalForResource = 900
        session = URLSession(configuration: settings)
    }

    func offerInstallation(in window: NSWindow, manual: Bool = false, relaunch: (URL) throws -> Void) async -> Bool {
        let copy = Bundle.main.bundleURL
        guard AppDeployment.bundled, window.attachedSheet == nil, !offeringInstallation,
              AppDeployment.canOfferInstallation(for: copy, manual: manual),
              let offer = AppDeployment.offer(for: copy, includeInstalledCopy: manual) else { return false }
        offeringInstallation = true
        defer { offeringInstallation = false }
        let alert = NSAlert()
        switch offer {
        case .install:
            alert.messageText = "Installer Fauteuil dans Applications ?"
            alert.addButton(withTitle: "Installer")
        case .replace:
            alert.messageText = "Remplacer la copie installée de Fauteuil ?"
            alert.informativeText = "Ta médiathèque et tes réglages sont conservés."
            alert.addButton(withTitle: "Installer cette version")
        case .open:
            alert.messageText = "Fauteuil est déjà installé"
            alert.informativeText = "Ouvre la copie déjà présente dans Applications."
            alert.addButton(withTitle: "Ouvrir Fauteuil")
        }
        alert.addButton(withTitle: "Plus tard").keyEquivalent = "\u{1b}"
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else {
            AppDeployment.deferInstallation(of: copy)
            return false
        }
        do {
            let destination = offer.destination
            switch offer {
            case .install, .replace:
                let source = Bundle.main.bundleURL
                let replacing: Bool
                if case .replace = offer { replacing = true } else { replacing = false }
                try await Task.detached(priority: .userInitiated) {
                    try AppDeployment.install(source, at: destination, replacing: replacing)
                }.value
            case .open:
                try AppDeployment.validate(destination)
            }
            // Launch Services can present a relocated bundle through a translocated path.
            AppDeployment.deferInstallation(of: copy)
            try relaunch(destination)
            return true
        } catch {
            await message("Installation impossible", error.localizedDescription, in: window)
            return false
        }
    }

    func check(in window: NSWindow, manual: Bool, relaunch: (URL) throws -> Void) async {
        guard !running, !offeringInstallation, window.attachedSheet == nil else { return }
        let installed = AppDeployment.wasRelaunched() || AppDeployment.isInstalled(Bundle.main.bundleURL)
        guard manual || (AppDeployment.bundled && installed
                         && lastCheck.map { Date().timeIntervalSince($0) > 12 * 3600 } != false) else { return }
        running = true
        lastCheck = Date()
        defer { running = false }
        var startedDownload = false
        do {
            guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let installed = FauteuilVersion(value) else { return }
            var request = URLRequest(url: FauteuilRelease.latest)
            request.httpMethod = "HEAD"
            let (_, result) = try await session.data(for: request)
            guard let response = result as? HTTPURLResponse, response.statusCode == 200,
                  let url = response.url, let release = FauteuilRelease(redirect: url) else {
                throw AppDeployment.Failure(message: "Impossible de vérifier la dernière version sur GitHub.")
            }
            guard release.version > installed else {
                if manual { await message("Fauteuil est à jour", "Version installée \(value).", in: window) }
                return
            }
            guard window.attachedSheet == nil, window.isVisible,
                  manual || (offeredTag != release.tag && UserDefaults.standard.string(forKey: deferredUpdateKey) != release.tag)
            else { return }
            offeredTag = release.tag
            let alert = NSAlert()
            alert.messageText = "Fauteuil \(release.tag.dropFirst()) est disponible"
            alert.informativeText = "Télécharge la mise à jour, puis choisis quand redémarrer. Ta médiathèque reste en place."
            alert.addButton(withTitle: "Télécharger")
            alert.addButton(withTitle: "Plus tard")
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else {
                UserDefaults.standard.set(release.tag, forKey: deferredUpdateKey)
                return
            }
            startedDownload = true
            let stage = FileManager.default.temporaryDirectory.appendingPathComponent("fauteuil-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: stage) }
            let app = try await download(release, into: stage, in: window)
            let confirm = NSAlert()
            confirm.messageText = "La mise à jour est prête"
            confirm.addButton(withTitle: "Installer et redémarrer")
            confirm.addButton(withTitle: "Plus tard")
            guard await confirm.beginSheetModal(for: window) == .alertFirstButtonReturn else {
                UserDefaults.standard.set(release.tag, forKey: deferredUpdateKey)
                return
            }
            let current = Bundle.main.bundleURL
            let destination: URL
            let replacing: Bool
            if AppDeployment.isInstalled(current) {
                destination = current
                replacing = true
            } else if let offer = AppDeployment.offer(for: app) {
                destination = offer.destination
                if case .open = offer { try relaunch(destination); return }
                if case .replace = offer { replacing = true } else { replacing = false }
            } else {
                throw AppDeployment.Failure(message: "Place d’abord Fauteuil dans Applications pour le mettre à jour.")
            }
            try await Task.detached(priority: .userInitiated) {
                try AppDeployment.install(app, at: destination, replacing: replacing)
            }.value
            try relaunch(destination)
        } catch is CancellationError {
            return
        } catch {
            if (manual || startedDownload), (error as? URLError)?.code != .cancelled {
                await message("Mise à jour indisponible", error.localizedDescription, in: window)
            }
        }
    }

    private func download(_ release: FauteuilRelease, into stage: URL, in window: NSWindow) async throws -> URL {
        let progress = NSAlert()
        progress.messageText = "Téléchargement de Fauteuil"
        progress.informativeText = "Vérification et préparation de la mise à jour."
        let indicator = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 240, height: 16))
        indicator.isIndeterminate = true
        indicator.style = .bar
        indicator.startAnimation(nil)
        progress.accessoryView = indicator
        progress.addButton(withTitle: "Annuler")
        let task = Task {
            let suffix = AppDeployment.architecture == "arm64" ? "Apple-Silicon" : "Intel"
            let name = "Fauteuil-macOS-\(suffix).zip"
            let (manifest, response) = try await session.data(from: release.asset("SHA256SUMS.txt"))
            guard Self.validAssetResponse(response), manifest.count < 64_000,
                  let text = String(data: manifest, encoding: .utf8),
                  let checksum = FauteuilRelease.checksum(named: name, in: text) else {
                throw AppDeployment.Failure(message: "L’empreinte de l’archive pour ton Mac est introuvable.")
            }
            let (archive, transfer) = try await session.download(from: release.asset(name))
            guard Self.validAssetResponse(transfer) else {
                throw AppDeployment.Failure(message: "L’archive pour ton Mac est introuvable.")
            }
            let local = stage.appendingPathComponent(name)
            try FileManager.default.moveItem(at: archive, to: local)
            let app = try await Task.detached(priority: .userInitiated) {
                let reader = try FileHandle(forReadingFrom: local)
                defer { try? reader.close() }
                var sha = SHA256()
                while let data = try reader.read(upToCount: 1024 * 1024), !data.isEmpty { sha.update(data: data) }
                let actual = sha.finalize().map { String(format: "%02x", $0) }.joined()
                guard actual == checksum else {
                    throw AppDeployment.Failure(message: "L’archive téléchargée ne correspond pas à l’empreinte publiée.")
                }
                try AppDeployment.run("/usr/bin/ditto", ["-x", "-k", local.path, stage.path],
                                      failure: "Impossible de décompresser la mise à jour.")
                let app = stage.appendingPathComponent("Fauteuil.app")
                try AppDeployment.validate(app, version: release.version, requiresRuntime: true)
                return app
            }.value
            try Task.checkCancellation()
            return app
        }
        progress.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { task.cancel() }
        }
        defer {
            if progress.window.sheetParent === window { window.endSheet(progress.window) }
        }
        return try await task.value
    }

    private static func validAssetResponse(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, url.scheme == "https", let host = url.host, url.port == nil else { return false }
        return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    private func message(_ title: String, _ text: String, in window: NSWindow) async {
        guard window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        _ = await alert.beginSheetModal(for: window)
    }
}
