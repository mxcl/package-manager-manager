import Foundation
import PMMCore

let menuBarRefreshInterval: TimeInterval = 55 * 60
let menuBarFreshnessManagers: Set<PackageManagerKind> = [.irnbru, .rustup, .mise, .npm, .npx, .pnpm, .bun, .uv, .pipx, .goInstall, .pkgx]

struct MenuBarPackageRow: Equatable {
    let ecosystemTitle: String
    let ecosystemIcon: MenuBarEcosystemIcon
    let name: String
    let installedVersion: String
    let latestVersion: String
}

enum MenuBarEcosystemIcon: Equatable {
    case asset(name: String, fallbackSystemName: String)
    case paired(assetName: String, fallbackSystemName: String, systemName: String)
    case system(name: String)
}

enum MenuBarMenuRow: Equatable {
    case loading
    case empty
    case package(MenuBarPackageRow)
}

struct MenuBarMenuState: Equatable {
    var inventory: PackageInventory?
    var nativeCaskManagementEnabled = false
    var masAvailable = false
    var isRefreshing = false

    var statusSymbolName: String {
        actionableOutdatedPackages.isEmpty ? "shippingbox" : "shippingbox.fill"
    }

    var rows: [MenuBarMenuRow] {
        var rows: [MenuBarMenuRow] = []
        if inventory == nil || isRefreshing {
            rows.append(.loading)
        }
        if inventory != nil {
            let packages = outdatedRows
            rows += packages.map(MenuBarMenuRow.package)
            if packages.isEmpty, !isRefreshing {
                rows.append(.empty)
            }
        }
        return rows
    }

    private var outdatedRows: [MenuBarPackageRow] {
        (inventory?.outdatedPackages ?? [])
            .sorted {
                if $0.manager != $1.manager { return $0.manager.rawValue < $1.manager.rawValue }
                let displayOrder = $0.displayName.localizedStandardCompare($1.displayName)
                if displayOrder != .orderedSame { return displayOrder == .orderedAscending }
                return $0.identifier < $1.identifier
            }
            .map {
                MenuBarPackageRow(
                    ecosystemTitle: $0.sourceTitle,
                    ecosystemIcon: menuBarEcosystemIcon(for: $0),
                    name: $0.displayName,
                    installedVersion: $0.installedVersion ?? "?",
                    latestVersion: $0.latestVersion ?? "?"
                )
            }
    }

    private var actionableOutdatedPackages: [ManagedPackage] {
        (inventory?.outdatedPackages ?? []).filter { PackageActions.canUpdate($0, nativeEnabled: nativeCaskManagementEnabled, masAvailable: masAvailable) }
    }
}

func menuBarEcosystemIcon(for package: ManagedPackage) -> MenuBarEcosystemIcon {
    if package.identifier.hasPrefix("brew:cask:"), package.appProvenance == .homebrew {
        return .paired(assetName: "EcosystemHomebrew", fallbackSystemName: "mug", systemName: "macwindow")
    }
    switch package.manager {
    case .apk, .apt, .dnf, .zypper:
        return .system(name: "shippingbox")
    case .irnbru:
        return .asset(name: "EcosystemIrnBru", fallbackSystemName: "lock.rectangle")
    case .homebrew:
        return .asset(name: "EcosystemHomebrew", fallbackSystemName: "mug")
    case .npm, .npx, .pnpm, .bun:
        return .asset(name: "EcosystemJavaScript", fallbackSystemName: "curlybraces")
    case .uv, .uvx, .pipx:
        return .asset(name: "EcosystemPython", fallbackSystemName: "arrow.forward.to.line")
    case .cargoInstall, .rustup:
        return .asset(name: "EcosystemRust", fallbackSystemName: "hammer")
    case .skills:
        return .system(name: "wand.and.stars")
    case .goInstall:
        return .asset(name: "EcosystemGo", fallbackSystemName: "chevron.left.forwardslash.chevron.right")
    case .pkgx:
        return .asset(name: "EcosystemPkgx", fallbackSystemName: "cube")
    case .macApp:
        return switch package.appProvenance ?? .unknown {
        case .homebrew: .paired(assetName: "EcosystemHomebrew", fallbackSystemName: "mug", systemName: "macwindow")
        case .appStore: .asset(name: "EcosystemAppStore", fallbackSystemName: "storefront")
        case .setapp: .system(name: "square.grid.2x2")
        case .direct: .system(name: "macwindow")
        case .unknown: .system(name: "questionmark.app")
        }
    case .mise:
        return switch package.packageToken.lowercased() {
        case "node", "bun", "deno": .asset(name: "EcosystemJavaScript", fallbackSystemName: "curlybraces")
        case "python": .asset(name: "EcosystemPython", fallbackSystemName: "arrow.forward.to.line")
        case "rust": .asset(name: "EcosystemRust", fallbackSystemName: "hammer")
        default: .system(name: "curlybraces")
        }
    }
}

