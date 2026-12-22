import AppKit
import Foundation

public struct PackageUpdater: Sendable {
    private let runner: CommandRunning
    private let homeDirectory: URL
    private let toolPaths: [String: String]
    private let environment: [String: String]?
    private let fileManager: FileManager

    public init(
        runner: CommandRunning = SystemCommandRunner(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        toolPaths: [String: String] = [:],
        environment: [String: String]? = nil,
        fileManager: FileManager = .default
    ) {
        self.runner = runner
        self.homeDirectory = homeDirectory
        self.toolPaths = toolPaths
        self.environment = environment
        self.fileManager = fileManager
    }

    private var effectiveEnvironment: [String: String] {
        environment ?? commandEnvironment()
    }

    public func update(_ package: ManagedPackage, onProgress: (@Sendable (PackageCommandProgress) -> Void)? = nil) throws {
        guard package.isOutdated else { return }
        try Self.requireAppsClosed(package)
        switch package.manager {
        case .cargoInstall:
            try run(
                firstOf: CargoToolchain(runner: runner, toolPaths: toolPaths)
                    .updateCommands(for: package.packageToken),
                onProgress: onProgress
            )
        case .rustup:
            guard let arguments = Self.rustupUpdateArguments(package) else {
                throw PackageUpdateError.unsupportedManager(.rustup)
            }
            let executable = package.identifier == "rustup:rustup" ? package.binaryPath : nil
            try run("rustup", arguments, executablePath: executable, onProgress: onProgress)
        case .apk, .apt, .dnf, .zypper, .skills:
            throw PackageUpdateError.unsupportedManager(package.manager)
        case .mise:
            guard package.identifier == "mise:mise" else { throw PackageUpdateError.unsupportedManager(.mise) }
            guard let mise = package.binaryPath ?? toolPaths["mise"] ?? firstExecutable(named: "mise") else {
                throw PackageUpdateError.missingExecutable("mise")
            }
            let arguments = ["self-update", "--yes", "--no-plugins"]
            let binary = URL(fileURLWithPath: mise).resolvingSymlinksInPath()
            if fileManager.isWritableFile(atPath: binary.path),
               fileManager.isWritableFile(atPath: binary.deletingLastPathComponent().path) {
                try run("mise", arguments, executablePath: mise, onProgress: onProgress)
            } else {
                try runAsAdministrator(mise, arguments, onProgress: onProgress)
            }
        case .macApp:
            guard let id = package.appStoreID else { throw PackageUpdateError.unsupportedManager(.macApp) }
            guard let mas = toolPaths["mas"] ?? firstExecutable(named: "mas") else {
                throw PackageUpdateError.missingExecutable("mas")
            }
            try runAsAdministrator(mas, ["upgrade", id], onProgress: onProgress)
        case .irnbru:
            try run("bru", ["upgrade", package.packageToken], onProgress: onProgress)
        case .homebrew:
            let arguments = package.identifier.hasPrefix("brew:cask:")
                ? ["upgrade", "--cask", package.packageToken]
                : ["upgrade", package.packageToken]
            try run("brew", arguments, onProgress: onProgress)
        case .npm:
            try run("npm", ["install", "-g", "\(package.packageToken)@latest"], onProgress: onProgress)
        case .pnpm:
            try run("pnpm", ["update", "-g", "--latest", package.packageToken], onProgress: onProgress)
        case .bun:
            try run("bun", ["update", "-g", "--latest", package.packageToken], onProgress: onProgress)
        case .npx:
            // npm exec with a version creates a separate pinned cache. Update the
            // scanned entry in place so plain npx invocations see the new version.
            let root = homeDirectory.appendingPathComponent(".npm/_npx").resolvingSymlinksInPath()
            guard let location = package.installLocation,
                  let version = package.latestVersion else {
                throw PackageUpdateError.failed("npm install", "Refresh the npx package list and try again.")
            }
            let installed = URL(fileURLWithPath: location)
            let entry = package.packageToken.split(separator: "/").reduce(installed) { url, _ in
                url.deletingLastPathComponent()
            }.deletingLastPathComponent().resolvingSymlinksInPath()
            guard entry.deletingLastPathComponent().path == root.path,
                  entry.appendingPathComponent("node_modules/\(package.packageToken)").path == installed.resolvingSymlinksInPath().path,
                  fileManager.fileExists(atPath: entry.path) else {
                throw PackageUpdateError.failed("npm install", "Could not locate the npx cache for \(package.displayName). Refresh and try again.")
            }
            try run("npm", ["install", "--prefix", entry.path, "\(package.packageToken)@\(version)"], onProgress: onProgress)
        case .uv:
            if package.summary == "uv-managed Python", let latestVersion = package.latestVersion {
                try run("uv", ["python", "install", latestVersion, "--color", "always"], onProgress: onProgress)
            } else {
                try run("uv", ["tool", "upgrade", package.packageToken, "--color", "always"], onProgress: onProgress)
            }
        case .pipx:
            try run("pipx", ["upgrade", package.packageToken], onProgress: onProgress)
        case .goInstall:
            try run("go", ["install", "\(package.packageToken)@latest"], onProgress: onProgress)
        case .pkgx:
            let targetSpecifier = package.latestVersion.map { "@\($0)" } ?? "@*"
            try run("pkgx", ["+\(package.packageToken)\(targetSpecifier)", "true"], onProgress: onProgress)
            if let latestVersion = package.latestVersion {
                let pkgxDirPath = PackageScanner.effectivePkgxDirectory(
                    environment: effectiveEnvironment,
                    homeDirectory: homeDirectory,
                    fileManager: fileManager
                )
                let rootURL = URL(fileURLWithPath: pkgxDirPath)
                let targetDir = rootURL.appendingPathComponent(package.packageToken).appendingPathComponent("v\(latestVersion)")
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: rootURL.path) {
                    let exists = fileManager.fileExists(atPath: targetDir.path, isDirectory: &isDir) && isDir.boolValue
                    if !exists {
                        throw PackageUpdateError.failed(
                            "pkgx +\(package.packageToken)\(targetSpecifier) true",
                            "Updated version \(latestVersion) was not found in pkgx directory after update."
                        )
                    }
                }
            }
        case .uvx:
            throw PackageUpdateError.unsupportedManager(package.manager)
        }
        PostHogTelemetry.shared.capturePackageUpdated(package)
    }

