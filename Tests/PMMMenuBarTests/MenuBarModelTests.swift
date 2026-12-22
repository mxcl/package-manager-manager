import Foundation
import PMMCore
import Testing
@testable import PMMMenuBar

private struct MiseFreshnessRunner: CommandRunning {
    func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
        let output = arguments == ["version", "--json"]
            ? #"{"version":"2026.9.1 macos-arm64 (2026-09-02)","latest":"2026.9.9"}"#
            : "{}"
        return CommandResult(stdout: output, stderr: "", status: 0)
    }
}

@Test func menuBarRefreshChecksRustupForUpdates() {
    #expect(menuBarFreshnessManagers.contains(.rustup))
}

@Test func menuBarFreshnessFlagsStandaloneMiseAsOutdated() async throws {
    let scanner = PackageScanner(runner: MiseFreshnessRunner(), toolPaths: ["mise": "/fake/mise"], environment: [:])
    var packages: [ManagedPackage] = []
    // Only mise is present in this fixture; use the host's actual freshness selection.
    for await result in scanner.results(for: menuBarFreshnessManagers.intersection([.mise]), database: PackageDatabase(), mode: .fresh) {
        packages += result.packages
    }
    let mise = try #require(packages.first { $0.identifier == "mise:mise" })
    #expect(mise.isOutdated)
    #expect(mise.latestVersion == "2026.9.9")
}

@Test func localProgressRelayCoalescesBurstAndFinishesWithDelayedFinalChunk() {
    let published = LockedStrings()
    let relay = MenuBarActionProgressRelay(interval: 60) { published.append($0) }
    relay.recordStarted(command: "brew upgrade git")

    relay.append("first\n")
    relay.append("delayed final\n")

    #expect(published.values == ["first\n"])
    #expect(relay.finish() == MenuBarActionProgressResult(
        command: "brew upgrade git",
        output: "first\ndelayed final\n"
    ))
    #expect(published.values == ["first\n"])
}

@Test func lateStartedCommandPreservesAlreadyPublishedOutput() {
    let runID = UUID()
    let action = PackageHostRunningAction(
        runID: runID,
        kind: .update,
        packageID: "brew:git",
        displayName: "git",
        output: "first output\n"
    )

    let updated = menuBarAction(action, applyingStartedCommand: "brew upgrade git")

    #expect(updated.runID == runID)
    #expect(updated.command == "brew upgrade git")
    #expect(updated.output == "first output\n")
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [String]()

    func append(_ value: String) { lock.withLock { storage.append(value) } }
    var values: [String] { lock.withLock { storage } }
}

@Test func menuStateShowsLoadingBeforeInventoryExists() {
    let state = MenuBarMenuState()

    #expect(state.statusSymbolName == "shippingbox")
    #expect(state.rows == [.loading])
}

@Test func menuStateShowsEmptyOutdatedInventory() {
    let state = MenuBarMenuState(inventory: PackageInventory(packages: [
        ManagedPackage(manager: .homebrew, name: "git", installedVersion: "2.0.0", latestVersion: "2.0.0")
    ]))

    #expect(state.statusSymbolName == "shippingbox")
    #expect(state.rows == [.empty])
}

@Test func menuStateShowsSortedOutdatedPackageRows() {
    let state = MenuBarMenuState(inventory: PackageInventory(packages: [
        ManagedPackage(manager: .npm, name: "zeta", installedVersion: "1.0.0", latestVersion: "2.0.0"),
        ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1.0.0", latestVersion: "1.2.0"),
        ManagedPackage(manager: .npm, identifier: "npm:alpha", displayName: "alpha", installedVersion: "1.0.0", latestVersion: "3.0.0"),
    ]))

    #expect(state.statusSymbolName == "shippingbox.fill")
    #expect(state.rows == [
        .package(MenuBarPackageRow(ecosystemTitle: "Homebrew", ecosystemIcon: .asset(name: "EcosystemHomebrew", fallbackSystemName: "mug"), name: "git", installedVersion: "1.0.0", latestVersion: "1.2.0")),
        .package(MenuBarPackageRow(ecosystemTitle: "npm", ecosystemIcon: .asset(name: "EcosystemJavaScript", fallbackSystemName: "curlybraces"), name: "alpha", installedVersion: "1.0.0", latestVersion: "3.0.0")),
        .package(MenuBarPackageRow(ecosystemTitle: "npm", ecosystemIcon: .asset(name: "EcosystemJavaScript", fallbackSystemName: "curlybraces"), name: "zeta", installedVersion: "1.0.0", latestVersion: "2.0.0")),
    ])
}