func menuBarCommandPackage(id: String, kind: PackageHostActionKind, snapshot: PackageHostSnapshot) -> ManagedPackage? {
    guard snapshot.runningAction == nil else { return nil }
    let installedPackage = snapshot.inventory?.packages.first { $0.id == id || $0.identifier == id }
    let catalogPackage = snapshot.catalogPackages.first { $0.id == id || $0.identifier == id }
    switch kind {
    case .install:
        let package: ManagedPackage
        if let catalogPackage {
            package = catalogPackage
        } else if id.hasPrefix("bru:") {
            let token = id.dropFirst(4).prefix { $0 != ":" }
            guard !token.isEmpty, !token.hasPrefix("-") else { return nil }
            package = ManagedPackage(manager: .irnbru, identifier: "bru:\(token)", installedVersion: nil, latestVersion: nil)
        } else if id.hasPrefix("pipx:") {
            let trimmed = id.trimmingPrefix("pipx:")
            let token = String(trimmed.split(separator: ":").first ?? trimmed)
            guard !token.isEmpty else { return nil }
            package = ManagedPackage(
                manager: .pipx,
                identifier: "pipx:\(token)",
                catalogIdentifier: "pipx:\(token)",
                displayName: token,
                installedVersion: nil,
                latestVersion: nil,
                summary: "Python application installed with pipx",
                category: "developer-tools"
            )
        } else if id.hasPrefix("go:") {
            let trimmed = id.trimmingPrefix("go:")
            let token = String(trimmed.split(separator: ":").first ?? trimmed)
            guard !token.isEmpty else { return nil }
            let binaryName = URL(fileURLWithPath: token).lastPathComponent
            package = ManagedPackage(
                manager: .goInstall,
                identifier: "go:\(token)",
                catalogIdentifier: "go:\(token)",
                displayName: binaryName.isEmpty ? token : binaryName,
                installedVersion: nil,
                latestVersion: nil,
                summary: token,
                category: "developer-tools",
                homepage: "https://pkg.go.dev/\(token)",
                docs: "https://pkg.go.dev/\(token)"
            )
        } else if id.hasPrefix("pkgx:") {
            let trimmed = id.trimmingPrefix("pkgx:")
            let token = String(trimmed.split(separator: ":").first ?? trimmed)
            guard !token.isEmpty else { return nil }
            let binaryName = URL(fileURLWithPath: token).lastPathComponent
            package = ManagedPackage(
                manager: .pkgx,
                identifier: "pkgx:\(token)",
                catalogIdentifier: "pkgx:\(token)",
                displayName: binaryName.isEmpty ? token : binaryName,
                installedVersion: nil,
                latestVersion: nil,
                summary: "Package run and managed with pkgx",
                category: "developer-tools",
                homepage: "https://pkgx.dev/pkgs/\(token)/",
                docs: "https://docs.pkgx.sh"
            )
        } else {
            return nil
        }
        let isInstalled = snapshot.inventory?.packages.contains { $0.identifier == package.identifier } == true
        return !isInstalled && PackageInstaller.supports(package) ? package : nil
    case .adopt:
        guard snapshot.nativeCaskManagementEnabled == true, let package = installedPackage else { return nil }
        return PackageActions.canAdopt(package) ? package : nil
    case .update:
        guard let package = installedPackage else { return nil }
        return PackageActions.canUpdate(package, nativeEnabled: snapshot.nativeCaskManagementEnabled == true, masAvailable: snapshot.masAvailable == true) ? package : nil
    case .uninstall:
        guard let package = installedPackage else { return nil }
        return PackageActions.canUninstall(package, nativeEnabled: snapshot.nativeCaskManagementEnabled == true) ? package : nil
    }
}

