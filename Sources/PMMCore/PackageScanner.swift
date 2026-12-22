import Foundation

public enum PackageScanMode: Sendable {
    case local
    case fresh
    case freshIgnoringCache

    var isFresh: Bool { self != .local }
    var ignoresCache: Bool { self == .freshIgnoringCache }
}

public struct PackageManagerScanResult: Sendable {
    public let manager: PackageManagerKind
    public let packages: [ManagedPackage]
    public let errors: [String]

    public init(manager: PackageManagerKind, packages: [ManagedPackage], errors: [String] = []) {
        self.manager = manager
        self.packages = packages
        self.errors = errors
    }
}

// FileManager is only used for concurrent, read-only filesystem inspection.
public struct PackageScanner: @unchecked Sendable {
    private let runner: CommandRunning
    private let fileManager: FileManager
    private let homeDirectory: URL
    private let toolPaths: [String: String]
    private let environment: [String: String]?
    private let applicationDirectories: [URL]
    private let urlSession: URLSession
    private let appVersionCacheURL: URL

    public init(
        runner: CommandRunning = SystemCommandRunner(),
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        toolPaths: [String: String] = [:],
        environment: [String: String]? = nil,
        applicationDirectories: [URL]? = nil,
        urlSession: URLSession = .shared,
        appVersionCacheURL: URL? = nil
    ) {
        self.runner = runner
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory
        self.toolPaths = toolPaths
        self.environment = environment
        self.applicationDirectories = applicationDirectories ?? [
            fileManager.urls(for: .applicationDirectory, in: .localDomainMask).first,
            fileManager.urls(for: .applicationDirectory, in: .userDomainMask).first,
        ].compactMap { $0 }
        self.urlSession = urlSession
        self.appVersionCacheURL = appVersionCacheURL
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Package Manager Manager/mac-app-version-cache.json")
    }

    public func inventory(database: PackageDatabase, mode: PackageScanMode = .fresh) async -> PackageInventory {
        let generatedAt = Date()
        var errorsByManager: [PackageManagerKind: [String]] = [:]
        var packages: [ManagedPackage] = []
        for await result in results(for: Set(PackageManagerKind.localCases), database: database, mode: mode) {
            packages += result.packages
            errorsByManager[result.manager] = result.errors
        }

        return PackageInventory(
            generatedAt: generatedAt,
            packages: packages.sorted {
                if $0.manager != $1.manager { return $0.manager.rawValue < $1.manager.rawValue }
                return packageDisplayOrder($0, $1)
            },
            errors: PackageManagerKind.localCases.flatMap { errorsByManager[$0] ?? [] }
        )
    }