@Test func advisoryAppsAppearWithoutChangingMenuBarStatus() {
    let state = MenuBarMenuState(inventory: PackageInventory(packages: [
        ManagedPackage(
            manager: .macApp,
            identifier: "mac-app:com.example.Fork",
            displayName: "Fork",
            installedVersion: "1.0.0",
            latestVersion: "2.0.0",
            appProvenance: .direct
        )
    ]))

    #expect(state.statusSymbolName == "shippingbox")
    #expect(state.rows == [
        .package(MenuBarPackageRow(ecosystemTitle: "Direct Download", ecosystemIcon: .system(name: "macwindow"), name: "Fork", installedVersion: "1.0.0", latestVersion: "2.0.0"))
    ])
}

@Test func menuBarEcosystemIconsMatchPackageCategoriesAndAppSources() {
    let caskApp = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:fork",
        displayName: "Fork",
        installedVersion: "1",
        latestVersion: "2",
        appProvenance: .homebrew
    )
    let commandLineCask = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:codex",
        displayName: "Codex",
        installedVersion: "1",
        latestVersion: "2"
    )

    #expect(menuBarEcosystemIcon(for: caskApp) == .paired(assetName: "EcosystemHomebrew", fallbackSystemName: "mug", systemName: "macwindow"))
    #expect(menuBarEcosystemIcon(for: commandLineCask) == .asset(name: "EcosystemHomebrew", fallbackSystemName: "mug"))
    #expect(menuBarEcosystemIcon(for: ManagedPackage(manager: .macApp, name: "Store", installedVersion: "1", latestVersion: "2", appProvenance: .appStore)) == .asset(name: "EcosystemAppStore", fallbackSystemName: "storefront"))
    #expect(menuBarEcosystemIcon(for: ManagedPackage(manager: .mise, name: "python", installedVersion: "1", latestVersion: "2")) == .asset(name: "EcosystemPython", fallbackSystemName: "arrow.forward.to.line"))
}

@Test func menuBarCommandValidationAcceptsSupportedActions() throws {
    let outdated = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let catalogOnly = ManagedPackage(manager: .npm, name: "eslint", installedVersion: nil, latestVersion: "9.0.0")
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [outdated]), catalogPackages: [catalogOnly])

    #expect(menuBarCommandPackage(id: catalogOnly.id, kind: .install, snapshot: snapshot) == catalogOnly)
    #expect(menuBarCommandPackage(id: outdated.id, kind: .update, snapshot: snapshot) == outdated)
    #expect(menuBarCommandPackage(id: outdated.id, kind: .uninstall, snapshot: snapshot) == outdated)
}

@Test func menuBarCommandValidationRejectsUnsupportedActions() {
    let current = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "2.0.0", latestVersion: "2.0.0")
    let catalogOnly = ManagedPackage(manager: .homebrew, name: "curl", installedVersion: nil, latestVersion: "8.0.0")
    let busy = PackageHostSnapshot(
        inventory: PackageInventory(packages: [current]),
        runningAction: PackageHostRunningAction(kind: .update, packageID: current.id, displayName: "git")
    )
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [current, catalogOnly]))

    #expect(menuBarCommandPackage(id: current.id, kind: .update, snapshot: snapshot) == nil)
    #expect(menuBarCommandPackage(id: catalogOnly.id, kind: .install, snapshot: snapshot) == nil)
    #expect(menuBarCommandPackage(id: catalogOnly.id, kind: .uninstall, snapshot: snapshot) == nil)
    #expect(menuBarCommandPackage(id: current.id, kind: .uninstall, snapshot: busy) == nil)
}