func menuBarCommandUpdateAllPackages(snapshot: PackageHostSnapshot, packageIDs: [String] = []) -> [ManagedPackage] {
    guard snapshot.runningAction == nil else { return [] }
    let selectedIDs = Set(packageIDs)
    return (snapshot.inventory?.outdatedPackages ?? []).filter {
        PackageActions.canUpdate($0, nativeEnabled: snapshot.nativeCaskManagementEnabled == true, masAvailable: snapshot.masAvailable == true) && (selectedIDs.isEmpty || selectedIDs.contains($0.id))
    }
}

func menuBarCommandInstallPackages(ids: [String], snapshot: PackageHostSnapshot) -> [ManagedPackage] {
    guard snapshot.runningAction == nil else { return [] }
    return ids.compactMap { menuBarCommandPackage(id: $0, kind: .install, snapshot: snapshot) }
}

func menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot, now: Date = Date()) -> Bool {
    guard let inventory = snapshot.inventory else { return true }
    return snapshot.catalogPackages.isEmpty
        || inventory.packages.contains { $0.manager == .npx && $0.npxTracksLatest == nil }
        || inventory.packages.contains { $0.isOutdated && $0.versionSource == .sparkle && $0.updateDownloadURL == nil }
        || snapshot.loadingManagers?.isEmpty == false
        || now.timeIntervalSince(inventory.generatedAt) >= menuBarRefreshInterval
}

/// What the host should do with an incoming helper install request.
enum MenuBarHelperInstallDisposition: Equatable {
    case start(CargoHelper)
    /// Hold it until the host goes idle, rather than dropping it.
    case hold(CargoHelper)
    case ignore
}

/// Decides whether a helper install can start now.
///
/// The app disables the card's button against a busy host, but that check and this cross-process
/// receive are not atomic: a refresh or an action can begin after the app observed an idle host and
/// before the notification arrives. Holding the request means the click still means something —
/// dropping it silently is what left the button doing nothing at all.
func menuBarHelperInstallDisposition(
    id: String,
    isBusy: Bool,
    installing: String? = nil
) -> MenuBarHelperInstallDisposition {
    guard let helper = CargoHelper(promptKey: id) else { return .ignore }
    // Two clicks can land before the first snapshot disables the button. Holding the second would
    // run the whole install again once the first finished, and both commands pass `--force`, so the
    // user really does sit through a second download or compile for nothing.
    guard id != installing else { return .ignore }
    return isBusy ? .hold(helper) : .start(helper)
}

func menuBarSnapshot(
    _ snapshot: PackageHostSnapshot,
    merging result: PackageManagerScanResult,
    generatedAt: Date,
    errors: [String],
    preservingOnFailure: Bool = false
) -> PackageHostSnapshot {
    var snapshot = snapshot
    let existing = snapshot.inventory?.packages ?? []
    // A failed scan has no inventory. A warning may accompany usable results.
    if preservingOnFailure, !result.errors.isEmpty, result.packages.isEmpty {
        snapshot.inventory = PackageInventory(generatedAt: generatedAt, packages: existing, errors: errors)
        return snapshot
    }
    let packages = (existing.filter { $0.manager != result.manager } + result.packages).sorted {
        if $0.manager != $1.manager { return $0.manager.rawValue < $1.manager.rawValue }
        let displayOrder = $0.displayName.localizedStandardCompare($1.displayName)
        if displayOrder != .orderedSame { return displayOrder == .orderedAscending }
        return $0.identifier < $1.identifier
    }
    snapshot.inventory = PackageInventory(generatedAt: generatedAt, packages: packages, errors: errors)
    return snapshot
}