    /// Called on the worker queue for individual, bulk and remote updates.
    public static func requireAppsClosed(_ package: ManagedPackage,
        isRunning: (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) throws {
        var ids = Set(package.nativeCaskInstallation?.quitBundleIdentifiers ?? [])
        if let id = package.bundleIdentifier { ids.insert(id) }
        if let path = package.installLocation {
            var root = URL(fileURLWithPath: path)
            if root.pathExtension == "app" {
                if let id = Bundle(url: root)?.bundleIdentifier { ids.insert(id) }
            } else if package.identifier.hasPrefix("brew:cask:") {
                if !FileManager.default.fileExists(atPath: root.path),
                   root.deletingLastPathComponent().lastPathComponent == package.packageToken {
                    root.deleteLastPathComponent()
                }
                // Homebrew stores the app (often a symlink) below its versioned Caskroom directory.
                guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                    options: [.skipsPackageDescendants]) else {
                    throw NativeCaskError("Could not check whether \(package.displayName) is running. Refresh and try again.")
                }
                for case let app as URL in entries where app.pathExtension == "app" {
                    if let id = Bundle(url: app)?.bundleIdentifier { ids.insert(id) }
                }
            }
        }
        guard package.appProvenance == nil || !ids.isEmpty else {
            throw NativeCaskError("Could not identify \(package.displayName) to check whether it is running. Refresh and try again.")
        }
        guard !ids.contains(where: isRunning) else {
            throw NativeCaskError("Quit \(package.displayName), then try Update again.")
        }
    }

    public static func supports(_ package: ManagedPackage) -> Bool {
        switch package.manager {
        case .apk, .apt, .cargoInstall, .dnf, .zypper, .homebrew, .irnbru, .npm, .npx, .pnpm, .bun, .pipx, .uv, .goInstall, .pkgx: package.isOutdated
        case .macApp: package.isOutdated && package.appStoreID != nil
        case .mise: package.identifier == "mise:mise" && package.isOutdated
        case .rustup: package.isOutdated && rustupUpdateArguments(package) != nil
        case .skills, .uvx: false
        }
    }