@Test func menuBarUpdateAllOnlyIncludesSupportedOutdatedPackagesWhenIdle() {
    let supported = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let unsupported = ManagedPackage(manager: .uvx, name: "ruff", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let current = ManagedPackage(manager: .npm, name: "eslint", installedVersion: "9.0.0", latestVersion: "9.0.0")
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [supported, unsupported, current]))
    let busy = PackageHostSnapshot(
        inventory: PackageInventory(packages: [supported]),
        runningAction: PackageHostRunningAction(kind: .update, packageID: supported.id, displayName: "git")
    )

    #expect(menuBarCommandUpdateAllPackages(snapshot: snapshot) == [supported])
    #expect(menuBarCommandUpdateAllPackages(snapshot: busy).isEmpty)
    #expect(menuBarCommandUpdateAllPackages(snapshot: snapshot, packageIDs: [supported.id]) == [supported])
    #expect(menuBarCommandUpdateAllPackages(snapshot: snapshot, packageIDs: [current.id]).isEmpty)
}

@Test func menuBarInstallManyOnlyIncludesSupportedCatalogPackagesWhenIdle() {
    let installed = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "2.0.0", latestVersion: "2.0.0")
    let brew = ManagedPackage(manager: .homebrew, name: "bat", installedVersion: nil, latestVersion: "1.0.0")
    let npm = ManagedPackage(manager: .npm, name: "eslint", installedVersion: nil, latestVersion: "9.0.0")
    let unsupported = ManagedPackage(manager: .uvx, name: "ruff", installedVersion: nil, latestVersion: "1.0.0")
    let snapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        catalogPackages: [brew, npm, unsupported]
    )
    let busy = PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [brew],
        runningAction: PackageHostRunningAction(kind: .install, packageID: brew.id, displayName: "bat")
    )

    #expect(menuBarCommandInstallPackages(ids: [installed.id, brew.id, npm.id, unsupported.id], snapshot: snapshot) == [brew, npm])
    #expect(menuBarCommandInstallPackages(ids: [brew.id], snapshot: busy).isEmpty)
}

@Test func menuBarInstallSynthesizesUninstalledPipxPackageWhenNotInCatalog() {
    let snapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: []
    )

    let package = menuBarCommandPackage(id: "pipx:cowsay", kind: .install, snapshot: snapshot)
    #expect(package?.manager == .pipx)
    #expect(package?.identifier == "pipx:cowsay")
    #expect(package?.displayName == "cowsay")
    #expect(package?.packageToken == "cowsay")
    #expect(package?.installedVersion == nil)

    let packages = menuBarCommandInstallPackages(ids: ["pipx:cowsay"], snapshot: snapshot)
    #expect(packages.count == 1)
    #expect(packages.first?.identifier == "pipx:cowsay")

    // If already installed, install command rejects it
    let installedPipx = ManagedPackage(manager: .pipx, identifier: "pipx:cowsay", installedVersion: "5.0", latestVersion: nil)
    let installedSnapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: [installedPipx]),
        catalogPackages: []
    )
    #expect(menuBarCommandPackage(id: "pipx:cowsay", kind: .install, snapshot: installedSnapshot) == nil)
}

@Test func menuBarInstallSynthesizesUninstalledGoPackageWhenNotInCatalog() {
    let snapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: []
    )

    let package = menuBarCommandPackage(id: "go:github.com/rakyll/hey", kind: .install, snapshot: snapshot)
    #expect(package?.manager == .goInstall)
    #expect(package?.identifier == "go:github.com/rakyll/hey")
    #expect(package?.displayName == "hey")
    #expect(package?.packageToken == "github.com/rakyll/hey")
    #expect(package?.installedVersion == nil)

    let packages = menuBarCommandInstallPackages(ids: ["go:github.com/rakyll/hey"], snapshot: snapshot)
    #expect(packages.count == 1)
    #expect(packages.first?.identifier == "go:github.com/rakyll/hey")

    // If already installed, install command rejects it
    let installedGo = ManagedPackage(manager: .goInstall, identifier: "go:github.com/rakyll/hey", installedVersion: "0.1.5", latestVersion: nil)
    let installedSnapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: [installedGo]),
        catalogPackages: []
    )
    #expect(menuBarCommandPackage(id: "go:github.com/rakyll/hey", kind: .install, snapshot: installedSnapshot) == nil)
}