func menuBarSnapshot(
    _ snapshot: PackageHostSnapshot,
    applyingSuccessfulAction kind: PackageHostActionKind,
    package: ManagedPackage,
    receipt: NativeCaskInstallation? = nil
) -> PackageHostSnapshot {
    guard let inventory = snapshot.inventory else { return snapshot }
    var snapshot = snapshot
    var packages = inventory.packages

    switch kind {
    case .adopt: return snapshot
    case .install:
        if NativeCaskManager.token(for: package) != nil && snapshot.nativeCaskManagementEnabled == true { return snapshot }
        if !packages.contains(where: { $0.identifier == package.identifier }) {
            packages.append(package.withInstalledVersion(package.latestVersion))
        }
    case .update:
        // A native update may adopt the app or install a newer recipe than the listing.
        guard let latestVersion = receipt?.version ?? package.latestVersion,
              let index = packages.firstIndex(where: { $0.id == package.id }) else { return snapshot }
        if package.manager == .pkgx {
            let nextLocation: String? = package.installLocation.map { loc in
                let projectDir = URL(fileURLWithPath: loc).deletingLastPathComponent().path
                return projectDir + "/v\(latestVersion)"
            }
            let nextBinary: String? = {
                guard let bin = package.binaryPath, let loc = package.installLocation else { return nil }
                let binName = URL(fileURLWithPath: bin).lastPathComponent
                let projectDir = URL(fileURLWithPath: loc).deletingLastPathComponent().path
                return projectDir + "/v\(latestVersion)/bin/\(binName)"
            }()
            var updatedVersions = package.installedVersions
            if let current = package.installedVersion, !updatedVersions.contains(current) {
                updatedVersions.append(current)
            }
            if !updatedVersions.contains(latestVersion) {
                updatedVersions.append(latestVersion)
            }
            updatedVersions.sort { $0.localizedStandardCompare($1) == .orderedDescending }

            packages[index] = package.withInstalledVersion(
                latestVersion,
                installedVersions: updatedVersions,
                installLocation: nextLocation,
                binaryPath: nextBinary
            )
        } else {
            packages[index] = package.withInstalledVersion(latestVersion,
                installedVersions: package.manager == .macApp ? [latestVersion] : nil, receipt: receipt)
        }
    case .uninstall:
        if package.manager == .uv, package.summary == "uv-managed Python", let nextVersion = package.otherInstalledVersions.first,
           let index = packages.firstIndex(where: { $0.id == package.id }) {
            packages[index] = package.withInstalledVersion(nextVersion, installedVersions: package.otherInstalledVersions)
        } else if package.manager == .pkgx, let nextVersion = package.otherInstalledVersions.first,
                  let index = packages.firstIndex(where: { $0.id == package.id }) {
            let nextLocation: String? = package.installLocation.map { loc in
                let projectDir = URL(fileURLWithPath: loc).deletingLastPathComponent().path
                return projectDir + "/v\(nextVersion)"
            }
            let nextBinary: String? = {
                guard let bin = package.binaryPath, let loc = package.installLocation else { return nil }
                let binName = URL(fileURLWithPath: bin).lastPathComponent
                let projectDir = URL(fileURLWithPath: loc).deletingLastPathComponent().path
                return projectDir + "/v\(nextVersion)/bin/\(binName)"
            }()
            packages[index] = package.withInstalledVersion(
                nextVersion,
                installedVersions: package.otherInstalledVersions,
                installLocation: nextLocation,
                binaryPath: nextBinary
            )
        } else {
            packages.removeAll { $0.id == package.id }
        }
    }

    snapshot.inventory = PackageInventory(packages: packages, errors: inventory.errors)
    return snapshot
}

private extension ManagedPackage {
    func withInstalledVersion(
        _ version: String?,
        installedVersions: [String]? = nil,
        installLocation: String? = nil,
        binaryPath: String? = nil,
        receipt: NativeCaskInstallation? = nil
    ) -> ManagedPackage {
        ManagedPackage(
            manager: manager,
            identifier: identifier,
            catalogIdentifier: catalogIdentifier,
            displayName: displayName,
            installedVersion: version,
            installedVersions: installedVersions ?? self.installedVersions,
            latestVersion: receipt?.version ?? latestVersion,
            summary: summary,
            category: category,
            homepage: homepage,
            docs: docs,
            repo: repo,
            lastUpdatedAt: lastUpdatedAt,
            pulseKind: pulseKind,
            installLocation: installLocation ?? self.installLocation,
            binaryPath: binaryPath ?? self.binaryPath,
            executableNames: executableNames,
            bundleIdentifier: bundleIdentifier,
            bundleVersion: receipt?.bundleVersion ?? (version == installedVersion ? bundleVersion : nil),
            appProvenance: appProvenance,
            versionSource: versionSource,
            advisoryURL: advisoryURL,
            updateDownloadURL: updateDownloadURL,
            versionCheckedAt: versionCheckedAt,
            nativeCaskInstallation: receipt ?? nativeCaskInstallation
        )
    }
}