    private static func rustupUpdateArguments(_ package: ManagedPackage) -> [String]? {
        if package.identifier == "rustup:rustup" { return ["self", "update"] }
        let prefix = "rustup:toolchain:"
        guard package.identifier.hasPrefix(prefix) else { return nil }
        let name = package.identifier.dropFirst(prefix.count)
        return name.isEmpty ? nil : ["update", "--no-self-update", "--", String(name)]
    }

    /// Runs commands in order until one succeeds, reporting each fallback as it happens. Managers
    /// whose preferred tool only covers some packages supply more than one command.
    private func run(
        firstOf commands: [PackageCommand],
        onProgress: (@Sendable (PackageCommandProgress) -> Void)?
    ) throws {
        guard let last = commands.last else { throw PackageUpdateError.missingExecutable("cargo") }
        for command in commands.dropLast() {
            do {
                return try run(command.executable, command.arguments, onProgress: onProgress)
            } catch {
                onProgress?(.output("\n\(command.displayName) failed; trying \(last.displayName).\n"))
            }
        }
        try run(last.executable, last.arguments, onProgress: onProgress)
    }

    private func run(
        _ executableName: String,
        _ arguments: [String],
        executablePath: String? = nil,
        onProgress: (@Sendable (PackageCommandProgress) -> Void)?
    ) throws {
        guard let executable = executablePath ?? toolPaths[executableName] ?? firstExecutable(named: executableName) else {
            throw PackageUpdateError.missingExecutable(executableName)
        }
        let command = ([executableName] + arguments).joined(separator: " ")
        onProgress?(.started(command: command))
        var environment = effectiveEnvironment
        if executableName == "npm" {
            // Some Node builds use an empty OpenSSL trust store. Supplement it
            // with macOS roots and show registry retries in the read-only terminal.
            let defaults = [
                "NODE_EXTRA_CA_CERTS": "/etc/ssl/cert.pem",
                "npm_config_progress": "false",
                "npm_config_loglevel": "http",
                "npm_config_fetch_retries": "1",
                "npm_config_fetch_retry_mintimeout": "1000",
                "npm_config_fetch_timeout": "30000",
            ]
            let configured = Set(environment.keys.map { $0.lowercased() })
            for (key, value) in defaults where !configured.contains(key.lowercased()) {
                environment[key] = value
            }
        }
        let options = CommandRunOptions(terminal: true, environment: environment)
        let result = try runner.run(executable, arguments, options: options) { output in
            onProgress?(.output(output))
        }
        guard result.status == 0 else {
            throw PackageUpdateError.failed(command, result.stderr.isEmpty ? result.stdout : result.stderr)
        }
    }

    private func runAsAdministrator(
        _ executable: String,
        _ arguments: [String],
        onProgress: (@Sendable (PackageCommandProgress) -> Void)?
    ) throws {
        // The output panel is read-only; let macOS collect authorization instead of sudo on a PTY.
        let script = """
        on run argv
            set command to ""
            repeat with argument in argv
                set command to command & quoted form of (contents of argument) & " "
            end repeat
            do shell script command with administrator privileges
        end run
        """
        let command = ([executable] + arguments).joined(separator: " ")
        onProgress?(.started(command: command))
        onProgress?(.output("Authorize the update in the macOS dialog.\n"))
        let result = try runner.run("/usr/bin/osascript", ["-e", script, executable] + arguments, options: CommandRunOptions()) {
            onProgress?(.output($0))
        }
        guard result.status == 0 else {
            throw PackageUpdateError.failed(command, result.stderr.isEmpty ? result.stdout : result.stderr)
        }
    }
}

/// A single command invocation, so a manager can express an ordered set of things to try.
public struct PackageCommand: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }

    /// Short label for progress messages, e.g. "cargo binstall".
    public var displayName: String {
        ([executable] + arguments.prefix(1)).joined(separator: " ")
    }

    public var displayCommand: String {
        ([executable] + arguments).joined(separator: " ")
    }
}

public enum PackageCommandProgress: Sendable, Equatable {
    case started(command: String)
    case output(String)
}

public enum PackageUpdateError: LocalizedError, Equatable {
    case missingExecutable(String)
    case unsupportedManager(PackageManagerKind)
    case failed(String, String)

    public var errorDescription: String? {
        switch self {
        case .missingExecutable(let executable):
            "Could not find \(executable)."
        case .unsupportedManager(let manager):
            "Updating \(manager.title) packages is not supported."
        case .failed(let command, let stderr):
            stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(command) failed."
                : "\(command) failed: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }
}