@Test func menuBarInstallSynthesizesUninstalledPkgxPackageWhenNotInCatalog() {
    let snapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: []
    )

    let package = menuBarCommandPackage(id: "pkgx:charm.sh/gum", kind: .install, snapshot: snapshot)
    #expect(package?.manager == .pkgx)
    #expect(package?.identifier == "pkgx:charm.sh/gum")
    #expect(package?.displayName == "gum")
    #expect(package?.packageToken == "charm.sh/gum")
    #expect(package?.installedVersion == nil)
    #expect(package?.homepage == "https://pkgx.dev/pkgs/charm.sh/gum/")

    let packages = menuBarCommandInstallPackages(ids: ["pkgx:charm.sh/gum"], snapshot: snapshot)
    #expect(packages.count == 1)
    #expect(packages.first?.identifier == "pkgx:charm.sh/gum")

    let installedPkgx = ManagedPackage(manager: .pkgx, identifier: "pkgx:charm.sh/gum", installedVersion: "2.0.0", latestVersion: nil)
    let installedSnapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: [installedPkgx]),
        catalogPackages: []
    )
    #expect(menuBarCommandPackage(id: "pkgx:charm.sh/gum", kind: .install, snapshot: installedSnapshot) == nil)
}

@Test func helperInstallIsHeldRatherThanDroppedWhileTheHostIsBusy() {
    let id = CargoHelper.binstall.promptKey

    #expect(menuBarHelperInstallDisposition(id: id, isBusy: false) == .start(.binstall))
    // The app's button gate and this receive are not atomic, so a request can still arrive during a
    // refresh. Holding it is what keeps the click from meaning nothing.
    #expect(menuBarHelperInstallDisposition(id: id, isBusy: true) == .hold(.binstall))
    // An id no manager claims is not something to hold onto.
    #expect(menuBarHelperInstallDisposition(id: "brew:curl", isBusy: false) == .ignore)
    #expect(menuBarHelperInstallDisposition(id: "brew:curl", isBusy: true) == .ignore)
}

@Test func aSecondClickDoesNotBecomeASecondInstall() {
    let binstall = CargoHelper.binstall.promptKey
    // Two clicks can land before the first snapshot disables the button. While that helper is the
    // running action, another request for it is nothing to act on — holding it would re-run the
    // whole install once the first finished, and `--force` means the work really is redone.
    #expect(menuBarHelperInstallDisposition(id: binstall, isBusy: true, installing: binstall) == .ignore)
    #expect(menuBarHelperInstallDisposition(id: binstall, isBusy: false, installing: binstall) == .ignore)
    // A different helper arriving during an install is still worth holding.
    #expect(
        menuBarHelperInstallDisposition(
            id: CargoHelper.installUpdate.promptKey, isBusy: true, installing: binstall
        ) == .hold(.installUpdate)
    )
}

@Test func menuBarRefreshesOnLaunchWhenInventoryIsMissingIncompleteOrStale() {
    let now = Date(timeIntervalSince1970: 10_000)
    let fresh = PackageInventory(generatedAt: now.addingTimeInterval(-(menuBarRefreshInterval - 1)), packages: [])
    let stale = PackageInventory(generatedAt: now.addingTimeInterval(-menuBarRefreshInterval), packages: [])
    let catalog = [ManagedPackage(manager: .homebrew, name: "git", installedVersion: nil, latestVersion: "1")]

    #expect(menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot(), now: now))
    #expect(menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot(inventory: fresh), now: now))
    #expect(!menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot(inventory: fresh, catalogPackages: catalog), now: now))
    #expect(menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot(inventory: stale, catalogPackages: catalog), now: now))
    #expect(menuBarShouldRefreshOnLaunch(snapshot: PackageHostSnapshot(
        inventory: fresh,
        catalogPackages: catalog,
        loadingManagers: [.homebrew]
    ), now: now))
}

@Test func managerScanResultReplacesOnlyItsPackagesAtStableGenerationDate() {
    let generatedAt = Date(timeIntervalSince1970: 100)
    let oldBrew = ManagedPackage(manager: .homebrew, name: "old", installedVersion: "1", latestVersion: nil)
    let npm = ManagedPackage(manager: .npm, name: "npm", installedVersion: "1", latestVersion: nil)
    let newBrew = ManagedPackage(manager: .homebrew, name: "new", installedVersion: "2", latestVersion: nil)
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [oldBrew, npm]))

    let merged = menuBarSnapshot(
        snapshot,
        merging: PackageManagerScanResult(manager: .homebrew, packages: [newBrew]),
        generatedAt: generatedAt,
        errors: ["warning"]
    )

    #expect(merged.inventory?.generatedAt == generatedAt)
    #expect(merged.inventory?.packages == [newBrew, npm])
    #expect(merged.inventory?.errors == ["warning"])
}

