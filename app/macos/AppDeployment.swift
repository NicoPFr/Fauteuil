import AppKit
import Darwin

struct FauteuilVersion: Comparable {
    private let parts: [Int]

    init?(_ value: String) {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        let numbers = segments.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == value else { return nil }
        parts = numbers
    }

    var string: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

enum AppDeployment {
    static let identifier = "io.github.nicopfr.fauteuil"
    private static let installName = "Fauteuil.app"
    private static let relaunchFlag = "--fauteuil-relaunch"
    private static let installedLaunchFlag = "--fauteuil-installed-launch"
    private static let deferredInstallKey = "deferredInstallationBuild"
    private static let files = FileManager.default

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    enum InstallOffer {
        case install(URL), replace(URL), open(URL)

        var destination: URL {
            switch self {
            case .install(let url), .replace(let url), .open(let url): return url
            }
        }
    }

    static var bundled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "FauteuilBundledRuntime") as? Bool == true
    }

    static var architecture: String {
        var flag: Int32 = 0
        var size = MemoryLayout.size(ofValue: flag)
        return sysctlbyname("hw.optional.arm64", &flag, &size, nil, 0) == 0 && flag == 1 ? "arm64" : "x86_64"
    }

    static var applicationsFolders: [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
    }

    static func isInstalled(_ url: URL, in folders: [URL] = applicationsFolders) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return folders.contains {
            let folder = $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return path.count > folder.count && path.starts(with: folder)
        }
    }

    private static func installationPlist(at url: URL) -> [String: Any]? {
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func installedIdentity(_ plist: [String: Any]) -> (version: FauteuilVersion, build: Int)? {
        guard plist["CFBundleIdentifier"] as? String == identifier,
              let version = (plist["CFBundleShortVersionString"] as? String).flatMap(FauteuilVersion.init)
        else { return nil }
        return (version, (plist["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0)
    }

    static func installedIdentity(_ url: URL) -> (version: FauteuilVersion, build: Int)? {
        installationPlist(at: url).flatMap(installedIdentity)
    }

    static func wasRelaunched(arguments: [String] = CommandLine.arguments) -> Bool {
        arguments.dropFirst().contains(installedLaunchFlag)
    }

    static func canOfferInstallation(for source: URL, manual: Bool, arguments: [String] = CommandLine.arguments,
                                     in folders: [URL] = applicationsFolders, defaults: UserDefaults = .standard) -> Bool {
        guard !wasRelaunched(arguments: arguments), !isInstalled(source, in: folders),
              let build = installationBuild(of: source) else { return false }
        return manual || defaults.string(forKey: deferredInstallKey) != build
    }

    static func deferInstallation(of source: URL, defaults: UserDefaults = .standard) {
        if let build = installationBuild(of: source) { defaults.set(build, forKey: deferredInstallKey) }
    }

    private static func installationBuild(of url: URL) -> String? {
        installedIdentity(url).map { "\($0.version.string).\($0.build)" }
    }

    @MainActor
    static func relaunchConfiguration() -> NSWorkspace.OpenConfiguration {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.allowsRunningApplicationSubstitution = false
        options.arguments = [installedLaunchFlag]
        return options
    }

    static func offer(for source: URL, in folders: [URL] = applicationsFolders,
                      includeInstalledCopy: Bool = true) -> InstallOffer? {
        guard !isInstalled(source, in: folders), let current = installedIdentity(source) else { return nil }
        let destinations = folders.map { $0.appendingPathComponent(installName, isDirectory: true) }
        let existing = destinations.compactMap { url in installedIdentity(url).map { (url, $0) } }
            .max { ($0.1.version, $0.1.build) < ($1.1.version, $1.1.build) }
        if let (url, identity) = existing {
            if (identity.version, identity.build) < (current.version, current.build) { return .replace(url) }
            return includeInstalledCopy ? .open(url) : nil
        }
        let vacant = destinations.filter { !files.fileExists(atPath: $0.path) }
        let writable = vacant.first { files.isWritableFile(atPath: $0.deletingLastPathComponent().path) }
        if let url = writable ?? vacant.last { return .install(url) }
        return nil
    }

    static func validate(_ url: URL, version: FauteuilVersion? = nil, requiresRuntime: Bool = false) throws {
        // Bundle instances cache their Info.plist even if the app at that URL is replaced.
        guard let plist = installationPlist(at: url),
              let identity = installedIdentity(plist), version == nil || identity.version == version,
              let executable = plist["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable != ".", executable != "..", !executable.contains("/"),
              files.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/\(executable)").path) else {
            throw Failure(message: "Cette copie de Fauteuil est invalide.")
        }
        if requiresRuntime {
            let runtime = url.appendingPathComponent("Contents/Resources/runtime/\(architecture)/bin")
            let compiled = plist["FauteuilCompiledService"] as? Bool == true
            let tools = compiled ? ["fauteuil-service", "ffmpeg", "ffprobe"] : ["python3"]
            guard tools.allSatisfy({ files.isExecutableFile(atPath: runtime.appendingPathComponent($0).path) }) else {
                throw Failure(message: "Cette mise à jour ne correspond pas à ton Mac.")
            }
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", url.path],
                failure: "La signature de cette copie de Fauteuil n’a pas pu être vérifiée.")
    }

    static func install(_ source: URL, at destination: URL, replacing: Bool) throws {
        let parent = destination.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".fauteuil-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        let copy = stage.appendingPathComponent(installName, isDirectory: true)
        try run("/usr/bin/ditto", [source.path, copy.path], failure: "Impossible de copier Fauteuil dans Applications.")
        try validate(copy, requiresRuntime: true)

        if replacing {
            guard let previous = installedIdentity(destination), let next = installedIdentity(copy),
                  (previous.version, previous.build) < (next.version, next.build) else {
                throw Failure(message: "La version installée de Fauteuil a changé. Relance la vérification.")
            }
            // Swap atomically so a failed replacement cannot remove the installed copy.
            guard renamex_np(copy.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try files.moveItem(at: copy, to: destination)
        }
    }

    static func prepareRelaunch(_ app: URL, serverPID: Int32?) throws {
        let helper = Process()
        helper.executableURL = Bundle(url: app)?.executableURL
        guard helper.executableURL != nil else { throw Failure(message: "Impossible de relancer Fauteuil.") }
        helper.arguments = [relaunchFlag, String(getpid()), String(serverPID ?? 0), app.standardizedFileURL.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    @MainActor
    static func handleRelaunch() -> Bool {
        let args = CommandLine.arguments
        guard args.count > 1, args[1] == relaunchFlag else { return false }
        guard args.count == 4 || args.count == 5, let previous = Int32(args[2]), let server = Int32(args[3]),
              previous > 1, server == 0 || server > 1 else { return true }
        let destination = args.count == 5 ? URL(fileURLWithPath: args[4], isDirectory: true) : Bundle.main.bundleURL
        guard isInstalled(destination), installedIdentity(destination) != nil else { return true }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while ProcessInfo.processInfo.systemUptime < deadline {
            if processExited(previous), server == 0 || processExited(server) {
                openInstalledCopy(at: destination)
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    private static func processExited(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            // An exited process may remain visible until its parent reaps it.
            return info.pbi_status == UInt32(SZOMB)
        }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    @MainActor
    private static func openInstalledCopy(at destination: URL) {
        // Launch Services invokes this callback on a concurrent queue.
        let completed = DispatchSemaphore(value: 0)
        let callback: @Sendable (NSRunningApplication?, Error?) -> Void = { _, _ in completed.signal() }
        NSWorkspace.shared.openApplication(at: destination, configuration: relaunchConfiguration(),
                                           completionHandler: callback)
        _ = completed.wait(timeout: .now() + .seconds(10))
    }

    static func run(_ tool: String, _ arguments: [String], failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(message: failure) }
    }
}