    public func results(
        for managers: Set<PackageManagerKind>,
        database: PackageDatabase,
        mode: PackageScanMode
    ) -> AsyncStream<PackageManagerScanResult> {
        AsyncStream { continuation in
            let task = Task {
                // Every manager finds its tool by PATH, and a Finder-launched app inherits
                // launchd's, so resolve the login shell's once before any of them run.
                _ = await ShellEnvironment.shared.resolvedSearchPaths()
                await withTaskGroup(of: PackageManagerScanResult.self) { group in
                    for manager in managers {
                        group.addTask {
                            await scanOnUtilityQueue(manager, database: database, mode: mode)
                        }
                    }
                    for await result in group {
                        guard !Task.isCancelled else { break }
                        continuation.yield(result)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// `cargoStatus` is for tests: `toolPaths` can force a tool present but has no way to say one
    /// is absent, so without it a test asserting the missing-helper path silently depends on
    /// whether the machine running the suite happens to have cargo-update installed.
    public func scanCargoInstall(
        database: PackageDatabase,
        cargoStatus: CargoToolchainStatus? = nil,
        onWarning: ((String) -> Void)? = nil
    ) throws -> [ManagedPackage] {
        guard let cargo = executable(named: "cargo") else { return [] }
        let result = try runner.run(cargo, ["install", "--list", "--color", "never"])
        guard result.status == 0 else { return [] }
        // cargo itself cannot report what is out of date, so this is only populated when the user
        // has opted into cargo-update. Crates it cannot resolve (git and path installs) are absent,
        // and fall back to the curated catalog's version.
        var latest: [String: String] = [:]
        do {
            latest = try CargoToolchain(runner: runner, toolPaths: toolPaths).latestVersions(status: cargoStatus)
        } catch CargoToolchainError.helperUnavailable {
            // Not installed is the ordinary case, and the offer card is how we ask about it.
        } catch {
            // Anything else means cargo-update ran and failed — an offline or slow registry, a
            // broken config, a held package-cache lock. Swallowing it empties Outdated for every
            // crate outside the curated catalog, which reads to the user as "all up to date"
            // rather than "the check did not happen".
            onWarning?("cargo-update could not check for updates: \(error.localizedDescription)")
        }
        return parseCargoInstallList(result.stdout, latestVersions: latest)
    }

    public func scanRustup(
        database: PackageDatabase, mode: PackageScanMode = .fresh, onWarning: ((String) -> Void)? = nil
    ) throws -> [ManagedPackage] {
        guard let rustup = executable(named: "rustup") else { return [] }
        let updates = mode.isFresh ? rustupUpdates(rustup, onWarning: onWarning) : [:]
        let rustupPackage = rustupPackage(rustup, update: updates["rustup"])
        let result = try runner.run(rustup, ["toolchain", "list", "-v"])
        guard result.status == 0 else { return [rustupPackage] }
        return [rustupPackage] + result.stdout.split(whereSeparator: \.isNewline).compactMap { line in
            rustupToolchain(String(line), rustup: rustup, updates: updates)
        }
    }

    private func scanIrnBru(database: PackageDatabase, mode: PackageScanMode, warn: (String) -> Void) throws -> [ManagedPackage] {
        guard let bru = executable(named: "bru") else { return [] }
        let installed = try runner.run(bru, ["list"])
        guard installed.status == 0 else {
            warn("bru list: " + installed.stderr)
            return []
        }

        // Both commands print name, version, then install path or available version.
        func rows(_ output: String) -> [[Substring]] {
            output.split(whereSeparator: \.isNewline).map {
                $0.split(whereSeparator: \.isWhitespace)
            }.filter { $0.count == 3 }
        }

        var updates: [String: String] = [:]
        if mode.isFresh && !installed.stdout.isEmpty {
            do {
                let result = try runner.run(bru, ["outdated"])
                // A failed lookup for one formula still leaves valid updates on stdout.
                if result.status != 0 { warn("bru outdated: " + result.stderr) }
                for row in rows(result.stdout) { updates[String(row[0])] = String(row[2]) }
            } catch {
                warn(error.localizedDescription)
            }
        }

        return rows(installed.stdout).map { row in
            let name = String(row[0])
            let metadata = database.metadata(for: .irnbru, name: name)
            let location = String(row[2])
            let bin = URL(fileURLWithPath: location).appendingPathComponent("bin")
            let binaries = (try? fileManager.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil))?
                .filter { fileManager.isExecutableFile(atPath: $0.path) }
                .sorted { $0.path < $1.path } ?? []
            return ManagedPackage(
                manager: .irnbru, identifier: "bru:\(name)", displayName: name,
                installedVersion: String(row[1]), latestVersion: updates[name],
                summary: metadata?.summary, category: metadata?.category,
                homepage: metadata?.homepage, docs: metadata?.docs, repo: metadata?.repo,
                lastUpdatedAt: metadata?.lastUpdatedAt, pulseKind: metadata?.pulseKind,
                installLocation: location, binaryPath: binaries.first?.path,
                executableNames: binaries.map(\.lastPathComponent)
            )
        }
    }

    public func scanHomebrew(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanHomebrew(database: database, mode: .fresh)
    }

    private func scanHomebrew(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let brew = executable(named: "brew") else { return [] }
        let outdated: (formulae: [String: String], casks: [String: String]) = mode.isFresh
            ? try homebrewOutdated(brew)
            : ([:], [:])
        let prefix = successfulBrewLine(brew, ["--prefix"])
        let result = try runBrew(brew, ["info", "--json=v2", "--installed"])
        guard result.status == 0,
              let data = result.stdout.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let binaries = homebrewFormulaBinaryPaths(prefix: prefix)
        return homebrewInstalledFormulae(raw["formulae"], outdated: outdated.formulae, binaries: binaries, prefix: prefix, database: database)
            + homebrewInstalledCasks(raw["casks"], outdated: outdated.casks, prefix: prefix, database: database)
    }

    public func homebrewPrefix() -> String? {
        guard let brew = executable(named: "brew") else { return nil }
        return successfulBrewLine(brew, ["--prefix"])
    }

    public func scanNPM(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanNPM(database: database, mode: .fresh)
    }

    public func scanMise(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanMise(database: database, mode: .fresh)
    }

    private func scanMise(database _: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let mise = executable(named: "mise") else { return [] }
        let misePackages = misePackage(mise, mode: mode).map { [$0] } ?? []
        let result = try runner.run(mise, ["ls", "--installed", "--json"])
        guard result.status == 0, let tools = jsonObject(result.stdout) else { return misePackages }

        return misePackages + ManagedPackage.consolidatingInstalledVersions(in: tools.flatMap { (tool: String, value: Any) -> [ManagedPackage] in
            guard let versions = value as? [[String: Any]] else { return [] }
            return versions.compactMap { row in
                guard let version = row["version"] as? String,
                      let installPath = row["install_path"] as? String else { return nil }
                let executable = miseExecutableName(for: tool)
                return ManagedPackage(
                    manager: .mise,
                    identifier: "mise:\(tool)",
                    displayName: miseDisplayName(for: tool),
                    installedVersion: version,
                    latestVersion: nil,
                    summary: "mise managed \(tool)",
                    category: "language-runtime",
                    homepage: "https://mise.jdx.dev/lang/\(tool).html",
                    docs: "https://mise.jdx.dev/",
                    installLocation: installPath,
                    binaryPath: "\(installPath)/bin/\(executable)"
                )
            }
        })
    }

    private func misePackage(_ mise: String, mode: PackageScanMode) -> ManagedPackage? {
        // Homebrew already inventories its own copy, including symlinks into the Cellar.
        let binary = URL(fileURLWithPath: mise).resolvingSymlinksInPath()
        guard !binary.pathComponents.contains("Cellar") else { return nil }
        let output = successfulLine(mise, mode.isFresh ? ["version", "--json"] : ["--version"])
        let info = output.flatMap(jsonObject)
        let version = (mode.isFresh ? info?["version"] as? String : output)?
            .split(whereSeparator: \.isWhitespace).first.map(String.init)
        guard let version else { return nil }
        let latest = info?["latest"] as? String
        return ManagedPackage(
            manager: .mise,
            identifier: "mise:mise",
            displayName: "mise",
            installedVersion: version,
            latestVersion: latest.map { $0.compare(version, options: .numeric) == .orderedDescending ? $0 : version },
            summary: "Development tool version manager",
            category: "developer-tools",
            homepage: "https://mise.jdx.dev/",
            docs: "https://mise.jdx.dev/",
            repo: "https://github.com/jdx/mise",
            installLocation: binary.deletingLastPathComponent().path,
            binaryPath: mise
        )
    }

    // A shim (e.g. IrnBru) can run a different npm than the copy in the global tree.
    // Only npm itself reports the version of the CLI used for package actions.
    static func npmInstalledVersion(name: String, listed: String?, cli: @autoclosure () -> String?) -> String? {
        guard name == "npm", let active = cli(),
              active.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?$"#, options: .regularExpression) != nil
        else { return listed }
        return active
    }

    private func scanNPM(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let npm = executable(named: "npm") else { return [] }
        let root = successfulLine(npm, ["root", "-g"])
        let prefix = successfulLine(npm, ["prefix", "-g"])
        let bin = prefix.map { "\($0)/bin" }
        let outdated = mode.isFresh ? npmOutdated(npm) : [:]
        let result = try runner.run(npm, ["ls", "-g", "--depth=0", "--json"])
        guard let json = jsonObject(result.stdout),
              let dependencies = json["dependencies"] as? [String: Any] else { return [] }

        return dependencies.compactMap { name, raw in
            guard let body = raw as? [String: Any] else { return nil }
            let version = Self.npmInstalledVersion(name: name, listed: body["version"] as? String,
                cli: successfulLine(npm, ["--version"]))
            let curation = database.metadata(for: .npm, name: name)
            let installLocation = root.map { "\($0)/\(name)" }
            let package = installLocation.flatMap { readPackageJSON(URL(fileURLWithPath: $0).appendingPathComponent("package.json")) }
            return ManagedPackage(
                manager: .npm,
                identifier: "npm:\(name)",
                displayName: name,
                installedVersion: version,
                latestVersion: outdated[name],
                summary: package?.summary,
                category: curation?.category,
                homepage: package?.homepage,
                docs: nil,
                repo: package?.repo,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: installLocation,
                binaryPath: name == "npm" ? npm : npmBinaryPath(packageName: name, root: root, bin: bin)
            )
        }
    }

    public func scanPNPM(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanPNPM(database: database, mode: .fresh)
    }

    private func scanPNPM(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let pnpm = executable(named: "pnpm") else { return [] }
        let bin = successfulLine(pnpm, ["bin", "-g"])
            ?? environment?["PNPM_HOME"]
            ?? [homeDirectory.appendingPathComponent("Library/pnpm").path,
                homeDirectory.appendingPathComponent(".local/share/pnpm").path].first { fileManager.directoryExists(atPath: $0) }
        let root = successfulLine(pnpm, ["root", "-g"])
        let outdated = mode.isFresh ? pnpmOutdated(pnpm) : [:]
        let result = try runner.run(pnpm, ["list", "-g", "--depth=0", "--json"])
        guard result.status == 0 else { return [] }

        let dependencies = Self.parsePNPMDependencies(result.stdout)
        return dependencies.compactMap { name, dependency in
            let version = dependency.version
            let curation = database.metadata(for: .pnpm, name: name)
            let installLocation = dependency.path ?? root.map { "\($0)/\(name)" }
            let package = installLocation.flatMap { readPackageJSON(URL(fileURLWithPath: $0).appendingPathComponent("package.json")) }
            return ManagedPackage(
                manager: .pnpm,
                identifier: "pnpm:\(name)",
                displayName: name,
                installedVersion: version ?? package?.version,
                latestVersion: outdated[name],
                summary: package?.summary,
                category: curation?.category,
                homepage: package?.homepage,
                docs: nil,
                repo: package?.repo,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: installLocation,
                binaryPath: pnpmBinaryPath(packageName: name, installLocation: installLocation, bin: bin)
            )
        }
    }

    public func scanBun(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanBun(database: database, mode: .fresh)
    }

    private func scanBun(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let bun = executable(named: "bun") else { return [] }
        let binDir = successfulLine(bun, ["pm", "bin", "-g"]) ?? homeDirectory.appendingPathComponent(".bun/bin").path
        let outdated = mode.isFresh ? bunOutdated(bun) : [:]
        let result = try runner.run(bun, ["pm", "ls", "-g", "--cwd", homeDirectory.path])
        guard result.status == 0 else { return [] }

        let parsed = Self.parseBunList(result.stdout)
        guard !parsed.packages.isEmpty else { return [] }

        let rootDir = parsed.rootDirectory ?? homeDirectory.path

        return parsed.packages.compactMap { name, version in
            let curation = database.metadata(for: .bun, name: name)
            let installLocation = "\(rootDir)/node_modules/\(name)"
            let packageURL = URL(fileURLWithPath: installLocation)
            let package = readPackageJSON(packageURL.appendingPathComponent("package.json"))
            let binaryPath = bunBinaryPath(packageName: name, packageURL: packageURL, binDir: binDir)

            return ManagedPackage(
                manager: .bun,
                identifier: "bun:\(name)",
                displayName: name,
                installedVersion: package?.version ?? version,
                latestVersion: outdated[name],
                summary: package?.summary,
                category: curation?.category,
                homepage: package?.homepage,
                docs: nil,
                repo: package?.repo,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: installLocation,
                binaryPath: binaryPath
            )
        }
    }

    static func parseBunList(_ stdout: String) -> (rootDirectory: String?, packages: [(name: String, version: String)]) {
        var rootDirectory: String?
        var packages: [(name: String, version: String)] = []

        let lines = stdout.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if rootDirectory == nil, let range = trimmed.range(of: " node_modules") {
                rootDirectory = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                continue
            }

            let content = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " ├─└│\t"))
            guard let atIndex = content.dropFirst().firstIndex(of: "@") else { continue }
            let name = String(content[..<atIndex])
            let version = String(content[content.index(after: atIndex)...])
            guard !name.isEmpty, !version.isEmpty else { continue }
            packages.append((name, version))
        }

        return (rootDirectory, packages)
    }

    static func parseBunOutdated(_ stdout: String) -> [String: String] {
        var outdated: [String: String] = [:]
        let lines = stdout.components(separatedBy: .newlines)
        for line in lines {
            let parts = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 5 else { continue }
            let name = parts[1]
            let latest = parts[4]
            if name.lowercased() == "package" || name.allSatisfy({ $0 == "-" }) || name.isEmpty {
                continue
            }
            if !latest.isEmpty && !latest.allSatisfy({ $0 == "-" }) {
                outdated[name] = latest
            }
        }
        return outdated
    }

    private func bunOutdated(_ bun: String) -> [String: String] {
        guard let stdout = try? runner.run(bun, ["outdated", "-g", "--cwd", homeDirectory.path]).stdout else { return [:] }
        return Self.parseBunOutdated(stdout)
    }

    private func bunBinaryPath(packageName: String, packageURL: URL, binDir: String?) -> String? {
        guard let binDir else { return nil }
        let packageJSON = packageURL.appendingPathComponent("package.json")
        let fallbackName = packageName.components(separatedBy: "/").last ?? packageName
        let binNames = npmBinNames(from: packageJSON, fallback: fallbackName)
        return binNames
            .map { "\(binDir)/\($0)" }
            .first { fileManager.fileExists(atPath: $0) }
    }
    public func scanNPX(database: PackageDatabase) throws -> [ManagedPackage] {
        let cache = homeDirectory.appendingPathComponent(".npm/_npx", isDirectory: true)
        guard let cacheEntries = try? fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) else {
            return []
        }

        let packages = cacheEntries.flatMap { entry -> [ManagedPackage] in
            let modules = entry.appendingPathComponent("node_modules", isDirectory: true)
            guard let allNames = try? fileManager.contentsOfDirectory(atPath: modules.path) else { return [] }
            let manifest = entry.appendingPathComponent("package.json")
            let json = (try? Data(contentsOf: manifest)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            // npm rewrites dependencies to ranges even for bare requests. Only _npx
            // records whether the caller actually specified a version, range or tag.
            let requests = (json?["_npx"] as? [String: Any])?["packages"] as? [String]
            let names = packageLockRootDependencyNames(entry.appendingPathComponent("package-lock.json"))
                ?? (json?["dependencies"] as? [String: Any])?.keys.sorted() ?? allNames
            return names.flatMap { packageNames(in: modules, name: $0) }.compactMap { packageURL in
                guard let package = readPackageJSON(packageURL.appendingPathComponent("package.json")) else { return nil }
                let name = package.name
                let curation = database.metadata(for: .npx, name: name)
                return ManagedPackage(
                    manager: .npx,
                    identifier: "npx:\(name)",
                    displayName: name,
                    installedVersion: package.version,
                    latestVersion: nil,
                    summary: package.summary,
                    category: curation?.category,
                    homepage: package.homepage,
                    docs: nil,
                    repo: package.repo,
                    lastUpdatedAt: curation?.lastUpdatedAt,
                    pulseKind: curation?.pulseKind,
                    installLocation: packageURL.path,
                    binaryPath: nil,
                    npxTracksLatest: requests.map { $0.contains(name) || $0.contains(name + "@latest") } ?? true
                )
            }
        }
        return ManagedPackage.consolidatingInstalledVersions(in: packages)
    }

    public func scanSkills(database: PackageDatabase) throws -> [ManagedPackage] {
        let repositories = skillRepositories()
        let installed = [
            homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true),
            homeDirectory.appendingPathComponent(".codex/skills", isDirectory: true),
        ].flatMap { root in
            (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        }.filter {
            fileManager.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path)
        }
        if !installed.isEmpty {
            return Dictionary(grouping: installed, by: \.lastPathComponent)
                .map { name, locations in
                    ManagedPackage(
                        manager: .skills,
                        identifier: "skills:global:\(name)",
                        displayName: name,
                        installedVersion: "installed",
                        latestVersion: nil,
                        summary: "Global agent skill",
                        category: "developer-tools",
                        repo: repositories[name],
                        installLocation: locations[0].path
                    )
                }
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }

        let executable: String
        let prefix: [String]
        if let skills = toolPaths["skills"] {
            executable = skills
            prefix = []
        } else if let npx = toolPaths["npx"] {
            executable = npx
            prefix = ["--yes", "skills"]
        } else if let skills = firstExecutable(named: "skills") {
            executable = skills
            prefix = []
        } else if let npx = firstExecutable(named: "npx") {
            executable = npx
            prefix = ["--yes", "skills"]
        } else {
            return []
        }
        let global = try runner.run(executable, prefix + ["list", "--global"])
        return global.status == 0 ? parseSkillsList(global.stdout, repositories: repositories) : []
    }

    public func scanNPX(database: PackageDatabase, npmRegistryClient: NPMRegistryClient) async throws -> [ManagedPackage] {
        try await freshNPX(database: database, registry: npmRegistryClient).packages
    }