@Test func successfulActionsUpdateSnapshotImmediately() {
    let installed = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let catalog = ManagedPackage(manager: .npm, name: "eslint", installedVersion: nil, latestVersion: "9")
    var snapshot = PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        catalogPackages: [catalog]
    )

    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .install, package: catalog)
    #expect(snapshot.inventory?.packages.first { $0.identifier == catalog.identifier }?.installedVersion == "9")

    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .update, package: installed)
    #expect(snapshot.inventory?.packages.first { $0.identifier == installed.identifier }?.installedVersion == "2")
    #expect(snapshot.inventory?.packages.first { $0.identifier == installed.identifier }?.isOutdated == false)

    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .uninstall, package: installed)
    #expect(snapshot.inventory?.packages.contains { $0.identifier == installed.identifier } == false)
}

@Test func successfulSparkleUpdateLeavesOutdatedImmediately() throws {
    let package = ManagedPackage(manager: .macApp, identifier: "mac-app:dev.thanhtran.macgit",
        displayName: "Commit+", installedVersion: "1.0.9", latestVersion: "1.1.0",
        repo: "https://github.com/Commit-Plus/macgit", installLocation: "/Applications/Commit+.app",
        bundleIdentifier: "dev.thanhtran.macgit", appProvenance: .direct, versionSource: .sparkle,
        updateDownloadURL: "https://github.com/Commit-Plus/macgit/releases/download/v1.1.0/Commit+-1.1.0-arm64.zip")
    let snapshot = menuBarSnapshot(PackageHostSnapshot(inventory: PackageInventory(packages: [package])),
        applyingSuccessfulAction: .update, package: package)
    let updated = try #require(snapshot.inventory?.packages.first)
    #expect(updated.installedVersion == "1.1.0")
    #expect(!updated.isOutdated)
    #expect(updated.bundleIdentifier == package.bundleIdentifier)
    #expect(updated.sourceTitle == "Sparkle App")
    #expect(updated.repo == package.repo)
    #expect(updated.updateDownloadURL == package.updateDownloadURL)
}

@Test func uninstallingManagedPythonKeepsOtherInstalledVersions() {
    let python = ManagedPackage(
        manager: .uv,
        name: "uv:cpython:3.13",
        installedVersion: "3.13.2",
        installedVersions: ["3.13.2", "3.13.1"],
        latestVersion: "3.13.2",
        summary: "uv-managed Python"
    )
    let snapshot = menuBarSnapshot(
        PackageHostSnapshot(inventory: PackageInventory(packages: [python])),
        applyingSuccessfulAction: .uninstall,
        package: python
    )

    #expect(snapshot.inventory?.packages.first?.installedVersion == "3.13.1")
    #expect(snapshot.inventory?.packages.first?.installedVersions == ["3.13.1"])
}

@Test func uninstallingPkgxPackageKeepsOtherInstalledVersions() {
    let gum = ManagedPackage(
        manager: .pkgx,
        identifier: "pkgx:charm.sh/gum",
        displayName: "gum",
        installedVersion: "2.0.0",
        installedVersions: ["2.0.0", "1.0.0"],
        latestVersion: "2.1.0",
        installLocation: "/Users/test/.pkgx/charm.sh/gum/v2.0.0",
        binaryPath: "/Users/test/.pkgx/charm.sh/gum/v2.0.0/bin/gum"
    )
    let snapshot = menuBarSnapshot(
        PackageHostSnapshot(inventory: PackageInventory(packages: [gum])),
        applyingSuccessfulAction: .uninstall,
        package: gum
    )

    let surviving = snapshot.inventory?.packages.first
    #expect(surviving?.installedVersion == "1.0.0")
    #expect(surviving?.installedVersions == ["1.0.0"])
    #expect(surviving?.installLocation == "/Users/test/.pkgx/charm.sh/gum/v1.0.0")
    #expect(surviving?.binaryPath == "/Users/test/.pkgx/charm.sh/gum/v1.0.0/bin/gum")
}

@Test func updatingPkgxPackageRemapsActionPathsAndSubsequentUninstallPreservesOldVersion() {
    let gum1 = ManagedPackage(
        manager: .pkgx,
        identifier: "pkgx:charm.sh/gum",
        displayName: "gum",
        installedVersion: "1.0.0",
        installedVersions: ["1.0.0"],
        latestVersion: "2.0.0",
        installLocation: "/Users/test/.pkgx/charm.sh/gum/v1.0.0",
        binaryPath: "/Users/test/.pkgx/charm.sh/gum/v1.0.0/bin/gum"
    )
    var snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [gum1]))

    // 1. Update pkgx package from 1.0.0 to 2.0.0
    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .update, package: gum1)
    let updatedGum = snapshot.inventory?.packages.first
    #expect(updatedGum?.installedVersion == "2.0.0")
    #expect(updatedGum?.installedVersions == ["2.0.0", "1.0.0"])
    #expect(updatedGum?.otherInstalledVersions == ["1.0.0"])
    #expect(updatedGum?.installLocation == "/Users/test/.pkgx/charm.sh/gum/v2.0.0")
    #expect(updatedGum?.binaryPath == "/Users/test/.pkgx/charm.sh/gum/v2.0.0/bin/gum")
    #expect(updatedGum?.isOutdated == false)

    // 2. Subsequent uninstall of the updated package (v2.0.0)
    guard let packageToUninstall = updatedGum else { return }
    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .uninstall, package: packageToUninstall)
    let survivingGum = snapshot.inventory?.packages.first
    #expect(survivingGum?.installedVersion == "1.0.0")
    #expect(survivingGum?.installedVersions == ["1.0.0"])
    #expect(survivingGum?.otherInstalledVersions == [])
    #expect(survivingGum?.installLocation == "/Users/test/.pkgx/charm.sh/gum/v1.0.0")
    #expect(survivingGum?.binaryPath == "/Users/test/.pkgx/charm.sh/gum/v1.0.0/bin/gum")
}

@Test(arguments: [false, true]) func nativeHostSingleAndBulkActionsRespectPreference(receipted: Bool) {
    let receipt = NativeCaskInstallation(token: "example", version: "1", appPath: "/Applications/Example.app",
        bundleIdentifier: "com.example.app", teamIdentifier: "TEAM", shortVersion: "1", bundleVersion: "1")
    let native = ManagedPackage(manager: .macApp, identifier: "mac-app:com.example.app", catalogIdentifier: "brew:cask:example",
        installedVersion: "1", latestVersion: "2", installLocation: receipt.appPath, bundleIdentifier: receipt.bundleIdentifier,
        appProvenance: .direct, nativeCaskInstallation: receipted ? receipt : nil)
    let brew = ManagedPackage(manager: .homebrew, identifier: "brew:cask:another", installedVersion: "1", latestVersion: "2")
    for enabled in [false, true] {
        let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [native, brew]), nativeCaskManagementEnabled: enabled)
        #expect((menuBarCommandPackage(id: native.id, kind: .update, snapshot: snapshot) != nil) == enabled)
        #expect((menuBarCommandPackage(id: native.id, kind: .uninstall, snapshot: snapshot) != nil) == enabled)
        #expect(menuBarCommandUpdateAllPackages(snapshot: snapshot).count == (enabled ? 2 : 1))
        #expect(menuBarCommandPackage(id: brew.id, kind: .update, snapshot: snapshot) == brew)
        let state = MenuBarMenuState(inventory: PackageInventory(packages: [native]), nativeCaskManagementEnabled: enabled)
        #expect(state.statusSymbolName == (enabled ? "shippingbox.fill" : "shippingbox"))
    }
}

@Test(arguments: [false, true])
func menuBarRefreshesLegacySparkleInventory(hasDownload: Bool) {
    let now = Date()
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:com.binarynights.ForkLift",
        installedVersion: "4.7.2", latestVersion: "4.7.5", appProvenance: .direct, versionSource: .sparkle,
        updateDownloadURL: hasDownload ? "https://download.binarynights.com/ForkLift/ForkLift4.zip" : nil)
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(generatedAt: now, packages: [app]),
        catalogPackages: [ManagedPackage(manager: .homebrew, name: "git", installedVersion: nil, latestVersion: "1")])
    #expect(menuBarShouldRefreshOnLaunch(snapshot: snapshot, now: now) == !hasDownload)
}