    private func freshNPX(database: PackageDatabase, registry: NPMRegistryClient? = nil) async throws -> PackageManagerScanResult {
        let packages = try await runBlocking(qos: .utility) {
            Result { try scanNPX(database: database) }
        }.get()
        let tracked = packages.filter { $0.npxTracksLatest == true }
        guard !tracked.isEmpty else { return PackageManagerScanResult(manager: .npx, packages: packages) }
        let npm = await runBlocking(qos: .utility) { executable(named: "npm") }
        var versions: [String: String] = [:]
        var metadata: [String: PackageMetadata] = [:]
        // Bound simultaneous npm processes. A missing package or a registry timeout
        // must not discard successful lookups for unrelated cache entries.
        for start in stride(from: 0, to: tracked.count, by: 4) {
            try Task.checkCancellation()
            await withTaskGroup(of: (String, String?, PackageMetadata?).self) { group in
                for package in tracked[start...].prefix(4) {
                    let name = package.packageToken
                    group.addTask {
                        let version = await runBlocking(qos: .utility) {
                            npm.flatMap { npxLatestVersion(package, npm: $0) }
                        }
                        return (name, version, try? await registry?.metadata(for: name))
                    }
                }
                for await (name, version, details) in group {
                    versions[name] = version
                    metadata[name] = details
                }
            }
        }
        let missing = tracked.map(\.packageToken).filter { versions[$0] == nil }
        let errors = missing.isEmpty ? [] : ["npm could not check npx updates for \(missing.joined(separator: ", "))."]
        return PackageManagerScanResult(manager: .npx, packages: packages.map {
            $0.applyingNPXSourceMetadata(metadata[$0.packageToken], latestVersion: versions[$0.packageToken])
        }, errors: errors)
    }

    // npm view returns the raw tag even when min-release-age or before blocks it.
    // Use the install prefix so npm applies the same configuration during discovery.
    private func npxLatestVersion(_ package: ManagedPackage, npm: String) -> String? {
        guard let entry = package.npxCacheEntry(in: homeDirectory) else { return nil }
        let name = package.packageToken
        let arguments = ["outdated", "--json", "--fetch-retries=0", "--fetch-timeout=8000", "--prefix", entry.path, "--", name]
        guard let result = try? runner.run(npm, arguments, options: CommandRunOptions(inactivityTimeout: 12)),
              result.status == 0 || result.status == 1,
              let report = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] else { return nil }
        // npm exits 1 for available updates and omits current packages.
        if result.status == 0 && report.isEmpty { return package.installedVersion }
        guard let row = report[name] as? [String: Any],
              let version = row["latest"] as? String, !version.isEmpty else { return nil }
        return version
    }

    public func scanUV(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanUV(database: database, mode: .fresh)
    }

    private func scanUV(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let uv = executable(named: "uv") else { return [] }
        let toolDir = successfulLine(uv, ["tool", "dir", "--offline", "--color", "never"])
        let pythonDir = successfulLine(uv, ["python", "dir", "--offline", "--color", "never"])
        return try uvTools(uv, toolDir: toolDir, includeOutdated: mode.isFresh, database: database) + uvPythons(uv, pythonDir: pythonDir)
    }

    public func scanUVX(database: PackageDatabase) throws -> [ManagedPackage] {
        guard let uv = executable(named: "uv"),
              let cacheDir = successfulLine(uv, ["cache", "dir"]) else { return [] }
        let environments = URL(fileURLWithPath: cacheDir).appendingPathComponent("environments-v2", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(at: environments, includingPropertiesForKeys: nil) else { return [] }

        return entries.flatMap { entry -> [ManagedPackage] in
            guard !entry.lastPathComponent.hasPrefix(".") else { return [] }
            return uvxEnvironmentRoots(entry).compactMap { environment in
                let fallbackName = uvxDisplayName(entry.lastPathComponent)
                let dist = matchingDistInfo(in: environment, packageName: fallbackName) ?? requestedDistInfo(in: environment) ?? singleDistInfo(in: environment)
                guard dist != nil || !isUVXCacheHash(entry.lastPathComponent) else { return nil }
                let name = dist?.name ?? fallbackName
                return ManagedPackage(
                    manager: .uvx,
                    identifier: "uvx:\(name)",
                    displayName: name,
                    installedVersion: dist?.version,
                    latestVersion: nil,
                    summary: dist?.summary ?? "uvx cached tool environment",
                    category: "developer-tools",
                    homepage: dist?.homepage,
                    installLocation: environment.path,
                    binaryPath: uvxBinaryPath(in: environment, preferredName: name)
                )
            }
        }
    }

    public func scanPipx(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanPipx(database: database, mode: .fresh)
    }

    private func scanPipx(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let pipx = executable(named: "pipx") else { return [] }
        let outdated = mode.isFresh ? pipxOutdated(pipx) : [:]
        let result = try runner.run(pipx, ["list", "--json"])
        guard result.status == 0 else { return [] }
        return Self.parsePipxList(result.stdout, outdated: outdated, database: database)
    }

    static func parsePipxList(_ stdout: String, outdated: [String: String] = [:], database: PackageDatabase? = nil) -> [ManagedPackage] {
        guard let data = stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let venvs = json["venvs"] as? [String: Any] else { return [] }

        return venvs.compactMap { envName, rawVenv in
            guard let venv = rawVenv as? [String: Any],
                  let metadata = venv["metadata"] as? [String: Any],
                  let mainPackage = metadata["main_package"] as? [String: Any],
                  let packageName = mainPackage["package"] as? String else { return nil }

            let version = mainPackage["package_version"] as? String
            let appPaths = (mainPackage["app_paths"] as? [[String: Any]])?.compactMap { $0["__Path__"] as? String } ?? []
            let binaryPath = appPaths.first
            let installLocation = binaryPath.flatMap { path -> String? in
                let url = URL(fileURLWithPath: path)
                return url.deletingLastPathComponent().deletingLastPathComponent().path
            }

            let rawSuffix = mainPackage["suffix"] as? String
            let suffix = rawSuffix?.isEmpty == false ? rawSuffix : nil
            let suffixedPackageName = suffix.map { packageName + $0 }
            let normalizedEnvName = envName.replacingOccurrences(of: "-", with: "_")
            let denormalizedEnvName = envName.replacingOccurrences(of: "_", with: "-")
            let apps = (mainPackage["apps"] as? [String]) ?? []

            var candidateKeys = [envName]
            if let suffixedPackageName {
                candidateKeys.append(suffixedPackageName)
                candidateKeys.append(suffixedPackageName.replacingOccurrences(of: "-", with: "_"))
                candidateKeys.append(suffixedPackageName.replacingOccurrences(of: "_", with: "-"))
            }
            candidateKeys.append(normalizedEnvName)
            candidateKeys.append(denormalizedEnvName)
            candidateKeys.append(contentsOf: apps)
            if suffix == nil {
                candidateKeys.append(packageName)
                candidateKeys.append(packageName.replacingOccurrences(of: "-", with: "_"))
                candidateKeys.append(packageName.replacingOccurrences(of: "_", with: "-"))
            } else {
                candidateKeys.append(packageName)
            }

            let latestVersion = candidateKeys.compactMap { outdated[$0] }.first

            let curation = database?.metadata(for: .pipx, name: envName)
                ?? suffixedPackageName.flatMap { database?.metadata(for: .pipx, name: $0) }
                ?? database?.metadata(for: .pipx, name: packageName)

            return ManagedPackage(
                manager: .pipx,
                identifier: "pipx:\(envName)",
                catalogIdentifier: envName == packageName ? nil : "pipx:\(packageName)",
                displayName: envName,
                installedVersion: version,
                latestVersion: latestVersion,
                summary: curation?.summary ?? "Python application installed with pipx",
                category: curation?.category ?? "developer-tools",
                homepage: curation?.homepage,
                docs: nil,
                repo: nil,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: installLocation,
                binaryPath: binaryPath
            )
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func parsePipxOutdated(_ stdout: String) -> [String: String] {
        var outdated: [String: String] = [:]

        if let data = stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dataObj = json["data"] as? [String: Any],
           let packages = dataObj["packages"] as? [[String: Any]] {
            for pkg in packages {
                let name = (pkg["package"] as? String) ?? (pkg["name"] as? String) ?? (pkg["venv"] as? String)
                if let name,
                   let latest = (pkg["latest_version"] as? String) ?? (pkg["latest"] as? String) {
                    outdated[name] = latest
                }
            }
            if !outdated.isEmpty { return outdated }
        }

        let lines = stdout.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains(" -> ") else { continue }
            let parts = trimmed.components(separatedBy: ":")
            guard parts.count >= 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let versionPart = parts[1].trimmingCharacters(in: .whitespaces)
            let arrowParts = versionPart.components(separatedBy: "->")
            if arrowParts.count == 2 {
                let latest = arrowParts[1].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !latest.isEmpty {
                    outdated[name] = latest
                }
            }
        }

        return outdated
    }

    private func pipxOutdated(_ pipx: String) -> [String: String] {
        if let jsonStdout = try? runner.run(pipx, ["list", "--outdated", "--json"]).stdout,
           !jsonStdout.isEmpty {
            let parsed = Self.parsePipxOutdated(jsonStdout)
            if !parsed.isEmpty { return parsed }
        }
        guard let textStdout = try? runner.run(pipx, ["list", "--outdated"]).stdout else { return [:] }
        return Self.parsePipxOutdated(textStdout)
    }

    public func scanGoInstall(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanGoInstall(database: database, mode: .fresh)
    }

    private func scanGoInstall(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let go = executable(named: "go") else { return [] }
        let binDir = goBinDirectory(go: go)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: binDir), !entries.isEmpty else { return [] }
        var seenCanonical = Set<String>()
        let binPaths = entries.compactMap { entry -> String? in
            guard !entry.hasPrefix(".") else { return nil }
            let fullPath = (binDir as NSString).appendingPathComponent(entry)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue else { return nil }
            let canonical = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().path
            guard seenCanonical.insert(canonical).inserted else { return nil }
            return fullPath
        }
        guard !binPaths.isEmpty else { return [] }

        let envOptions = CommandRunOptions(environment: effectiveEnvironment)
        let result = try? runner.run(go, ["version", "-m"] + binPaths, options: envOptions)
        let stdout: String
        if let result, !result.stdout.isEmpty {
            stdout = result.stdout
        } else {
            var outputs: [String] = []
            for path in binPaths {
                if let single = try? runner.run(go, ["version", "-m", path], options: envOptions), !single.stdout.isEmpty {
                    outputs.append(single.stdout)
                }
            }
            stdout = outputs.joined(separator: "\n")
        }
        guard !stdout.isEmpty else { return [] }

        var latest: [String: String] = [:]
        if mode.isFresh {
            let modules = Self.extractGoModules(from: stdout)
            for mod in modules {
                if let listResult = try? runner.run(go, ["list", "-m", "-json", "\(mod)@latest"], options: envOptions),
                   listResult.status == 0, !listResult.stdout.isEmpty {
                    let parsed = Self.parseGoListJSON(listResult.stdout)
                    latest.merge(parsed) { _, new in new }
                }
            }
        }

        return Self.parseGoVersionList(stdout, latestVersions: latest)
    }

    private func goBinDirectory(go: String) -> String {
        if let envBin = effectiveEnvironment["GOBIN"], !envBin.isEmpty {
            return envBin
        }
        if let envGopath = effectiveEnvironment["GOPATH"], !envGopath.isEmpty {
            let firstGopath = envGopath.split(separator: ":").first.map(String.init) ?? envGopath
            return (firstGopath as NSString).appendingPathComponent("bin")
        }
        if let result = try? runner.run(go, ["env", "GOBIN", "GOPATH"], options: CommandRunOptions(environment: effectiveEnvironment)), result.status == 0 {
            let lines = result.stdout.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if lines.count >= 1, !lines[0].isEmpty {
                return lines[0]
            }
            if lines.count >= 2, !lines[1].isEmpty {
                let firstPath = lines[1].split(separator: ":").first.map(String.init) ?? lines[1]
                return (firstPath as NSString).appendingPathComponent("bin")
            }
        }
        return fileManager.homeDirectoryForCurrentUser.appendingPathComponent("go/bin").path
    }

    static func extractGoModules(from output: String) -> [String] {
        var modules = Set<String>()
        for line in output.components(separatedBy: .newlines) {
            let parts = line.split(separator: "\t").map(String.init)
            if parts.count >= 2, parts[0].trimmingCharacters(in: .whitespaces) == "mod" {
                let mod = parts[1].trimmingCharacters(in: .whitespaces)
                if !mod.isEmpty {
                    modules.insert(mod)
                }
            }
        }
        return modules.sorted()
    }

    static func parseGoVersionList(
        _ output: String,
        latestVersions: [String: String] = [:]
    ) -> [ManagedPackage] {
        struct GoParsedEntry {
            let binaryPath: String
            let path: String
            let module: String?
            let version: String?
        }

        var entries: [GoParsedEntry] = []
        var currentBinaryPath: String?
        var currentPath: String?
        var currentModule: String?
        var currentVersion: String?

        func flush() {
            guard let binaryPath = currentBinaryPath,
                  let path = currentPath else { return }
            entries.append(GoParsedEntry(
                binaryPath: binaryPath,
                path: path,
                module: currentModule,
                version: currentVersion
            ))
        }

        for line in output.components(separatedBy: .newlines) {
            if !line.hasPrefix("\t") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let colonIndex = trimmed.firstIndex(of: ":") {
                    flush()
                    currentBinaryPath = String(trimmed[..<colonIndex])
                    currentPath = nil
                    currentModule = nil
                    currentVersion = nil
                }
            } else {
                let parts = line.split(separator: "\t").map(String.init)
                guard parts.count >= 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let val = parts[1].trimmingCharacters(in: .whitespaces)
                if key == "path" {
                    currentPath = val
                } else if key == "mod" {
                    currentModule = val
                    if parts.count >= 3 {
                        currentVersion = parts[2].trimmingCharacters(in: .whitespaces)
                    }
                }
            }
        }
        flush()

        // Consolidate entries by package path to avoid ID collisions
        var grouped: [String: [GoParsedEntry]] = [:]
        var order: [String] = []
        for entry in entries {
            if grouped[entry.path] == nil {
                order.append(entry.path)
            }
            grouped[entry.path, default: []].append(entry)
        }

        var packages: [ManagedPackage] = []
        for path in order {
            guard let group = grouped[path], let primary = group.first else { continue }
            let allBinaryPaths = Array(Set(group.map(\.binaryPath))).sorted()
            let allBinaryNames = allBinaryPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            let primaryName = URL(fileURLWithPath: primary.binaryPath).lastPathComponent
            let version = primary.version.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
            let latest = (primary.module.flatMap { latestVersions[$0] } ?? latestVersions[path])
                .map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
            let repo: String? = {
                if path.hasPrefix("github.com/") {
                    let parts = path.split(separator: "/")
                    if parts.count >= 3 {
                        return "https://github.com/\(parts[1])/\(parts[2])"
                    }
                } else if path.hasPrefix("golang.org/x/") {
                    let parts = path.split(separator: "/")
                    if parts.count >= 3 {
                        return "https://github.com/golang/\(parts[2])"
                    }
                }
                return nil
            }()

            packages.append(ManagedPackage(
                manager: .goInstall,
                identifier: "go:\(path)",
                catalogIdentifier: (primary.module != nil && primary.module != path) ? "go:\(primary.module!)" : nil,
                displayName: primaryName,
                installedVersion: version,
                latestVersion: latest,
                summary: path,
                category: "developer-tools",
                homepage: "https://pkg.go.dev/\(path)",
                docs: "https://pkg.go.dev/\(path)",
                repo: repo,
                lastUpdatedAt: nil,
                pulseKind: nil,
                installLocation: primary.binaryPath,
                binaryPath: primary.binaryPath,
                executableNames: allBinaryNames
            ))
        }

        return packages.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func extractJSONObjects(from output: String) -> [String] {
        var objects: [String] = []
        var depth = 0
        var startIndex: String.Index?
        var inString = false
        var isEscaped = false

        var index = output.startIndex
        while index < output.endIndex {
            let char = output[index]
            if isEscaped {
                isEscaped = false
            } else if char == "\\" && inString {
                isEscaped = true
            } else if char == "\"" {
                inString.toggle()
            } else if !inString {
                if char == "{" {
                    if depth == 0 {
                        startIndex = index
                    }
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0, let start = startIndex {
                        objects.append(String(output[start...index]))
                        startIndex = nil
                    }
                }
            }
            index = output.index(after: index)
        }
        return objects
    }

    static func parseGoListJSON(_ output: String) -> [String: String] {
        var latest: [String: String] = [:]
        for objectString in extractJSONObjects(from: output) {
            guard let data = objectString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let path = json["Path"] as? String,
                  let version = json["Version"] as? String else { continue }
            latest[path] = version.hasPrefix("v") ? String(version.dropFirst()) : version
        }
        return latest
    }

    // MARK: - pkgx

    public func scanPkgx(database: PackageDatabase) throws -> [ManagedPackage] {
        try scanPkgx(database: database, mode: .fresh)
    }

    public static func effectivePkgxDirectory(
        environment: [String: String] = commandEnvironment(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> String {
        if let envDir = environment["PKGX_DIR"], !envDir.isEmpty {
            return envDir
        }
        let dotPkgx = homeDirectory.appendingPathComponent(".pkgx").path
        if fileManager.fileExists(atPath: dotPkgx) {
            return dotPkgx
        }
        let sharePkgx = homeDirectory.appendingPathComponent(".local/share/pkgx").path
        if fileManager.fileExists(atPath: sharePkgx) {
            return sharePkgx
        }
        return dotPkgx
    }

    private func effectivePkgxDirectory() -> String {
        Self.effectivePkgxDirectory(
            environment: effectiveEnvironment,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
    }

    func scanPkgx(database: PackageDatabase, mode: PackageScanMode) throws -> [ManagedPackage] {
        guard let pkgx = executable(named: "pkgx"), !pkgx.isEmpty else { return [] }
        let pkgxDirPath = effectivePkgxDirectory()
        let rootURL = URL(fileURLWithPath: pkgxDirPath)
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }

        var rawPackages: [ManagedPackage] = []

        func walk(directory: URL, depth: Int) {
            guard depth <= 6 else { return }
            guard let contents = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for url in contents {
                let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDir = resourceValues?.isDirectory ?? false
                let isSymlink = resourceValues?.isSymbolicLink ?? false

                let name = url.lastPathComponent
                if isDir && !isSymlink && name.hasPrefix("v") && name.dropFirst().first?.isNumber == true {
                    let version = String(name.dropFirst())
                    let projectDir = directory
                    let standardizedRoot = rootURL.standardizedFileURL.path
                    let standardizedProject = projectDir.standardizedFileURL.path

                    guard standardizedProject.hasPrefix(standardizedRoot + "/") else { continue }
                    let project = String(standardizedProject.dropFirst(standardizedRoot.count + 1))
                    guard !project.isEmpty else { continue }

                    let binDir = url.appendingPathComponent("bin")
                    var binaryPath: String? = nil
                    var executableNames: [String] = []

                    if let binContents = try? fileManager.contentsOfDirectory(at: binDir, includingPropertiesForKeys: [.isExecutableKey], options: [.skipsHiddenFiles]) {
                        for binURL in binContents {
                            if fileManager.isExecutableFile(atPath: binURL.path) {
                                executableNames.append(binURL.lastPathComponent)
                            }
                        }
                    }
                    executableNames.sort()

                    let projectLastComponent = URL(fileURLWithPath: project).lastPathComponent
                    if let exactMatch = executableNames.first(where: { $0 == projectLastComponent }) {
                        binaryPath = binDir.appendingPathComponent(exactMatch).path
                    } else if let firstBin = executableNames.first {
                        binaryPath = binDir.appendingPathComponent(firstBin).path
                    }

                    let metadata = database.metadata(for: .pkgx, name: project)
                    let fallbackDisplayName = executableNames.first ?? projectLastComponent
                    let displayName = metadata?.displayName ?? (fallbackDisplayName.isEmpty ? project : fallbackDisplayName)

                    let repo: String? = {
                        if project.hasPrefix("github.com/") {
                            let parts = project.split(separator: "/")
                            if parts.count >= 3 {
                                return "https://github.com/\(parts[1])/\(parts[2])"
                            }
                        }
                        return nil
                    }()

                    let package = ManagedPackage(
                        manager: .pkgx,
                        identifier: "pkgx:\(project)",
                        catalogIdentifier: "pkgx:\(project)",
                        displayName: displayName,
                        installedVersion: version,
                        latestVersion: nil,
                        summary: metadata?.summary ?? "Package run and managed with pkgx",
                        category: metadata?.category ?? "developer-tools",
                        homepage: metadata?.homepage ?? "https://pkgx.dev/pkgs/\(project)/",
                        docs: "https://docs.pkgx.sh",
                        repo: repo,
                        installLocation: url.path,
                        binaryPath: binaryPath,
                        executableNames: executableNames
                    )
                    rawPackages.append(package)
                } else if isDir && !isSymlink {
                    walk(directory: url, depth: depth + 1)
                }
            }
        }

        walk(directory: rootURL, depth: 0)

        var packages = ManagedPackage.consolidatingInstalledVersions(in: rawPackages)

        if mode.isFresh {
            let platform = Self.currentPkgxPlatform()
            packages = packages.map { pkg in
                let token = pkg.packageToken
                guard let curl = executable(named: "curl") else { return pkg }
                let platformURL = "https://dist.pkgx.dev/\(token)/\(platform)/versions.txt"
                let fallbackURL = "https://dist.pkgx.dev/\(token)/versions.txt"
                var result = try? runner.run(curl, ["-fsSL", "--connect-timeout", "2", "--max-time", "5", platformURL])
                if result == nil || result?.status != 0 {
                    result = try? runner.run(curl, ["-fsSL", "--connect-timeout", "2", "--max-time", "5", fallbackURL])
                }
                guard let result,
                      result.status == 0,
                      let latest = Self.parsePkgxVersions(result.stdout) else {
                    return pkg
                }
                return ManagedPackage(
                    manager: pkg.manager,
                    identifier: pkg.identifier,
                    catalogIdentifier: pkg.catalogIdentifier,
                    displayName: pkg.displayName,
                    installedVersion: pkg.installedVersion,
                    installedVersions: pkg.installedVersions,
                    latestVersion: latest,
                    summary: pkg.summary,
                    category: pkg.category,
                    homepage: pkg.homepage,
                    docs: pkg.docs,
                    repo: pkg.repo,
                    lastUpdatedAt: pkg.lastUpdatedAt,
                    pulseKind: pkg.pulseKind,
                    installLocation: pkg.installLocation,
                    binaryPath: pkg.binaryPath,
                    executableNames: pkg.executableNames,
                    bundleIdentifier: pkg.bundleIdentifier,
                    bundleVersion: pkg.bundleVersion,
                    appProvenance: pkg.appProvenance,
                    versionSource: pkg.versionSource,
                    advisoryURL: pkg.advisoryURL,
                    updateDownloadURL: pkg.updateDownloadURL,
                    versionCheckedAt: Date()
                )
            }
        }

        return packages
    }

    static func currentPkgxPlatform() -> String {
        #if os(macOS)
            #if arch(arm64)
            return "darwin/aarch64"
            #elseif arch(x86_64)
            return "darwin/x86-64"
            #else
            return "darwin/aarch64"
            #endif
        #elseif os(Linux)
            #if arch(arm64)
            return "linux/aarch64"
            #elseif arch(x86_64)
            return "linux/x86-64"
            #else
            return "linux/x86-64"
            #endif
        #else
            return "darwin/aarch64"
        #endif
    }

    private struct PkgxSemver: Comparable {
        let raw: String
        let major: Int
        let minor: Int
        let patch: Int
        let prerelease: String?

        init?(string: String) {
            var str = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if str.hasPrefix("v") { str = String(str.dropFirst()) }
            guard let firstChar = str.first, firstChar.isNumber else { return nil }

            self.raw = str
            let withoutBuild = str.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: true).first ?? ""
            let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
            let versionNums = parts[0].split(separator: ".")
            guard let maj = Int(versionNums[0]) else { return nil }
            self.major = maj
            self.minor = versionNums.count > 1 ? (Int(versionNums[1]) ?? 0) : 0
            self.patch = versionNums.count > 2 ? (Int(versionNums[2]) ?? 0) : 0
            self.prerelease = parts.count > 1 ? String(parts[1]) : nil
        }

        static func < (lhs: PkgxSemver, rhs: PkgxSemver) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            switch (lhs.prerelease, rhs.prerelease) {
            case (nil, nil): return false
            case (nil, .some): return false
            case (.some, nil): return true
            case (.some(let lPre), .some(let rPre)):
                let lParts = lPre.split(separator: ".")
                let rParts = rPre.split(separator: ".")
                for (l, r) in zip(lParts, rParts) {
                    if l == r { continue }
                    if let lNum = Int(l), let rNum = Int(r) {
                        if lNum == rNum { continue }
                        return lNum < rNum
                    }
                    if Int(l) != nil { return true }
                    if Int(r) != nil { return false }
                    return l.compare(r, options: .literal) == .orderedAscending
                }
                return lParts.count < rParts.count
            }
        }
    }

    static func parsePkgxVersions(_ output: String) -> String? {
        let lines = output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !lines.isEmpty else { return nil }
        let versions = lines.compactMap(PkgxSemver.init)
        return versions.max()?.raw
    }

    private func parseCargoInstallList(
        _ output: String,
        latestVersions: [String: String] = [:]
    ) -> [ManagedPackage] {
        var packages: [ManagedPackage] = []
        var current: (name: String, version: String, bins: [String])?

        func flush() {
            guard let crate = current else { return }
            packages.append(ManagedPackage(
                manager: .cargoInstall,
                identifier: "cargo:\(crate.name)",
                displayName: crate.name,
                installedVersion: crate.version,
                latestVersion: latestVersions[crate.name],
                summary: "cargo-installed Rust binary",
                category: "developer-tools",
                installLocation: cargoInstallRoot.path,
                binaryPath: crate.bins.first.flatMap(cargoBinaryPath)
            ))
        }

        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            if let header = cargoInstallHeader(line) {
                flush()
                current = (header.name, header.version, [])
            } else if line.first?.isWhitespace == true {
                let bin = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !bin.isEmpty { current?.bins.append(bin) }
            }
        }
        flush()
        return packages
    }

    private func cargoInstallHeader(_ line: String) -> (name: String, version: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(":") else { return nil }
        let parts = trimmed.dropLast().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, let version = parts.last, version.hasPrefix("v") else { return nil }
        return (parts.dropLast().joined(separator: " "), String(version.dropFirst()))
    }

    private typealias RustupUpdate = (installed: String, latest: String)

    private func rustupUpdates(_ rustup: String, onWarning: ((String) -> Void)?) -> [String: RustupUpdate] {
        do {
            let result = try runner.run(rustup, ["check"], options: .init(inactivityTimeout: defaultQueryInactivityTimeout))
            guard result.status == 0 || result.status == 100 else {
                onWarning?("rustup check exited with status \(result.status): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
                return [:]
            }
            var updates: [String: RustupUpdate] = [:]
            for line in result.stdout.split(whereSeparator: \.isNewline) {
                guard let match = line.wholeMatch(of: #/^\s*(\S+)\s+-\s+update available\s*:\s*(.+?)\s+->\s+(.+?)\s*$/#),
                      let installed = match.2.split(whereSeparator: \.isWhitespace).first,
                      let latest = match.3.split(whereSeparator: \.isWhitespace).first else { continue }
                // Nightly builds can change commit while keeping the same version number.
                updates[String(match.1)] = installed == latest
                    ? (String(match.2), String(match.3))
                    : (String(installed), String(latest))
            }
            return updates
        } catch {
            onWarning?("rustup check failed: \(error.localizedDescription)")
            return [:]
        }
    }

    private func rustupPackage(_ rustup: String, update: RustupUpdate?) -> ManagedPackage {
        ManagedPackage(
            manager: .rustup,
            identifier: "rustup:rustup",
            displayName: "rustup",
            installedVersion: update?.installed ?? rustupVersion(rustup),
            latestVersion: update?.latest,
            summary: "Rust toolchain installer",
            category: "developer-tools",
            homepage: "https://rustup.rs/",
            docs: "https://rust-lang.github.io/rustup/",
            repo: "https://github.com/rust-lang/rustup",
            installLocation: URL(fileURLWithPath: rustup).deletingLastPathComponent().path,
            binaryPath: rustup
        )
    }

    private func rustupToolchain(_ line: String, rustup: String, updates: [String: RustupUpdate]) -> ManagedPackage? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.first else { return nil }
        let installLocation = parts.last?.hasPrefix("/") == true ? parts.last : nil
        let update = updates[name]
        return ManagedPackage(
            manager: .rustup,
            identifier: "rustup:toolchain:\(name)",
            displayName: name,
            installedVersion: update?.installed ?? rustupRustcVersion(rustup: rustup, toolchain: name),
            latestVersion: update?.latest,
            summary: "rustup managed Rust toolchain",
            category: "language-runtime",
            homepage: "https://rustup.rs/",
            docs: "https://rust-lang.github.io/rustup/",
            repo: "https://github.com/rust-lang/rustup",
            installLocation: installLocation,
            binaryPath: installLocation.flatMap { rustcBinaryPath(in: $0) }
        )
    }

    private func rustcBinaryPath(in toolchainPath: String) -> String? {
        let path = "\(toolchainPath)/bin/rustc"
        return fileManager.fileExists(atPath: path) ? path : nil
    }

    private func rustupVersion(_ rustup: String) -> String? {
        guard let result = try? runner.run(rustup, ["--version"]),
              result.status == 0 else { return nil }
        let parts = result.stdout.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "rustup", parts.count > 1 else { return nil }
        return parts[1]
    }

    private func rustupRustcVersion(rustup: String, toolchain: String) -> String? {
        guard let result = try? runner.run(rustup, ["run", toolchain, "rustc", "--version"]),
              result.status == 0 else { return nil }
        let parts = result.stdout.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "rustc", parts.count > 1 else { return nil }
        return parts[1]
    }

    private var effectiveEnvironment: [String: String] { environment ?? commandEnvironment() }

    private var cargoInstallRoot: URL {
        if let value = effectiveEnvironment["CARGO_INSTALL_ROOT"], !value.isEmpty {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        if let value = effectiveEnvironment["CARGO_HOME"], !value.isEmpty {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".cargo", isDirectory: true)
    }

    private func cargoBinaryPath(_ name: String) -> String? {
        let path = cargoInstallRoot.appendingPathComponent("bin", isDirectory: true).appendingPathComponent(name).path
        return fileManager.fileExists(atPath: path) ? path : nil
    }

    private func homebrewInstalledFormulae(
        _ value: Any?,
        outdated: [String: String],
        binaries: [String: [String]],
        prefix: String?,
        database: PackageDatabase
    ) -> [ManagedPackage] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            let installed = item["installed"] as? [[String: Any]] ?? []
            guard installed.contains(where: { ($0["installed_on_request"] as? Bool) == true }),
                  let name = item["name"] as? String else { return nil }
            let version = item["linked_keg"] as? String
                ?? installed.compactMap { $0["version"] as? String }.last
                ?? homebrewVersion(in: item)
            let binaryPaths = binaries[name] ?? []
            let curation = database.metadata(for: .homebrew, name: name)
            let metadata = homebrewMetadata(from: item)
            let cached = homebrewCachedMetadata(name: name, kindFlag: "--formula")
            return ManagedPackage(
                manager: .homebrew,
                identifier: "brew:\(name)",
                displayName: name,
                installedVersion: version,
                latestVersion: outdated[name] ?? (metadata.version == version ? metadata.version : nil),
                summary: metadata.summary ?? cached?.summary,
                category: curation?.category,
                homepage: metadata.homepage ?? cached?.homepage,
                docs: metadata.docs ?? cached?.docs,
                repo: curation?.repo ?? metadata.repo ?? cached?.repo,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: homebrewInstallLocation(prefix: prefix, kindFlag: "--formula", name: name, version: version),
                binaryPath: binaryPaths.first ?? homebrewBinaryPath(prefix: prefix, name: name),
                executableNames: binaryPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            )
        }
    }

    private func homebrewInstalledCasks(
        _ value: Any?,
        outdated: [String: String],
        prefix: String?,
        database: PackageDatabase
    ) -> [ManagedPackage] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let name = item["token"] as? String ?? item["name"] as? String else { return nil }
            let infoMetadata = homebrewMetadata(from: item)
            let cachedMetadata = homebrewCachedMetadata(name: name, kindFlag: "--cask")
            let curation = database.metadata(for: .homebrew, name: name)
            let receiptVersion = item["installed"] as? String
            let location = homebrewInstallLocation(prefix: prefix, kindFlag: "--cask", name: name, version: receiptVersion)
            var version = receiptVersion
            var latest = outdated[name] ?? infoMetadata.version ?? cachedMetadata?.version
            if let app = selfUpdatedCaskVersion(item, location: location, receiptVersion: receiptVersion) {
                version = app.short
                let parts = latest?.split(separator: ",", omittingEmptySubsequences: false).map(String.init) ?? []
                if parts.count == 1 || (parts.count == 2 && parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) && !parts[1].isEmpty),
                   let order = numericVersionComparison(app.short, parts.first),
                   order == .orderedDescending || (order == .orderedSame && (parts.count == 1 || parts[1] == app.build)) {
                    // Equal versions mark this current without letting catalog enrichment restore the stale update.
                    latest = app.short
                }
            }
            return ManagedPackage(
                manager: .homebrew,
                identifier: "brew:cask:\(name)",
                displayName: name,
                installedVersion: version,
                latestVersion: latest,
                summary: infoMetadata.summary ?? cachedMetadata?.summary,
                category: curation?.category,
                homepage: infoMetadata.homepage ?? cachedMetadata?.homepage,
                docs: infoMetadata.docs ?? cachedMetadata?.docs,
                repo: curation?.repo ?? infoMetadata.repo ?? cachedMetadata?.repo,
                lastUpdatedAt: curation?.lastUpdatedAt,
                pulseKind: curation?.pulseKind,
                installLocation: location,
                binaryPath: homebrewCaskBinaryPath(item) ?? homebrewBinaryPath(prefix: prefix, name: name),
                appProvenance: homebrewCaskContainsApp(item) ? .homebrew : nil
            )
        }
    }

    private func selfUpdatedCaskVersion(
        _ item: [String: Any], location: String?, receiptVersion: String?
    ) -> (short: String, build: String?)? {
        guard item["auto_updates"] as? Bool == true, let location, let receiptVersion,
              let artifacts = item["artifacts"] as? [[String: Any]] else { return nil }
        let apps = artifacts.compactMap { ($0["app"] as? [Any])?.first as? String }
        // shortcut: multi-app casks keep receipt versions until each app can be matched unambiguously.
        guard apps.count == 1 else { return nil }
        // Read the plist directly: Bundle caches Info.plist across self-updates.
        let plist = URL(fileURLWithPath: location).appendingPathComponent(apps[0]).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let short = info["CFBundleShortVersionString"] as? String,
              numericVersionComparison(short, receiptVersion.components(separatedBy: ",").first) == .orderedDescending else { return nil }
        return (short, info["CFBundleVersion"] as? String)
    }

    private func homebrewFormulaBinaryPaths(prefix: String?) -> [String: [String]] {
        guard let prefix,
              let entries = try? fileManager.contentsOfDirectory(
                at: URL(fileURLWithPath: prefix).appendingPathComponent("bin", isDirectory: true),
                includingPropertiesForKeys: nil
              ) else { return [:] }
        return entries.reduce(into: [:]) { paths, entry in
            let resolved = entry.resolvingSymlinksInPath().path
            guard let name = homebrewFormulaName(in: resolved) else { return }
            paths[name, default: []].append(resolved)
            paths[name]?.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    private func homebrewFormulaName(in path: String) -> String? {
        guard let cellar = path.range(of: "/Cellar/")?.upperBound else { return nil }
        return path[cellar...].split(separator: "/", maxSplits: 1).first.map(String.init)
    }

    private func homebrewInstallLocation(prefix: String?, kindFlag: String, name: String, version: String?) -> String? {
        guard let prefix else { return nil }
        if kindFlag == "--cask", let version {
            return "\(prefix)/Caskroom/\(name)/\(version)"
        }
        return "\(prefix)/opt/\(name)"
    }

    private func homebrewBinaryPath(prefix: String?, name: String) -> String? {
        guard let prefix else { return nil }
        let path = "\(prefix)/bin/\(name)"
        return fileManager.isExecutableFile(atPath: path) ? path : nil
    }

    private func homebrewCaskBinaryPath(_ item: [String: Any]) -> String? {
        guard let artifacts = item["artifacts"] as? [[String: Any]] else { return nil }
        for artifact in artifacts {
            if artifact["binary"] != nil, let target = artifact["target"] as? String {
                return target
            }
            if let binary = artifact["binary"] as? [Any],
               let options = binary.first(where: { $0 is [String: Any] }) as? [String: Any],
               let target = options["target"] as? String {
                return target
            }
        }
        return nil
    }

    private func homebrewCaskContainsApp(_ item: [String: Any]) -> Bool {
        guard let artifacts = item["artifacts"] as? [[String: Any]] else { return false }
        return artifacts.contains { $0["app"] != nil }
    }

    private func homebrewCachedMetadata(name: String, kindFlag: String) -> PackageMetadata? {
        let kind = kindFlag == "--cask" ? "cask" : "formula"
        for cache in homebrewCacheURLs {
            let item = cache.appendingPathComponent("api", isDirectory: true)
                .appendingPathComponent(kind, isDirectory: true)
                .appendingPathComponent("\(name).json")
            if let metadata = homebrewMetadata(from: item) {
                return metadata
            }
        }
        for cache in homebrewCacheURLs {
            for item in homebrewAggregateCacheURLs(cache: cache, kind: kind) {
                if let metadata = homebrewMetadata(named: name, from: item) {
                    return metadata
                }
            }
        }
        return nil
    }

    private var homebrewCacheURLs: [URL] {
        var urls: [URL] = []
        if let cache = effectiveEnvironment["HOMEBREW_CACHE"], !cache.isEmpty {
            urls.append(URL(fileURLWithPath: cache, isDirectory: true))
        }
        urls.append(homeDirectory.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true))
        return urls
    }

    private func homebrewAggregateCacheURLs(cache: URL, kind: String) -> [URL] {
        let plural = kind == "formula" ? "formulae" : "casks"
        let api = cache.appendingPathComponent("api", isDirectory: true)
        return [
            api.appendingPathComponent("\(kind).json"),
            api.appendingPathComponent("\(plural).json"),
            cache.appendingPathComponent("\(kind).json"),
            cache.appendingPathComponent("\(plural).json"),
        ]
    }

    private func homebrewMetadata(from url: URL) -> PackageMetadata? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return homebrewMetadata(from: raw)
    }

    private func homebrewMetadata(named name: String, from url: URL) -> PackageMetadata? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let array = raw as? [[String: Any]] {
            return array.first { ($0["name"] as? String) == name || ($0["token"] as? String) == name }.flatMap(homebrewMetadata)
        }
        if let map = raw as? [String: Any],
           let item = map[name] as? [String: Any] {
            return homebrewMetadata(from: item)
        }
        return nil
    }

    private func homebrewMetadata(from raw: [String: Any]) -> PackageMetadata {
        let sourceURL = (raw["urls"] as? [String: Any])
            .flatMap { $0["head"] as? [String: Any] ?? $0["stable"] as? [String: Any] }?["url"] as? String
        return PackageMetadata(
            summary: raw["desc"] as? String,
            category: nil,
            homepage: raw["homepage"] as? String,
            repo: sourceRepositoryURL(sourceURL),
            version: homebrewVersion(in: raw)
        )
    }

    private func homebrewVersion(in raw: [String: Any]) -> String? {
        if let version = raw["linked_keg"] as? String {
            return version
        }
        if let version = raw["version"] as? String {
            return version
        }
        return (raw["versions"] as? [String: Any])?["stable"] as? String
    }

    private func homebrewOutdated(_ brew: String) throws -> (formulae: [String: String], casks: [String: String]) {
        let result = try runBrew(brew, ["outdated", "--json=v2"])
        guard let json = jsonObject(result.stdout) else { return ([:], [:]) }
        return (
            outdatedMap(json["formulae"]),
            outdatedMap(json["casks"])
        )
    }

    private func npmOutdated(_ npm: String) -> [String: String] {
        guard let json = try? runner.run(npm, ["outdated", "-g", "--json"]).stdout,
              let object = jsonObject(json) else { return [:] }
        return object.reduce(into: [:]) { result, pair in
            guard let body = pair.value as? [String: Any],
                  let latest = body["latest"] as? String ?? body["wanted"] as? String else { return }
            result[pair.key] = latest
        }
    }

    struct PNPMDependency: Equatable, Sendable {
        let version: String?
        let path: String?
    }

    static func parsePNPMDependencies(_ stdout: String) -> [String: PNPMDependency] {
        guard let data = stdout.data(using: .utf8) else { return [:] }
        var result: [String: PNPMDependency] = [:]

        let parseDict: ([String: Any]) -> Void = { dict in
            for key in ["dependencies", "devDependencies"] {
                guard let deps = dict[key] as? [String: Any] else { continue }
                for (name, raw) in deps {
                    guard let body = raw as? [String: Any] else { continue }
                    let version = body["version"] as? String
                    let path = body["path"] as? String
                    result[name] = PNPMDependency(version: version, path: path)
                }
            }
        }

        if let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in array {
                parseDict(item)
            }
        } else if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            parseDict(object)
        }
        return result
    }

    static func parsePNPMOutdated(_ stdout: String) -> [String: String] {
        if let data = stdout.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object.reduce(into: [:]) { result, pair in
                guard let body = pair.value as? [String: Any],
                      let latest = body["latest"] as? String ?? body["wanted"] as? String else { return }
                result[pair.key] = latest
            }
        }
        if let data = stdout.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return array.reduce(into: [:]) { result, item in
                guard let name = item["packageName"] as? String ?? item["name"] as? String,
                      let latest = item["latest"] as? String ?? item["wanted"] as? String else { return }
                result[name] = latest
            }
        }
        return [:]
    }

    private func pnpmOutdated(_ pnpm: String) -> [String: String] {
        guard let stdout = try? runner.run(pnpm, ["outdated", "-g", "--json"]).stdout else { return [:] }
        return Self.parsePNPMOutdated(stdout)
    }

    private func uvTools(_ uv: String, toolDir: String?, includeOutdated: Bool, database: PackageDatabase) throws -> [ManagedPackage] {
        let result = try runner.run(uv, ["tool", "list", "--show-paths", "--show-version-specifiers", "--show-python", "--offline", "--color", "never"])
        guard result.status == 0 else { return [] }
        return parseUVToolList(result.stdout, toolDir: toolDir, outdated: includeOutdated ? uvToolOutdated(uv) : [:], database: database)
    }

    private func uvPythons(_ uv: String, pythonDir: String?) throws -> [ManagedPackage] {
        guard let pythonDir else { return [] }
        let latest = uvPythonLatestVersions(uv)
        let result = try runner.run(uv, ["python", "list", "--only-installed", "--output-format", "json", "--offline", "--color", "never"])
        guard result.status == 0,
              let data = result.stdout.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let packages: [ManagedPackage] = rows.compactMap { row in
            guard let path = row["path"] as? String,
                  path == pythonDir || path.hasPrefix("\(pythonDir)/"),
                  let identifier = uvPythonIdentifier(row),
                  let version = row["version"] as? String else { return nil }
            let latestVersion = uvPythonKey(row).flatMap { latest[$0] }.flatMap { $0 == version ? nil : $0 }
            return ManagedPackage(
                manager: .uv,
                identifier: identifier,
                installedVersion: version,
                latestVersion: latestVersion,
                summary: "uv-managed Python",
                category: "language-runtime",
                installLocation: URL(fileURLWithPath: path).deletingLastPathComponent().path,
                binaryPath: path
            )
        }
        return ManagedPackage.consolidatingInstalledVersions(in: packages)
    }

    private func uvToolOutdated(_ uv: String) -> [String: String] {
        guard let result = try? runner.run(uv, ["tool", "list", "--outdated", "--show-paths", "--show-version-specifiers", "--show-python", "--color", "never"]),
              result.status == 0 else { return [:] }
        return parseUVToolLatestMap(result.stdout)
    }

    private func uvPythonLatestVersions(_ uv: String) -> [String: String] {
        guard let result = try? runner.run(uv, ["python", "list", "--all-versions", "--only-downloads", "--output-format", "json", "--offline", "--color", "never"]),
              result.status == 0,
              let data = result.stdout.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        return rows.reduce(into: [:]) { latest, row in
            guard let key = uvPythonKey(row), let version = row["version"] as? String else { return }
            if latest[key].map({ version.localizedStandardCompare($0) == .orderedDescending }) ?? true {
                latest[key] = version
            }
        }
    }

    private func parseUVToolList(_ output: String, toolDir: String?, outdated: [String: String], database: PackageDatabase) -> [ManagedPackage] {
        var packages: [ManagedPackage] = []
        var current: (name: String, version: String?, latest: String?, lines: [String])?

        func flush() {
            guard let tool = current else { return }
            let paths = tool.lines.compactMap(absolutePath)
            let installLocation = paths.first { path in
                guard let toolDir else { return false }
                return path == toolDir || path.hasPrefix("\(toolDir)/")
            }
            let binaryPath = paths.first { fileManager.fileExists(atPath: $0) && !fileManager.directoryExists(atPath: $0) }
            let metadata = database.metadata(for: .uv, name: tool.name)
            packages.append(ManagedPackage(
                manager: .uv,
                identifier: "uv:tool:\(tool.name)",
                displayName: tool.name,
                installedVersion: tool.version,
                latestVersion: tool.latest ?? outdated[tool.name] ?? metadata?.version,
                summary: metadata?.summary ?? "uv-installed tool",
                category: metadata?.category ?? "developer-tools",
                homepage: metadata?.homepage,
                docs: metadata?.docs,
                repo: metadata?.repo,
                lastUpdatedAt: metadata?.lastUpdatedAt,
                pulseKind: metadata?.pulseKind,
                installLocation: installLocation,
                binaryPath: binaryPath
            ))
        }

        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            if let header = uvToolHeader(line) {
                flush()
                current = (header.name, header.version, header.latest, [])
            } else {
                current?.lines.append(line)
            }
        }
        flush()
        return packages
    }

    private func parseUVToolLatestMap(_ output: String) -> [String: String] {
        output.split(whereSeparator: \.isNewline).reduce(into: [:]) { result, line in
            guard let header = uvToolHeader(String(line)), let latest = header.latest else { return }
            result[header.name] = latest
        }
    }

    private func parseSkillsList(_ output: String, repositories: [String: String]) -> [ManagedPackage] {
        return output
            .replacingOccurrences(of: "\u{001B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line == "Global Skills" { return nil }
                guard let nameEnd = line.firstIndex(where: \.isWhitespace),
                      let agents = line.range(of: " Agents:") else { return nil }
                let name = String(line[..<nameEnd])
                let path = line[nameEnd..<agents.lowerBound].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, !path.isEmpty else { return nil }
                let expandedPath = path.hasPrefix("~/")
                    ? homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path
                    : path
                return ManagedPackage(
                    manager: .skills,
                    identifier: "skills:global:\(name)",
                    displayName: name,
                    installedVersion: "installed",
                    latestVersion: nil,
                    summary: "Global agent skill",
                    category: "developer-tools",
                    repo: repositories[name],
                    installLocation: expandedPath
                )
            }
    }

    private func skillRepositories() -> [String: String] {
        let lock: URL
        if let stateHome = effectiveEnvironment["XDG_STATE_HOME"], !stateHome.isEmpty {
            lock = URL(fileURLWithPath: stateHome).appendingPathComponent("skills/.skill-lock.json")
        } else {
            lock = homeDirectory.appendingPathComponent(".agents/.skill-lock.json")
        }
        guard let data = try? Data(contentsOf: lock),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let skills = root["skills"] as? [String: Any] else { return [:] }
        return skills.reduce(into: [:]) { repositories, pair in
            guard let entry = pair.value as? [String: Any], let repository = githubRepository(in: entry) else { return }
            repositories[pair.key] = repository
        }
    }

    private func githubRepository(in entry: [String: Any]) -> String? {
        if let sourceURL = entry["sourceUrl"] as? String, let repository = normalizedGitHubRepository(sourceURL) {
            return repository
        }
        guard entry["sourceType"] as? String == "github", let source = entry["source"] as? String else { return nil }
        return normalizedGitHubRepository("https://github.com/\(source)")
    }

    private func normalizedGitHubRepository(_ value: String) -> String? {
        let https = value.hasPrefix("git@github.com:")
            ? "https://github.com/\(value.dropFirst("git@github.com:".count))"
            : value
        guard let url = URL(string: https), url.host()?.lowercased() == "github.com" else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 2 else { return nil }
        let repository = parts[1].hasSuffix(".git") ? parts[1].dropLast(4) : parts[1][...]
        return "https://github.com/\(parts[0])/\(repository)"
    }

    private func uvToolHeader(_ line: String) -> (name: String, version: String?, latest: String?)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.first, !name.hasPrefix("-"), name != "No" else { return nil }
        let version = parts.dropFirst().first { $0.hasPrefix("v") }.map { String($0.dropFirst()) }
        let latest = trimmed.latestVersionMarker
        return (name, version, latest)
    }

    private func absolutePath(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.firstIndex(of: "/") else { return nil }
        return String(trimmed[slash...])
    }

    private func uvPythonKey(_ row: [String: Any]) -> String? {
        guard let implementation = row["implementation"] as? String,
              let os = row["os"] as? String,
              let arch = row["arch"] as? String,
              let libc = row["libc"] as? String,
              let variant = row["variant"] as? String,
              let parts = row["version_parts"] as? [String: Any],
              let major = parts["major"] as? Int,
              let minor = parts["minor"] as? Int else { return nil }
        return [implementation, "\(major).\(minor)", os, arch, libc, variant].joined(separator: ":")
    }

    private func uvPythonIdentifier(_ row: [String: Any]) -> String? {
        guard let implementation = row["implementation"] as? String,
              let parts = row["version_parts"] as? [String: Any],
              let major = parts["major"] as? Int,
              let minor = parts["minor"] as? Int else { return nil }
        return "uv:\(implementation):\(major).\(minor)"
    }

    private func successfulLine(_ executable: String, _ arguments: [String]) -> String? {
        guard let result = try? runner.run(executable, arguments), result.status == 0 else { return nil }
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func successfulBrewLine(_ brew: String, _ arguments: [String]) -> String? {
        guard let result = try? runBrew(brew, arguments), result.status == 0 else { return nil }
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func runBrew(_ brew: String, _ arguments: [String]) throws -> CommandResult {
        try runner.run(
            brew,
            arguments,
            options: CommandRunOptions(environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
        )
    }

    private func successfulLines(_ executable: String, _ arguments: [String]) -> [String]? {
        guard let result = try? runner.run(executable, arguments), result.status == 0 else { return nil }
        return result.stdout.split(whereSeparator: \.isNewline).map(String.init)
    }

    private func executable(named name: String) -> String? {
        toolPaths[name] ?? firstExecutable(named: name)
    }

    private func scanOnUtilityQueue(
        _ manager: PackageManagerKind,
        database: PackageDatabase,
        mode: PackageScanMode
    ) async -> PackageManagerScanResult {
        if manager == .npx && mode.isFresh {
            do {
                return try await freshNPX(database: database)
            } catch {
                return PackageManagerScanResult(manager: manager, packages: [], errors: [error.localizedDescription])
            }
        }
        if manager == .macApp {
            do {
                let scanner = MacAppScanner(
                    runner: runner,
                    fileManager: fileManager,
                    applicationDirectories: applicationDirectories,
                    brew: executable(named: "brew"),
                    mdls: toolPaths["mdls"] ?? "/usr/bin/mdls",
                    session: urlSession,
                    cacheURL: appVersionCacheURL,
                    now: { Date() },
                    storefrontCountry: Locale.current.region?.identifier ?? "US"
                )
                return PackageManagerScanResult(
                    manager: manager,
                    packages: try await scanner.scan(database: database, mode: mode)
                )
            } catch {
                return PackageManagerScanResult(manager: manager, packages: [], errors: [error.localizedDescription])
            }
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    // A scan can succeed and still have something the user needs told about.
                    var warnings: [String] = []
                    let packages: [ManagedPackage]
                    switch manager {
                    case .cargoInstall:
                        packages = try scanCargoInstall(database: database) { warnings.append($0) }
                    case .apk, .apt, .dnf, .zypper: packages = []
                    case .macApp: packages = []
                    case .rustup:
                        packages = try scanRustup(database: database, mode: mode) { warnings.append($0) }
                    case .irnbru: packages = try scanIrnBru(database: database, mode: mode) { warnings.append($0) }
                    case .homebrew: packages = try scanHomebrew(database: database, mode: mode)
                    case .mise: packages = try scanMise(database: database, mode: mode)
                    case .bun: packages = try scanBun(database: database, mode: mode)
                    case .npm: packages = try scanNPM(database: database, mode: mode)
                    case .npx: packages = try scanNPX(database: database)
                    case .pipx: packages = try scanPipx(database: database, mode: mode)
                    case .goInstall: packages = try scanGoInstall(database: database, mode: mode)
                    case .pkgx: packages = try scanPkgx(database: database, mode: mode)
                    case .skills: packages = try scanSkills(database: database)
                    case .pnpm: packages = try scanPNPM(database: database, mode: mode)
                    case .uv: packages = try scanUV(database: database, mode: mode)
                    case .uvx: packages = try scanUVX(database: database)
                    }
                    continuation.resume(returning: PackageManagerScanResult(manager: manager, packages: packages, errors: warnings))
                } catch {
                    continuation.resume(returning: PackageManagerScanResult(
                        manager: manager,
                        packages: [],
                        errors: [error.localizedDescription]
                    ))
                }
            }
        }
    }

    private func unscopedPackageName(_ name: String) -> String {
        name.split(separator: "/").last.map(String.init) ?? name
    }

    private func npmBinaryPath(packageName: String, root: String?, bin: String?) -> String? {
        guard let root, let bin else { return nil }
        let packageURL = URL(fileURLWithPath: root).appendingPathComponent(packageName, isDirectory: true)
        let packageJSON = packageURL.appendingPathComponent("package.json")
        let binNames = npmBinNames(from: packageJSON, fallback: packageName)
        return binNames
            .map { "\(bin)/\($0)" }
            .first { fileManager.fileExists(atPath: $0) }
    }

    private func pnpmBinaryPath(packageName: String, installLocation: String?, bin: String?) -> String? {
        guard let bin else { return nil }
        let unscoped = unscopedPackageName(packageName)
        if let installLocation {
            let packageJSON = URL(fileURLWithPath: installLocation).appendingPathComponent("package.json")
            let binNames = npmBinNames(from: packageJSON, fallback: packageName)
            for binName in binNames {
                let candidate = "\(bin)/\(binName)"
                if fileManager.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        let direct = "\(bin)/\(unscoped)"
        return fileManager.fileExists(atPath: direct) ? direct : nil
    }

    private func npmBinNames(from packageJSON: URL, fallback: String) -> [String] {
        let unscopedFallback = unscopedPackageName(fallback)
        guard let data = try? Data(contentsOf: packageJSON),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bin = json["bin"] else { return [unscopedFallback] }
        if bin is String {
            return [unscopedFallback]
        }
        if let bins = bin as? [String: Any] {
            return bins.keys.sorted()
        }
        return [unscopedFallback]
    }

    private func packageNames(in modules: URL, name: String) -> [URL] {
        let url = modules.appendingPathComponent(name, isDirectory: true)
        guard name.hasPrefix("@"), !name.contains("/") else { return [url] }
        let scoped = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return scoped
    }

    private func readPackageJSON(_ url: URL) -> PackageJSON? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String else { return nil }
        return PackageJSON(
            name: name,
            version: json["version"] as? String,
            summary: json["description"] as? String,
            homepage: json["homepage"] as? String,
            repo: sourceRepositoryURL(json["repository"])
        )
    }

    private func packageLockRootDependencyNames(_ url: URL) -> [String]? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let packages = json["packages"] as? [String: Any],
           let root = packages[""] as? [String: Any],
           let dependencies = root["dependencies"] as? [String: Any] {
            return dependencies.keys.sorted()
        }
        return nil
    }

    private func uvxDisplayName(_ directoryName: String) -> String {
        guard let dash = directoryName.lastIndex(of: "-") else { return directoryName }
        let suffix = directoryName[directoryName.index(after: dash)...]
        guard suffix.count == 16, suffix.allSatisfy(\.isHexDigit) else { return directoryName }
        let prefix = directoryName[..<dash]
        return prefix.isEmpty ? directoryName : String(prefix)
    }

    private func isUVXCacheHash(_ directoryName: String) -> Bool {
        directoryName.count == 16 && directoryName.allSatisfy(\.isHexDigit)
    }

    private func uvxEnvironmentRoots(_ entry: URL) -> [URL] {
        if isPythonEnvironment(entry) {
            return [entry]
        }
        let children = (try? fileManager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)) ?? []
        let environments = children.filter(isPythonEnvironment)
        return environments.isEmpty ? [entry] : environments
    }

    private func isPythonEnvironment(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path)
            || fileManager.directoryExists(atPath: url.appendingPathComponent("lib", isDirectory: true).path)
    }

    private func requestedDistInfo(in environment: URL) -> (name: String, version: String?, summary: String?, homepage: String?)? {
        let requested = distInfos(in: environment).filter { fileManager.fileExists(atPath: $0.appendingPathComponent("REQUESTED").path) }
        guard requested.count == 1 else { return nil }
        return requested.first.flatMap(pythonPackageMetadata)
    }

    private func singleDistInfo(in environment: URL) -> (name: String, version: String?, summary: String?, homepage: String?)? {
        let infos = distInfos(in: environment)
        guard infos.count == 1 else { return nil }
        return infos.first.flatMap(pythonPackageMetadata)
    }

    private func distInfos(in environment: URL) -> [URL] {
        let lib = environment.appendingPathComponent("lib", isDirectory: true)
        guard let pythonDirs = try? fileManager.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil) else { return [] }
        return pythonDirs.flatMap { pythonDir -> [URL] in
            let sitePackages = pythonDir.appendingPathComponent("site-packages", isDirectory: true)
            let entries = (try? fileManager.contentsOfDirectory(at: sitePackages, includingPropertiesForKeys: nil)) ?? []
            return entries.filter { $0.pathExtension == "dist-info" }
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func matchingDistInfo(in environment: URL, packageName: String) -> (name: String, version: String?, summary: String?, homepage: String?)? {
        let normalizedPackage = normalizedPythonPackageName(packageName)
        return distInfos(in: environment).first { entry in
            guard let distName = distInfoNameAndVersion(entry.deletingPathExtension().lastPathComponent)?.name else { return false }
            return normalizedPythonPackageName(distName) == normalizedPackage
        }.flatMap(pythonPackageMetadata)
    }

    private func pythonPackageMetadata(from distInfo: URL) -> (name: String, version: String?, summary: String?, homepage: String?)? {
        let stem = distInfo.deletingPathExtension().lastPathComponent
        let nameAndVersion = distInfoNameAndVersion(stem)
        let fields = metadataFields(distInfo.appendingPathComponent("METADATA"))
        guard let name = fields["Name"] ?? nameAndVersion?.name else { return nil }
        return (
            name,
            fields["Version"] ?? nameAndVersion?.version,
            fields["Summary"],
            fields["Home-page"] ?? projectURL(named: "Homepage", in: fields)
        )
    }

    private func metadataFields(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).reduce(into: [:]) { fields, line in
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { return }
            let key = String(line[..<colon])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }
    }

    private func projectURL(named label: String, in fields: [String: String]) -> String? {
        guard let value = fields["Project-URL"] else { return nil }
        let parts = value.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0].localizedCaseInsensitiveCompare(label) == .orderedSame else { return nil }
        return parts[1]
    }

    private func distInfoNameAndVersion(_ stem: String) -> (name: String, version: String?)? {
        guard let dash = stem.lastIndex(of: "-") else { return (stem, nil) }
        return (String(stem[..<dash]), String(stem[stem.index(after: dash)...]))
    }

    private func normalizedPythonPackageName(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }

    private func uvxBinaryPath(in environment: URL, preferredName: String) -> String? {
        let bin = environment.appendingPathComponent("bin", isDirectory: true)
        let preferred = bin.appendingPathComponent(preferredName)
        if fileManager.fileExists(atPath: preferred.path) {
            return preferred.path
        }
        guard let entries = try? fileManager.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil) else { return nil }
        let skipped = Set(["activate", "activate.bat", "activate.csh", "activate.fish", "activate.nu", "activate.ps1", "activate_this.py", "deactivate.bat", "python", "python3", "pydoc.bat"])
        return entries
            .filter { !skipped.contains($0.lastPathComponent) && fileManager.isExecutableFile(atPath: $0.path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .first?
            .path
    }

}