@Test func irnBruInstallResolvesUncataloguedTap() {
    let snapshot = PackageHostSnapshot()
    let package = menuBarCommandPackage(id: "bru:owner/tap/tool:", kind: .install, snapshot: snapshot)
    #expect(package?.manager == .irnbru)
    #expect(package?.packageToken == "owner/tap/tool")
    #expect(menuBarCommandPackage(id: "bru:--help:", kind: .install, snapshot: snapshot) == nil)
}

@Test(arguments: PackageManagerKind.localCases)
func successfulUpdateClearsOnlyTheUpdatedRow(manager: PackageManagerKind) throws {
    let target = ManagedPackage(manager: manager, identifier: "target", installedVersion: "1", latestVersion: "2",
        appProvenance: manager == .macApp ? .appStore : nil)
    let other = ManagedPackage(manager: manager, identifier: "other", installedVersion: "1", latestVersion: "2")
    let before = PackageHostSnapshot(inventory: PackageInventory(packages: [target, other]))
    let after = menuBarSnapshot(before, applyingSuccessfulAction: .update, package: target)
    #expect(after.inventory?.outdatedPackages == [other])
    #expect(after.inventory?.packages.first?.installedVersion == "2")
}

@Test(arguments: [false, true])
func nativeUpdatePublishesCommittedReceiptImmediately(alreadyManaged: Bool) throws {
    func receipt(_ version: String) -> NativeCaskInstallation {
        NativeCaskInstallation(token: "example", version: version, appPath: "/Applications/Example.app",
            bundleIdentifier: "com.example.app", teamIdentifier: "TEAM", shortVersion: version, bundleVersion: "build-\(version)")
    }
    let installed = receipt("3")
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:com.example.app", catalogIdentifier: "brew:cask:example",
        installedVersion: "1", latestVersion: "2", installLocation: installed.appPath, bundleIdentifier: installed.bundleIdentifier,
        appProvenance: .direct, nativeCaskInstallation: alreadyManaged ? receipt("1") : nil)
    let before = PackageHostSnapshot(inventory: PackageInventory(packages: [app]), nativeCaskManagementEnabled: true)
    let after = menuBarSnapshot(before, applyingSuccessfulAction: .update, package: app, receipt: installed)
    let updated = try #require(after.inventory?.packages.first)
    #expect(after.inventory?.outdatedPackages.isEmpty == true)
    #expect(updated.installedVersions == ["3"])
    #expect(updated.bundleVersion == installed.bundleVersion)
    #expect(updated.nativeCaskInstallation == installed)
}

@Test func postActionScanKeepsSuccessfulUpdatesOnFailureAndAcceptsNewerVersions() throws {
    let package = ManagedPackage(manager: .npm, name: "eslint", installedVersion: "1", latestVersion: "2")
    let other = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    var snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [package, other]))
    snapshot = menuBarSnapshot(snapshot, applyingSuccessfulAction: .update, package: package)
    let failed = PackageManagerScanResult(manager: .npm, packages: [], errors: ["offline"])
    snapshot = menuBarSnapshot(snapshot, merging: failed, generatedAt: Date(), errors: failed.errors, preservingOnFailure: true)
    #expect(snapshot.inventory?.packages.count == 2)
    #expect(snapshot.inventory?.outdatedPackages == [other])
    #expect(snapshot.inventory?.errors == failed.errors)

    let newer = ManagedPackage(manager: .npm, name: "eslint", installedVersion: "2", latestVersion: "3")
    snapshot = menuBarSnapshot(snapshot, merging: PackageManagerScanResult(manager: .npm, packages: [newer]),
        generatedAt: Date(), errors: [], preservingOnFailure: true)
    #expect(snapshot.inventory?.outdatedPackages == [other, newer])
}

@Test func legacyNpxOffersWaitForRequestAwareScan() throws {
    let data = Data(#"{"manager":"npx","identifier":"npx:npm","installedVersion":"11.17.0","latestVersion":"12.2.3"}"#.utf8)
    let npm = try JSONDecoder().decode(ManagedPackage.self, from: data)
    let snapshot = PackageHostSnapshot(inventory: PackageInventory(packages: [npm]), catalogPackages: [npm])
    #expect(menuBarShouldRefreshOnLaunch(snapshot: snapshot))
    #expect(menuBarCommandUpdateAllPackages(snapshot: snapshot).isEmpty)
    #expect(menuBarCommandPackage(id: npm.id, kind: .update, snapshot: snapshot) == nil)
}