private func miseDisplayName(for tool: String) -> String {
    switch tool {
    case "node": "Node.js"
    case "python": "Python"
    default: tool.prefix(1).uppercased() + tool.dropFirst()
    }
}

private func miseExecutableName(for tool: String) -> String {
    switch tool {
    case "python": "python3"
    case "rust": "rustc"
    default: tool
    }
}

private func jsonObject(_ text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

private func packageDisplayOrder(_ lhs: ManagedPackage, _ rhs: ManagedPackage) -> Bool {
    let displayOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
    if displayOrder != .orderedSame { return displayOrder == .orderedAscending }
    return lhs.identifier < rhs.identifier
}

private func outdatedMap(_ value: Any?) -> [String: String] {
    guard let array = value as? [[String: Any]] else { return [:] }
    return array.reduce(into: [:]) { result, item in
        guard let name = item["name"] as? String,
              let newest = item["current_version"] as? String else { return }
        for key in [name, name.split(separator: "/").last.map(String.init)].compactMap({ $0 }) {
            result[key] = newest
        }
    }
}

private struct PackageJSON {
    let name: String
    let version: String?
    let summary: String?
    let homepage: String?
    let repo: String?
}

private extension ManagedPackage {
    func applyingNPXSourceMetadata(_ metadata: PackageMetadata?, latestVersion: String?) -> ManagedPackage {
        ManagedPackage(
            manager: manager,
            identifier: identifier,
            displayName: displayName,
            installedVersion: installedVersion,
            installedVersions: installedVersions,
            latestVersion: latestVersion,
            summary: summary ?? metadata?.summary,
            category: category,
            homepage: homepage ?? metadata?.homepage,
            docs: docs ?? metadata?.docs,
            repo: repo ?? metadata?.repo,
            lastUpdatedAt: lastUpdatedAt,
            pulseKind: pulseKind,
            installLocation: installLocation,
            binaryPath: binaryPath,
            npxTracksLatest: npxTracksLatest
        )
    }
}

private func sourceRepositoryURL(_ raw: Any?) -> String? {
    let value: String?
    if let raw = raw as? String {
        value = raw
    } else if let raw = raw as? [String: Any] {
        value = raw["url"] as? String
    } else {
        value = nil
    }
    guard var cleaned = value?.replacingOccurrences(of: "git+", with: "") else { return nil }
    if cleaned.hasSuffix(".git") {
        cleaned.removeLast(4)
    }
    return githubRepositoryURL(cleaned) ?? cleaned
}

func githubRepositoryURL(_ string: String) -> String? {
    guard let url = URL(string: string),
          url.host()?.lowercased() == "github.com" else { return nil }
    let parts = url.pathComponents.filter { $0 != "/" }
    guard parts.count >= 2 else { return nil }
    return "https://github.com/\(parts[0])/\(parts[1])"
}

private extension FileManager {
    func directoryExists(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

private extension String {
    var latestVersionMarker: String? {
        guard let start = range(of: "[latest: ")?.upperBound,
              let end = self[start...].firstIndex(of: "]") else { return nil }
        return String(self[start..<end])
    }
}
