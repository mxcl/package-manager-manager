import Foundation
import AppKit
import SwiftUI
import PMMCore
import Testing
@testable import PMMApp

@MainActor
@Test func modelDefaultsToHomeSection() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)

    #expect(model.selectedSection == .home)
    #expect(MainWindowSection.librarySections.first == .home)
    #expect(RemoteHostSection.allCases == [.installed, .outdated])
}

@Test func terminalOutputStripsANSIEscapesAndReplacesCarriageReturnLine() {
    let output = mainWindowTerminalAttributedOutput("old\r\u{1B}[32mnew\u{1B}[0m\u{1B}[K\n")

    #expect(output.string == "new\n")
    #expect(output.attribute(.foregroundColor, at: 0, effectiveRange: nil) is NSColor)
}

@Test func terminalOutputCarriageReturnOverwritesWithoutImplicitErase() {
    let output = mainWindowTerminalAttributedOutput("abcdef\rxy")

    #expect(output.string == "xycdef")
}

@Test func terminalOutputHandlesCursorUpLineReplacement() {
    let output = mainWindowTerminalAttributedOutput("Downloading\nExtracting\n\u{1B}[1A\u{1B}[2KInstalling\n")

    #expect(output.string == "Downloading\nInstalling\n")
}

@Test func terminalOutputHandlesRepeatedMultilineProgressReplacement() {
    let output = mainWindowTerminalAttributedOutput("""
    Header
    : Bottle pitchfork ## Downloading 1.3MB
    : Bottle usage #### Downloading
    \u{1B}[2A\u{1B}[G\u{1B}[K: Bottle pitchfork ### Downloading 1.8MB
    \u{1B}[K: Bottle usage ##### Downloaded
    \u{1B}[2F\u{1B}[K: Bottle pitchfork #### Downloading 2.1MB
    \u{1B}[K: Bottle usage ##### Downloaded
    """)

    #expect(output.string == """
    Header
    : Bottle pitchfork #### Downloading 2.1MB
    : Bottle usage ##### Downloaded
    """)
}

@Test func terminalOutputCarriageReturnTargetsCurrentPhysicalRowAfterWrap() {
    let output = mainWindowTerminalAttributedOutput(String(repeating: "a", count: 82) + "\rxy\u{1B}[K")

    #expect(output.string == String(repeating: "a", count: 80) + "\nxy")
}

@Test func terminalOutputCursorMovementAccountsForEightyColumnWraps() {
    let longProgress = String(repeating: "a", count: 90)
    let output = mainWindowTerminalAttributedOutput("""
    \(longProgress)
    status
    \u{1B}[3A\u{1B}[2Kdone
    """)

    #expect(output.string == "done\n" + String(repeating: "a", count: 10) + "\nstatus")
}

@Test func terminalOutputEraseLineDoesNotDeleteFollowingRows() {
    let output = mainWindowTerminalAttributedOutput("first\nsecond\nthird\n\u{1B}[2A\u{1B}[2Kreplacement")

    #expect(output.string == "first\nreplacement\nthird")
}

@Test func terminalOutputSupportsTrueColorAndWideCharacters() {
    let output = mainWindowTerminalAttributedOutput("\u{1B}[38;2;12;34;56m✔\u{1B}[0m ok")

    #expect(output.string == "✔ ok")
    #expect(output.attribute(.foregroundColor, at: 0, effectiveRange: nil) is NSColor)
}

@Test func terminalOutputGroupsContiguousStylesIntoRuns() {
    let uniform = mainWindowTerminalAttributedOutput(String(repeating: "a", count: 10_000))
    let mixed = mainWindowTerminalAttributedOutput("plain \u{1B}[1;32mbold green\u{1B}[0m plain")

    #expect(attributeRunCount(in: uniform) == 1)
    #expect(attributeRunCount(in: mixed) == 3)
}

private func attributeRunCount(in string: NSAttributedString) -> Int {
    var count = 0
    string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { _, _, _ in count += 1 }
    return count
}

@Test func terminalOutputRewritesExactlyEightyColumnProgressRows() {
    func progress(_ name: String, marks: Int, status: String) -> String {
        let prefix = "\u{1B}[34m: \u{1B}[0mBottle \(name)"
        let visiblePrefix = ": Bottle \(name)"
        let suffix = "\(String(repeating: "#", count: marks)) \(status)"
        return prefix + String(repeating: " ", count: 80 - visiblePrefix.count - suffix.count) + suffix
    }
    let firstAlpha = progress("alpha (1.0.0)", marks: 2, status: "Downloading 1.2MB/8.0MB")
    let firstBeta = progress("beta (2.0.0)", marks: 8, status: "Downloading 2.1MB/4.0MB")
    let finalAlpha = progress("alpha (1.0.0)", marks: 10, status: "Downloaded 8.0MB")
    let finalBeta = progress("beta (2.0.0)", marks: 10, status: "Downloaded 4.0MB")
    let output = "header\r\n" + firstAlpha + "\r\n" + firstBeta + "\r\n"
        + "\u{1B}[2A\r\u{1B}[2K" + finalAlpha + "\r\n"
        + "\r\u{1B}[2K" + finalBeta + "\r\n"

    let rendered = mainWindowTerminalAttributedOutput(output).string

    #expect(mainWindowTerminalAttributedOutput(firstAlpha).string == firstAlpha.replacingOccurrences(of: "\u{1B}[34m", with: "").replacingOccurrences(of: "\u{1B}[0m", with: ""))
    #expect(rendered.contains("header"))
    #expect(rendered.contains("Bottle alpha (1.0.0)"))
    #expect(rendered.contains("Downloaded 8.0MB"))
    #expect(rendered.contains("Downloaded 4.0MB"))
}

@MainActor
@Test func terminalDemoPreservesCompletedProgressAndEarlierOutput() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: root)
    )

    model.showTerminalDemo()
    let rendered = mainWindowTerminalAttributedOutput(model.packageActionOutput).string

    #expect(rendered.contains("==> Downloading https://ghcr.io/"))
    #expect(rendered.contains("Bottle alpha (1.0.0)"))
    #expect(rendered.contains("Bottle beta (2.0.0)"))
    #expect(rendered.contains("Downloaded 8.0MB"))
    #expect(rendered.contains("Downloaded 4.0MB"))
    #expect(!rendered.contains(".1MB/\n4.0MB"))
}

@Test func terminalOutputDoesNotWrapHomebrewManifestLineBeforeEightyColumns() {
    let line = "==> Downloading https://ghcr.io/v2/homebrew/core/talosctl/manifests/1.13.6"
    let output = mainWindowTerminalAttributedOutput(line)

    #expect(line.count < 80)
    #expect(output.string == line)
}

@Test func terminalScrollViewAllowsForEightyColumnsAndItsScroller() {
    #expect(TerminalOutputTextView.scrollViewWidth > TerminalOutputTextView.eightyColumnWidth)
}

@MainActor
@Test func inventoryApplyDoesNotSelectPackageAutomatically() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "pkg", installedVersion: "1", latestVersion: "1")

    model.apply(
        inventory: PackageInventory(packages: [package]),
        index: PackageIndex(packages: [package], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )

    #expect(model.selectedPackage == nil)
}

@Test func miseRuntimesAppearInTheirEcosystemSections() {
    let packages = [
        ManagedPackage(manager: .mise, identifier: "mise:node", displayName: "Node.js", installedVersion: "22.17.0", latestVersion: nil),
        ManagedPackage(manager: .mise, identifier: "mise:python", displayName: "Python", installedVersion: "3.13.5", latestVersion: nil),
        ManagedPackage(manager: .mise, identifier: "mise:rust", displayName: "Rust", installedVersion: "1.88.0", latestVersion: nil),
    ]
    let index = PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.javascript]?.map(\.identifier) == ["mise:node"])
    #expect(index.packagesBySection[.python]?.map(\.identifier) == ["mise:python"])
    #expect(index.packagesBySection[.rust]?.map(\.identifier) == ["mise:rust"])
}

@MainActor
@Test func modelLoadsPackagesFromHostSnapshotStore() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PackageHostStore(directory: root)
    let package = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let catalogPackage = ManagedPackage(
        manager: .homebrew,
        name: "new-tool",
        installedVersion: nil,
        latestVersion: "1",
        lastUpdatedAt: "2026-06-01T00:00:00Z",
        pulseKind: "new"
    )
    try store.save(PackageHostSnapshot(
        inventory: PackageInventory(packages: [package]),
        catalogPackages: [catalogPackage],
        isRefreshing: true,
        runningAction: PackageHostRunningAction(
            kind: .update,
            packageID: package.id,
            displayName: "git",
            command: "brew upgrade git",
            output: "Already up-to-date\n"
        )
    ))

    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, store: store, usesPackageHostNotifications: false)

    await model.waitForHostSync()

    #expect(model.packages == [package])
    #expect(model.isReloading)
    #expect(model.updatingPackageName == "git")
    #expect(model.packageActionCommand == "brew upgrade git")
    #expect(model.packageActionOutput == "Already up-to-date\n")
    #expect(model.installingPackageName == nil)
    #expect(model.count(for: .outdated) == 1)
    #expect(model.count(for: .newUpdated) == 1)
}

@MainActor
@Test func modelMapsInstallSnapshotToPackageActionOutput() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "curl", installedVersion: nil, latestVersion: "8")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [package],
        runningAction: PackageHostRunningAction(
            kind: .install,
            packageID: package.id,
            displayName: "curl",
            command: "brew install curl",
            output: "Installing curl\n"
        )
    ))

    #expect(model.installingPackageName == "curl")
    #expect(model.packageActionCommand == "brew install curl")
    #expect(model.packageActionOutput == "Installing curl\n")
    #expect(model.updatingPackageName == nil)
}

@MainActor
@Test func failedPackageActionStaysAvailableUntilDismissed() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let inventory = PackageInventory(packages: [package])

    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        runningAction: PackageHostRunningAction(
            kind: .update,
            packageID: package.id,
            displayName: "git",
            command: "brew upgrade git",
            output: "Updating git\n"
        )
    ))
    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        errorMessage: "Update failed"
    ))

    #expect(model.updatingPackageName == nil)
    #expect(model.packageActionCommand == "brew upgrade git")
    #expect(model.packageActionOutput == "Updating git\n")
    #expect(model.packageActionError == "Update failed")

    model.dismissPackageAction()

    #expect(model.packageActionCommand == nil)
    #expect(model.packageActionOutput == "")
    #expect(model.packageActionError == nil)
}

@MainActor
@Test func localActionOutputAcceptsOnlyTheCurrentAction() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let git = package(.homebrew, "git", installedVersion: "1", latestVersion: "2")
    let curl = package(.homebrew, "curl", installedVersion: "1", latestVersion: "2")
    let inventory = PackageInventory(packages: [git, curl])

    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        runningAction: PackageHostRunningAction(kind: .update, packageID: git.id, displayName: git.displayName)
    ))
    model.applyHostActionOutput(kind: .update, packageID: git.id, output: "first")
    model.applyHostActionOutput(kind: .uninstall, packageID: git.id, output: "wrong kind")
    model.applyHostActionOutput(kind: .update, packageID: curl.id, output: "wrong package")
    #expect(model.packageActionOutput == "first")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        runningAction: PackageHostRunningAction(kind: .update, packageID: curl.id, displayName: curl.displayName)
    ))
    model.applyHostActionOutput(kind: .update, packageID: git.id, output: "stale")
    model.applyHostActionOutput(kind: .update, packageID: curl.id, output: "second")
    #expect(model.packageActionOutput == "second")

    model.apply(snapshot: PackageHostSnapshot(inventory: inventory))
    model.applyHostActionOutput(kind: .update, packageID: curl.id, output: "late")
    #expect(model.packageActionOutput == "")
}

@MainActor
@Test func consecutiveRunsOfTheSamePackageRejectStaleOutput() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let git = package(.homebrew, "git", installedVersion: "1", latestVersion: "2")
    let inventory = PackageInventory(packages: [git])
    let firstRunID = UUID()
    let secondRunID = UUID()

    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        runningAction: PackageHostRunningAction(
            runID: firstRunID,
            kind: .update,
            packageID: git.id,
            displayName: git.displayName
        )
    ))
    model.applyHostActionOutput(runID: firstRunID, kind: .update, packageID: git.id, output: "first run")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: inventory,
        runningAction: PackageHostRunningAction(
            runID: secondRunID,
            kind: .update,
            packageID: git.id,
            displayName: git.displayName
        )
    ))
    model.applyHostActionOutput(runID: firstRunID, kind: .update, packageID: git.id, output: "stale first run")
    #expect(model.packageActionOutput == "")

    model.applyHostActionOutput(runID: secondRunID, kind: .update, packageID: git.id, output: "second run")
    #expect(model.packageActionOutput == "second run")
}

@MainActor
@Test func modelCanInstallOnlyCatalogPackagesNotAlreadyInstalled() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let installed = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "1")
    let missing = ManagedPackage(manager: .homebrew, name: "curl", installedVersion: nil, latestVersion: "8")
    let alreadyInstalledCatalog = ManagedPackage(manager: .homebrew, name: "git", installedVersion: nil, latestVersion: "2")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        catalogPackages: [missing, alreadyInstalledCatalog],
        runningAction: PackageHostRunningAction(kind: .install, packageID: missing.id, displayName: "curl")
    ))

    #expect(model.canInstall(missing))
    #expect(!model.canInstall(alreadyInstalledCatalog))
    #expect(model.installingPackageName == "curl")
    #expect(model.packageActionCommand == nil)
    #expect(model.packageActionOutput == "")
}

@MainActor
@Test func modelShowsLoadingWhenHostSnapshotIsMissing() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: root)
    )

    #expect(model.isReloading)
    #expect(model.displayedPackages.isEmpty)
    #expect(model.isLoadingCount(for: .homebrew))
}

@MainActor
@Test func sectionSelectionClearsPackageSelection() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "pkg", installedVersion: "1", latestVersion: "2")

    model.apply(
        inventory: PackageInventory(packages: [package]),
        index: PackageIndex(packages: [package], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.select(package)
    model.selectedLinkTab = .docs
    model.selectSection(.outdated)

    #expect(model.selectedPackage == nil)
    #expect(model.selectedLinkTab == nil)
}

@MainActor
@Test func updateAllToolbarStateOnlyEnablesForOutdatedSectionWithSupportedPackages() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let supported = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let unsupported = ManagedPackage(manager: .uvx, name: "ruff", installedVersion: "1", latestVersion: "2")

    model.apply(
        inventory: PackageInventory(packages: [supported, unsupported]),
        index: PackageIndex(packages: [supported, unsupported], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )

    #expect(!model.showsUpdateAllOutdatedPackages)
    #expect(!model.canUpdateAllOutdatedPackages)

    model.selectSection(.outdated)

    #expect(model.showsUpdateAllOutdatedPackages)
    #expect(model.canUpdateAllOutdatedPackages)

    #expect(!model.canUpdateSelectedOutdatedPackages)
    model.selectPackages([supported.id, unsupported.id])
    #expect(model.canUpdateSelectedOutdatedPackages)
    #expect(model.selectedUpdatablePackages == [supported])
    model.selectPackages([unsupported.id])
    #expect(!model.canUpdateSelectedOutdatedPackages)
    #expect(model.canUpdateAllOutdatedPackages)

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [supported, unsupported]),
        runningAction: PackageHostRunningAction(kind: .update, packageID: supported.id, displayName: "git")
    ))

    #expect(!model.canUpdateAllOutdatedPackages)
}

@MainActor
@Test(arguments: ["rustup:rustup", "rustup:toolchain:stable-aarch64-apple-darwin"])
func selectingOneOutdatedRustupPackageEnablesUpdateSelected(identifier: String) {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .rustup, identifier: identifier,
                                   installedVersion: "1.100.0", latestVersion: "1.100.1")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [package])))
    model.selectSection(.outdated)
    model.select(package)
    #expect(model.canUpdateSelectedOutdatedPackages)
    #expect(model.selectedUpdatablePackages.map(\.id) == [package.id])
}

@MainActor
@Test func multipleOutdatedSelectionHidesPackageDetailAndTargetsSelectedPackages() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let git = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let eslint = ManagedPackage(manager: .npm, name: "eslint", installedVersion: "1", latestVersion: "2")

    model.apply(
        inventory: PackageInventory(packages: [git, eslint]),
        index: PackageIndex(packages: [git, eslint], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.selectSection(.outdated)
    model.selectPackages([git.id, eslint.id])

    #expect(model.selectedPackage == nil)
    #expect(model.hasMultipleSelectedPackages)
    #expect(model.canUpdateSelectedOutdatedPackages)
    #expect(model.canUpdateAllOutdatedPackages)

    model.selectPackages([git.id])

    #expect(model.selectedPackage == git)
    #expect(!model.hasMultipleSelectedPackages)
    #expect(model.canUpdateSelectedOutdatedPackages)
    #expect(model.selectedUpdatablePackages == [git])
}

@MainActor
@Test func outdatedSelectionSupportsCommandToggleAndShiftRange() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let packages = ["eslint", "prettier", "typescript"].map {
        ManagedPackage(manager: .npm, name: $0, installedVersion: "1", latestVersion: "2")
    }
    model.apply(
        inventory: PackageInventory(packages: packages),
        index: PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.selectSection(.outdated)
    let displayed = model.displayedPackages

    model.select(displayed[0])
    model.select(displayed[2], selectingRange: true)
    #expect(model.selectedPackageIDs == Set(displayed.map(\.id)))

    model.select(displayed[1], extendingSelection: true)
    #expect(model.selectedPackageIDs == [displayed[0].id, displayed[2].id])
}

@MainActor
@Test func homeSelectionClearsPackageSelection() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "pkg", installedVersion: "1", latestVersion: "2")

    model.apply(
        inventory: PackageInventory(packages: [package]),
        index: PackageIndex(packages: [package], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.select(package)
    model.selectedLinkTab = .docs
    model.selectSection(.home)

    #expect(model.selectedPackage == nil)
    #expect(model.selectedLinkTab == nil)
}

@MainActor
@Test func adjacentPackageSelectionMovesWithinDisplayedPackages() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let packages = [package(.homebrew, "alpha"), package(.homebrew, "beta"), package(.homebrew, "gamma")]

    model.apply(
        inventory: PackageInventory(packages: packages),
        index: PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.selectSection(.installed)
    model.select(packages[1])

    #expect(model.selectAdjacentPackage(offset: 1))
    #expect(model.selectedPackage?.displayName == "gamma")
    #expect(model.selectAdjacentPackage(offset: 1))
    #expect(model.selectedPackage?.displayName == "gamma")
    #expect(model.selectAdjacentPackage(offset: -1))
    #expect(model.selectedPackage?.displayName == "beta")
}

@MainActor
@Test func packageSelectionResetsSelectedBrowserTab() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let first = package(.homebrew, "alpha")
    let second = package(.homebrew, "beta")

    model.apply(
        inventory: PackageInventory(packages: [first, second]),
        index: PackageIndex(packages: [first, second], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.select(first)
    model.selectedLinkTab = .docs
    model.select(second)

    #expect(model.selectedLinkTab == nil)
    #expect(model.discoverPackageIDToScrollIntoView == nil)
}

@MainActor
@Test func packageURLSelectsBrewPackage() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, store: PackageHostStore(directory: root))
    let zsh = ManagedPackage(manager: .homebrew, identifier: "brew:zsh", displayName: "zsh", installedVersion: "1", latestVersion: "1")

    model.apply(
        inventory: PackageInventory(packages: [zsh]),
        index: PackageIndex(packages: [zsh], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://brew/zsh")!))
    #expect(model.selectedSection == .homebrew)
    #expect(model.selectedPackage == zsh)
    #expect(model.discoverPackageIDToScrollIntoView == nil)
}

@MainActor
@Test func packageURLSelectionWaitsForInventory() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, store: PackageHostStore(directory: root))
    let zsh = ManagedPackage(manager: .homebrew, identifier: "brew:zsh", displayName: "zsh", installedVersion: "1", latestVersion: "1")

    #expect(!model.openPackageURL(URL(string: "pkgmgrmgr://brew/zsh")!))
    #expect(model.selectedSection == .homebrew)
    #expect(model.selectedPackage == nil)

    model.apply(
        inventory: PackageInventory(packages: [zsh]),
        index: PackageIndex(packages: [zsh], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )

    #expect(model.selectedPackage == zsh)
}

@Test func packageURLRequestParsesInstallIdentifiers() throws {
    let cask = try #require(MainWindowPackageURLRequest(identifier: "brew:cask:codex"))
    #expect(cask.manager == .homebrew)
    #expect(cask.name == "cask/codex")
    #expect(cask.identifier == "brew:cask:codex")
    #expect(cask.section == .apps)

    let scoped = try #require(MainWindowPackageURLRequest(identifier: "npm:@scope/tool"))
    #expect(scoped.manager == .npm)
    #expect(scoped.name == "@scope/tool")
    #expect(scoped.identifier == "npm:@scope/tool")
    #expect(scoped.section == .javascript)

    let pnpm = try #require(MainWindowPackageURLRequest(identifier: "pnpm:@scope/tool"))
    #expect(pnpm.manager == .pnpm)
    #expect(pnpm.name == "@scope/tool")
    #expect(pnpm.identifier == "pnpm:@scope/tool")
    #expect(pnpm.section == .javascript)

    let pnpmURL = try #require(MainWindowPackageURLRequest(url: URL(string: "pkgmgrmgr://pnpm/@scope/tool")!))
    #expect(pnpmURL.manager == .pnpm)
    #expect(pnpmURL.name == "@scope/tool")
    #expect(pnpmURL.identifier == "pnpm:@scope/tool")
    #expect(pnpmURL.section == .javascript)

    let bunPkg = try #require(MainWindowPackageURLRequest(identifier: "bun:@scope/tool"))
    #expect(bunPkg.manager == .bun)
    #expect(bunPkg.name == "@scope/tool")
    #expect(bunPkg.identifier == "bun:@scope/tool")
    #expect(bunPkg.section == .javascript)

    let bunURL = try #require(MainWindowPackageURLRequest(url: URL(string: "pkgmgrmgr://bun/@scope/tool")!))
    #expect(bunURL.manager == .bun)
    #expect(bunURL.name == "@scope/tool")
    #expect(bunURL.identifier == "bun:@scope/tool")
    #expect(bunURL.section == .javascript)

    let pipxPkg = try #require(MainWindowPackageURLRequest(identifier: "pipx:cowsay"))
    #expect(pipxPkg.manager == .pipx)
    #expect(pipxPkg.name == "cowsay")
    #expect(pipxPkg.identifier == "pipx:cowsay")
    #expect(pipxPkg.section == .python)

    let pipxURL = try #require(MainWindowPackageURLRequest(url: URL(string: "pkgmgrmgr://pipx/cowsay")!))
    #expect(pipxURL.manager == .pipx)
    #expect(pipxURL.name == "cowsay")
    #expect(pipxURL.identifier == "pipx:cowsay")
    #expect(pipxURL.section == .python)

    let goPkg = try #require(MainWindowPackageURLRequest(identifier: "go:github.com/rakyll/hey"))
    #expect(goPkg.manager == .goInstall)
    #expect(goPkg.name == "github.com/rakyll/hey")
    #expect(goPkg.identifier == "go:github.com/rakyll/hey")
    #expect(goPkg.section == .go)

    let goURL = try #require(MainWindowPackageURLRequest(url: URL(string: "pkgmgrmgr://go/github.com/rakyll/hey")!))
    #expect(goURL.manager == .goInstall)
    #expect(goURL.name == "github.com/rakyll/hey")
    #expect(goURL.identifier == "go:github.com/rakyll/hey")
    #expect(goURL.section == .go)

    let pkgxPkg = try #require(MainWindowPackageURLRequest(identifier: "pkgx:charm.sh/gum"))
    #expect(pkgxPkg.manager == .pkgx)
    #expect(pkgxPkg.name == "charm.sh/gum")
    #expect(pkgxPkg.identifier == "pkgx:charm.sh/gum")
    #expect(pkgxPkg.section == .pkgx)

    let pkgxURL = try #require(MainWindowPackageURLRequest(url: URL(string: "pkgmgrmgr://pkgx/charm.sh/gum")!))
    #expect(pkgxURL.manager == .pkgx)
    #expect(pkgxURL.name == "charm.sh/gum")
    #expect(pkgxURL.identifier == "pkgx:charm.sh/gum")
    #expect(pkgxURL.section == .pkgx)

    let python = try #require(MainWindowPackageURLRequest(identifier: "brew:python@3.13"))
    #expect(python.manager == .homebrew)
    #expect(python.name == "python@3.13")
    #expect(python.identifier == "brew:python@3.13")

    let skill = try #require(MainWindowPackageURLRequest(identifier: "skills:global:find-skills"))
    #expect(skill.manager == .skills)
    #expect(skill.name == "find-skills")
    #expect(skill.section == .skills)
    #expect(MainWindowPackageURLRequest(identifier: "skills:project:local-skill") == nil)
}

@Test func dashboardBlogIndexDecodesCategoriesAndIcons() throws {
    let data = """
    {
      "posts": [
        {
          "slug": "agent-pack",
          "title": "Agent Pack",
          "subtitle": "10 agent CLIs and assistants",
          "category": "pack",
          "systemImage": "sparkles",
          "publishedAt": "Jun 4, 2026",
          "url": "https://mxcl.dev/package-manager-manager/blog/agent-pack/"
        },
        {
          "slug": "introducing-package-manager-manager",
          "title": "Introducing Package Manager Manager",
          "subtitle": "See what every package manager installed",
          "category": "blog",
          "systemImage": "square.grid.2x2",
          "publishedAt": "Jul 9, 2026",
          "url": "https://mxcl.dev/package-manager-manager/blog/introducing-package-manager-manager/"
        }
      ]
    }
    """.data(using: .utf8)!

    let index = try JSONDecoder().decode(DashboardBlogIndex.self, from: data)

    #expect(index.posts.map(\.category) == [.pack, .blog])
    #expect(index.posts.map(\.systemImage) == ["sparkles", "square.grid.2x2"])
    #expect(index.posts[1].imageURL.absoluteString == "https://mxcl.dev/package-manager-manager/blog/introducing-package-manager-manager/hero.png")
}

@MainActor
@Test func packageInstallURLAsksForConfirmation() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let bat = ManagedPackage(manager: .homebrew, name: "bat", installedVersion: nil, latestVersion: "1", category: "developer-tools")
    let eslint = ManagedPackage(manager: .npm, name: "eslint", installedVersion: nil, latestVersion: "9", category: "developer-tools")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [bat, eslint],
        isRefreshing: false
    ))

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://install?package=brew%3Abat&package=npm%3Aeslint")!))
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(packageIDs: [bat.id, eslint.id], packageCount: 2))
    #expect(model.selectedPackage == bat)

    model.cancelPendingInstallPack()

    #expect(model.pendingInstallPackConfirmation == nil)
}

@MainActor
@Test func discoverPackageOpensInAppBeforeInstallConfirmation() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:bat",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools"
    )
    let discovered = DiscoverFeedPackage(
        id: package.identifier,
        displayName: package.displayName,
        agentSummary: "A better cat",
        manager: "homebrew",
        category: "developer-tools",
        homepage: nil,
        installURL: URL(string: "pkgmgrmgr://install?package=brew%3Abat")
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [package],
        isRefreshing: false
    ))

    #expect(model.openDiscoverPackage(discovered))
    #expect(model.selectedPackage == package)
    #expect(model.pendingInstallPackConfirmation == nil)
    #expect(model.discoverPackageIDToScrollIntoView == package.id)

    model.select(package)
    #expect(model.discoverPackageIDToScrollIntoView == nil)

    #expect(model.openDiscoverPackage(discovered, installing: true))
    #expect(model.selectedPackage == package)
    #expect(model.discoverPackageIDToScrollIntoView == package.id)
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(
        packageIDs: [package.id],
        packageCount: 1
    ))
}

@MainActor
@Test func discoverPackagesReflectInstalledInventoryState() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let installed = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:bat",
        installedVersion: "1",
        latestVersion: "1"
    )
    let discovered = DiscoverFeedPackage(
        id: installed.identifier,
        displayName: installed.displayName,
        agentSummary: "A better cat",
        manager: "homebrew",
        category: "developer-tools",
        homepage: nil,
        installURL: URL(string: "pkgmgrmgr://install?package=brew%3Abat")
    )
    let missing = DiscoverFeedPackage(
        id: "brew:ripgrep",
        displayName: "ripgrep",
        agentSummary: "Search tool",
        manager: "homebrew",
        category: "developer-tools",
        homepage: nil,
        installURL: URL(string: "pkgmgrmgr://install?package=brew%3Aripgrep")
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        catalogPackages: [],
        isRefreshing: false
    ))

    #expect(model.isDiscoverPackageInstalled(discovered))
    #expect(!model.isDiscoverPackageInstalled(missing))
}

@MainActor
@Test func discoverPackageScrollRequestSurvivesInventoryLoading() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: root),
        bundledCatalog: []
    )
    let package = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:bat",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools"
    )
    let discovered = DiscoverFeedPackage(
        id: package.identifier,
        displayName: package.displayName,
        agentSummary: "A better cat",
        manager: "homebrew",
        category: "developer-tools",
        homepage: nil,
        installURL: nil
    )

    #expect(!model.openDiscoverPackage(discovered))
    #expect(model.discoverPackageIDToScrollIntoView == nil)

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [package],
        isRefreshing: false
    ))

    #expect(model.selectedPackage == package)
    #expect(model.discoverPackageIDToScrollIntoView == package.id)
}

@Test func installedSectionSortsPackagesAlphabetically() {
    let packages = [
        package(.npm, "zeta"),
        package(.homebrew, "alpha"),
        package(.uv, "beta"),
    ]
    let index = PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.installed]?.map(\.displayName) == ["alpha", "beta", "zeta"])
}

@MainActor
@Test func packageSearchMatchesDisplayNameIdentifierAndSummary() async {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let packages = [
        ManagedPackage(manager: .uv, identifier: "uv:cpython:3.13", displayName: "uv Managed Python 3.13", installedVersion: "3.13.12", latestVersion: nil, summary: "runtime"),
        ManagedPackage(manager: .npm, identifier: "npm:@scope/tool", displayName: "@scope/tool", installedVersion: "1.0.0", latestVersion: nil, summary: "A scoped CLI"),
        ManagedPackage(manager: .homebrew, identifier: "brew:findutils", displayName: "findutils", installedVersion: "4.10.0", latestVersion: nil, executableNames: ["gfind"]),
    ]

    model.apply(
        inventory: PackageInventory(packages: packages),
        index: PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)
    )
    model.selectSection(.installed)

    model.searchText = "Managed Python"
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.identifier) == ["uv:cpython:3.13"])
    model.searchText = "npm:@scope"
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.identifier) == ["npm:@scope/tool"])
    model.searchText = "scoped"
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.identifier) == ["npm:@scope/tool"])
    model.searchText = "gfind"
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.identifier) == ["brew:findutils"])
}

@MainActor
@Test func packageSearchCombinesCatalogAndInstalledWithoutFilteringOtherSections() async {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let ripgrep = ManagedPackage(manager: .cargoInstall, name: "ripgrep", installedVersion: "1", latestVersion: "1", summary: "fast search")
    let git = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2", summary: "fast search")
    let ruff = ManagedPackage(manager: .uv, name: "ruff", installedVersion: "1", latestVersion: "1", summary: "lint")
    let newPackage = ManagedPackage(
        manager: .homebrew,
        name: "fd",
        installedVersion: nil,
        latestVersion: "1",
        summary: "fast search",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-01T00:00:00Z",
        pulseKind: "new"
    )
    let recommended = ManagedPackage(
        manager: .homebrew,
        name: "curl",
        installedVersion: nil,
        latestVersion: "1",
        summary: "transfer tool",
        category: "networking",
        lastUpdatedAt: "2026-06-01T00:00:00Z",
        pulseKind: "updated"
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [ripgrep, git, ruff]),
        catalogPackages: [newPackage, recommended],
        isRefreshing: false
    ))
    model.selectSection(.installed)
    model.searchText = "search"
    await model.waitForSearch()

    #expect(model.displayedPackages.map(\.displayName) == ["fd", "git", "ripgrep"])
    #expect(model.count(for: .search) == 3)
    #expect(model.count(for: .installed) == 3)
    #expect(model.count(for: .outdated) == 1)
    #expect(model.count(for: .rust) == 1)
    #expect(model.count(for: .homebrew) == 1)
    #expect(model.count(for: .python) == 1)
    #expect(model.count(for: .developerTools) == 1)
    #expect(model.count(for: .networking) == 1)
    #expect(model.count(for: .newUpdated) == 1)
}

@Test func languageSectionsGroupManagersAndSortPackagesAlphabetically() {
    let packages = [
        package(.npm, "zeta"),
        package(.npx, "acorn"),
        package(.uvx, "ruff"),
        package(.uv, "python"),
        package(.goInstall, "hey"),
        package(.pkgx, "gum"),
        package(.cargoInstall, "ripgrep"),
        package(.rustup, "rustup"),
        package(.homebrew, "git"),
        package(.irnbru, "git"),
        package(.skills, "example"),
        ManagedPackage(
            manager: .homebrew,
            identifier: "brew:cask:visual-studio-code",
            displayName: "visual-studio-code",
            installedVersion: "1.0.0",
            latestVersion: "1.0.0",
            appProvenance: .homebrew
        ),
        ManagedPackage(
            manager: .macApp,
            identifier: "mac-app:com.example.Fork",
            displayName: "Fork",
            installedVersion: "2.0.0",
            latestVersion: "2.1.0",
            bundleIdentifier: "com.example.Fork",
            appProvenance: .direct
        ),
        package(.npm, "alpha"),
        package(.npm, "beta"),
    ]
    let index = PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)

    #expect(MainWindowSection.managerSections.map(\.title) == ["Apps", "Go", "Homebrew", "IrnBru", "JavaScript", "pkgx", "Python", "Rust", "Skills"])
    #expect(index.packagesBySection[.rust]?.map(\.displayName) == ["ripgrep", "rustup"])
    #expect(index.packagesBySection[.homebrew]?.map(\.displayName) == ["git", "visual-studio-code"])
    #expect(index.packagesBySection[.irnbru]?.map(\.displayName) == ["git"])
    #expect(index.packagesBySection[.apps]?.map(\.displayName) == ["Fork", "visual-studio-code"])
    #expect(index.packagesBySection[.javascript]?.map(\.displayName) == ["acorn", "alpha", "beta", "zeta"])
    #expect(index.packagesBySection[.python]?.map(\.displayName) == ["python", "ruff"])
    #expect(index.packagesBySection[.go]?.map(\.displayName) == ["hey"])
    #expect(index.packagesBySection[.pkgx]?.map(\.displayName) == ["gum"])
    #expect(index.packagesBySection[.skills]?.map(\.displayName) == ["example"])
}

@Test func macAppMarksDistinguishInstallSources() {
    #expect(mainWindowMacAppMark(for: .appStore) == .asset("EcosystemAppStore"))
    #expect(mainWindowMacAppMark(for: .homebrew) == .paired(asset: "EcosystemHomebrew", system: "macwindow"))
    #expect(mainWindowMacAppMark(for: .direct) == .system("macwindow"))
}

@Test(arguments: [nil, "2.73.0"] as [String?])
func appsSectionPreservesCheckedVersionWhenCatalogIsStale(latest: String?) throws {
    let installed = ManagedPackage(
        manager: .macApp,
        identifier: "mac-app:com.DanPristupov.Fork",
        catalogIdentifier: "brew:cask:fork",
        displayName: "Fork",
        installedVersion: "2.72.0",
        latestVersion: latest,
        appProvenance: .direct,
        versionSource: .homebrewCask
    )
    let catalog = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:fork",
        displayName: "Fork",
        installedVersion: nil,
        latestVersion: "2.70.2"
    )
    let index = PackageIndex(packages: [installed], catalogPackages: [catalog], newUpdatedLastClickedAt: nil)
    let app = try #require(index.packagesBySection[.apps]?.first)
    #expect(app.latestVersion == latest)
    #expect(app.isOutdated == (index.packagesBySection[.outdated]?.contains(installed) == true))
}

@Test func uncheckedDirectAppDoesNotUseRawCaskVersionAsAnUpdate() throws {
    let installed = ManagedPackage(manager: .macApp, identifier: "mac-app:com.superlogical.rex",
        catalogIdentifier: "brew:cask:rex-app", installedVersion: "1.0.1", latestVersion: nil,
        bundleVersion: "2429", appProvenance: .direct)
    let catalog = ManagedPackage(manager: .homebrew, identifier: "brew:cask:rex-app",
        installedVersion: nil, latestVersion: "1.0.1,2429")
    let index = PackageIndex(packages: [installed], catalogPackages: [catalog], newUpdatedLastClickedAt: nil)
    let app = try #require(index.packagesBySection[.apps]?.first)
    #expect(!app.isOutdated)
    #expect(app.latestVersion == nil)
}

@Test func appsSectionMergesCatalogCasksWithAssociatedDirectApps() throws {
    let installed = ManagedPackage(
        manager: .macApp,
        identifier: "mac-app:org.videolan.vlc",
        catalogIdentifier: "brew:cask:vlc",
        displayName: "VLC",
        installedVersion: "3.0",
        latestVersion: "3.1",
        bundleIdentifier: "org.videolan.vlc",
        appProvenance: .direct
    )
    let catalog = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:vlc",
        displayName: "VLC media player",
        installedVersion: nil,
        latestVersion: "3.1",
        summary: "Multimedia player",
        category: "media"
    )
    let index = PackageIndex(packages: [installed], catalogPackages: [catalog], newUpdatedLastClickedAt: nil)
    #expect(index.packagesBySection[.apps]?.count == 1)
    let package = try #require(index.packagesBySection[.apps]?.first)

    #expect(package.identifier == installed.identifier)
    #expect(package.catalogIdentifier == catalog.identifier)
    #expect(package.manager == .macApp)
    #expect(package.displayName == "VLC media player")
    #expect(package.installedVersion == "3.0")
    #expect(package.latestVersion == "3.1")
    #expect(package.appProvenance == .direct)
    #expect(MainWindowPackageURLRequest(identifier: "brew:cask:vlc")?.matches(package) == true)
    #expect(mainWindowRegistryURLString(for: package) == "https://formulae.brew.sh/cask/vlc")
}

@Test func appsSectionExcludesCatalogAppsThatAreNotInstalled() {
    let catalog = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:adrafinil",
        displayName: "Adrafinil",
        installedVersion: nil,
        latestVersion: "1.5.3"
    )

    let index = PackageIndex(packages: [], catalogPackages: [catalog], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.apps] == [])
}

@Test func commandLineOnlyCasksAppearOnlyInHomebrew() {
    let codex = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:codex",
        displayName: "codex",
        installedVersion: "0.142.5",
        latestVersion: "0.142.5",
        binaryPath: "/opt/homebrew/bin/codex"
    )

    let index = PackageIndex(packages: [codex], catalogPackages: [], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.homebrew] == [codex])
    #expect(index.packagesBySection[.apps] == [])
}

@Test func outdatedSectionSortsMostOutdatedFirst() {
    let packages = [
        package(.npm, "patch", installedVersion: "1.0.0", latestVersion: "1.0.5"),
        package(.npm, "major", installedVersion: "1.0.0", latestVersion: "3.0.0"),
        package(.npm, "minor", installedVersion: "1.0.0", latestVersion: "1.10.0"),
    ]
    let index = PackageIndex(packages: packages, catalogPackages: [], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.outdated]?.map(\.displayName) == ["major", "minor", "patch"])
}

@Test func categorySectionsSortPackagesByNewestUpdateFirst() {
    let packages = [
        package(.homebrew, "old", category: "developer-tools", lastUpdatedAt: "2026-01-01T00:00:00Z"),
        package(.homebrew, "new", category: "developer-tools", lastUpdatedAt: "2026-06-01T00:00:00Z"),
        package(.homebrew, "middle", category: "developer-tools", lastUpdatedAt: "2026-03-01T00:00:00Z"),
    ]
    let index = PackageIndex(packages: [], catalogPackages: packages, newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.developerTools]?.map(\.displayName) == ["new", "middle", "old"])
}

@MainActor
@Test func categorySectionsAreDerivedFromCatalogCategoryValues() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let machineLearning = package(.homebrew, "ollama", installedVersion: nil, category: "machine-learning")
    let duplicateCategory = package(.npm, "transformers", installedVersion: nil, category: "machine-learning")
    let developerTool = package(.cargoInstall, "ripgrep", installedVersion: nil, category: "developer-tools")
    let uncategorized = package(.homebrew, "mystery", installedVersion: nil)

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [machineLearning, duplicateCategory, developerTool, uncategorized],
        isRefreshing: false
    ))

    #expect(model.visibleCategorySections == [.developerTools, .category("machine-learning")])
    #expect(MainWindowSection.category("machine-learning").title == "Machine Learning")
    #expect(MainWindowSection.category("machine-learning").systemImage == "square.grid.2x2")

    model.selectSection(.category("machine-learning"))

    #expect(Set(model.displayedPackages.map(\.id)) == Set([machineLearning.id, duplicateCategory.id]))
}

@MainActor
@Test func categoryListsCanFilterCLIsAndGUIsSeparately() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let cli = package(.homebrew, "git", installedVersion: nil, category: "developer-tools")
    let nonAppCask = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:font-hack",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools"
    )
    let gui = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:cask:visual-studio-code",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        appProvenance: .homebrew
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [cli, nonAppCask, gui],
        isRefreshing: false
    ))
    model.selectSection(.developerTools)

    #expect(Set(model.displayedPackages.map(\.id)) == Set([cli.id, nonAppCask.id, gui.id]))

    model.showsCategoryGUIs = false
    #expect(Set(model.displayedPackages.map(\.id)) == Set([cli.id, nonAppCask.id]))
    #expect(model.count(for: .developerTools) == 2)

    model.showsCategoryGUIs = true
    model.showsCategoryCLIs = false
    #expect(model.displayedPackages.map(\.id) == [gui.id])
    #expect(model.count(for: .developerTools) == 1)

    model.select(gui)
    model.showsCategoryGUIs = false
    #expect(model.displayedPackages.isEmpty)
    #expect(model.selectedPackage == nil)
}

@Test func categoryCatalogPackageVersionTextOmitsRedundantManager() {
    let package = ManagedPackage(
        manager: .npm,
        name: "sherif",
        installedVersion: nil,
        latestVersion: "1.13.0",
        category: "developer-tools"
    )

    #expect(mainWindowVersionText(package, section: .developerTools) == "")
}

@MainActor
@Test func categoryCatalogPackagesUseInstalledStateForActions() throws {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let installed = ManagedPackage(
        manager: .homebrew,
        name: "git",
        installedVersion: "2.50.0",
        latestVersion: "2.50.0",
        installLocation: "/opt/homebrew/Cellar/git/2.50.0"
    )
    let catalog = ManagedPackage(
        manager: .homebrew,
        name: "git",
        installedVersion: nil,
        latestVersion: "2.51.0",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-01T00:00:00Z"
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        catalogPackages: [catalog],
        isRefreshing: false
    ))
    model.selectSection(.developerTools)

    let displayed = try #require(model.displayedPackages.first)
    #expect(displayed.id == installed.id)
    #expect(displayed.installedVersion == "2.50.0")
    #expect(displayed.latestVersion == "2.51.0")
    #expect(!model.canInstall(displayed))
    #expect(PackageUninstaller.supports(displayed))
}

@MainActor
@Test func dashboardDataUsesLoadedSnapshot() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let generatedAt = Date(timeIntervalSince1970: 100)
    let outdated = package(.homebrew, "git", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let current = package(.npm, "eslint")
    let python = package(.uv, "ruff")
    let newPackage = ManagedPackage(
        manager: .homebrew,
        name: "mise",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-03T00:00:00Z",
        pulseKind: "new"
    )
    let recommended = ManagedPackage(
        manager: .homebrew,
        name: "ripgrep",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-02T00:00:00Z",
        pulseKind: "updated"
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(generatedAt: generatedAt, packages: [outdated, current, python]),
        catalogPackages: [recommended, newPackage],
        isRefreshing: false
    ))

    #expect(!model.dashboardIsLoadingData)
    #expect(model.dashboardInstalledCount == 3)
    #expect(model.dashboardOutdatedCount == 1)
    #expect(model.dashboardActiveEcosystemCount == 3)
    #expect(model.dashboardInstalledThisWeekText == nil)
    #expect(model.dashboardLastUpdatedText?.hasPrefix("Last updated: ") == true)
    #expect(model.dashboardWhatsNewPackages.map(\.displayName) == ["mise"])
    #expect(model.dashboardRecommendedPackages.map(\.displayName) == ["ripgrep"])
}

@MainActor
@Test func dashboardWaitsForMissingManagersButNotBackgroundFreshness() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = package(.npm, "eslint")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [package]),
        isRefreshing: true,
        loadingManagers: [.homebrew]
    ))

    #expect(model.dashboardIsLoadingData)
    #expect(model.isLoadingCount(for: .homebrew))
    #expect(!model.isLoadingCount(for: .javascript))

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [package]),
        isRefreshing: true,
        loadingManagers: []
    ))

    #expect(model.isReloading)
    #expect(!model.dashboardIsLoadingData)
    #expect(!model.isLoadingCount(for: .homebrew))
}

@MainActor
@Test func javascriptSectionIncludesBunInPackageManagersAndShowsLoading() {
    #expect(MainWindowSection.javascript.packageManagers.contains(.bun))
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        isRefreshing: true,
        loadingManagers: [.bun]
    ))
    #expect(model.isLoadingCount(for: .javascript))
}

@MainActor
@Test func pythonSectionIncludesPipxInPackageManagersAndShowsLoading() {
    #expect(MainWindowSection.python.packageManagers.contains(.pipx))
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        isRefreshing: true,
        loadingManagers: [.pipx]
    ))
    #expect(model.isLoadingCount(for: .python))
}

@MainActor
@Test func uninstalledPipxPackageSynthesizesCandidateAndInstallsViaURLAndDiscover() throws {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [],
        isRefreshing: false
    ))

    let discovered = DiscoverFeedPackage(
        id: "pipx:cowsay",
        displayName: "cowsay",
        agentSummary: "Python application installed with pipx",
        manager: "pipx",
        category: "developer-tools",
        homepage: nil,
        installURL: URL(string: "pkgmgrmgr://install?package=pipx%3Acowsay")
    )

    #expect(model.openDiscoverPackage(discovered, installing: true))
    #expect(model.selectedPackage?.manager == .pipx)
    #expect(model.selectedPackage?.identifier == "pipx:cowsay")
    let expectedID = try #require(model.selectedPackage?.id)
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(
        packageIDs: [expectedID],
        packageCount: 1
    ))
    model.cancelPendingInstallPack()

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://install?package=pipx%3Acowsay")!))
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(
        packageIDs: [expectedID],
        packageCount: 1
    ))

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://pipx/cowsay")!))
    #expect(model.selectedPackage?.identifier == "pipx:cowsay")
}

@MainActor
@Test func discoverFeedPackageOpensDirectlyAndSynthesizesGoPackage() throws {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.apply(
        inventory: PackageInventory(packages: []),
        index: PackageIndex(packages: [], catalogPackages: [], newUpdatedLastClickedAt: nil)
    )

    let discovered = DiscoverFeedPackage(
        id: "go:github.com/rakyll/hey",
        displayName: "hey",
        agentSummary: "github.com/rakyll/hey",
        manager: "go",
        category: "developer-tools",
        homepage: nil,
        installURL: URL(string: "pkgmgrmgr://install?package=go%3Agithub.com%2Frakyll%2Fhey")
    )

    #expect(model.openDiscoverPackage(discovered, installing: true))
    #expect(model.selectedPackage?.manager == .goInstall)
    #expect(model.selectedPackage?.identifier == "go:github.com/rakyll/hey")
    let expectedID = try #require(model.selectedPackage?.id)
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(
        packageIDs: [expectedID],
        packageCount: 1
    ))
    model.cancelPendingInstallPack()

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://install?package=go%3Agithub.com%2Frakyll%2Fhey")!))
    #expect(model.pendingInstallPackConfirmation == MainWindowInstallPackConfirmation(
        packageIDs: [expectedID],
        packageCount: 1
    ))

    #expect(model.openPackageURL(URL(string: "pkgmgrmgr://go/github.com/rakyll/hey")!))
    #expect(model.selectedPackage?.identifier == "go:github.com/rakyll/hey")
}

@MainActor
@Test func dashboardInstalledThisWeekCountsOnlyCurrentInstalledPackages() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let week = Calendar.current.dateInterval(of: .weekOfYear, for: Date())!
    let thisWeek = week.start.addingTimeInterval(60)
    let beforeThisWeek = week.start.addingTimeInterval(-60)
    let fresh = package(.homebrew, "fresh")
    let old = package(.npm, "old")
    let removed = package(.uv, "removed")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [fresh, old]),
        installedPackageFirstSeenAtByID: [
            fresh.id: thisWeek,
            old.id: beforeThisWeek,
            removed.id: thisWeek,
        ]
    ))

    #expect(model.dashboardInstalledThisWeekText == "+1 this week")
}

@MainActor
@Test func dashboardInstalledThisWeekHidesZeroWithBaselineHistory() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let installed = package(.homebrew, "git")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [installed]),
        installedPackageFirstSeenAtByID: [installed.id: Date(timeIntervalSince1970: 0)]
    ))

    #expect(model.dashboardInstalledThisWeekText == nil)
}

@MainActor
@Test func dashboardPackageOpensItsCategoryAndSelectsPackage() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(
        manager: .homebrew,
        name: "diskwatch",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-03T00:00:00Z",
        pulseKind: "new"
    )

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [package],
        isRefreshing: false
    ))

    model.openDashboardPackage(package)

    #expect(model.selectedSection == .developerTools)
    #expect(model.selectedPackage == package)
    #expect(model.displayedPackages == [package])
    #expect(model.discoverPackageIDToScrollIntoView == nil)

    model.consumeDiscoverPackageScrollRequest()

    #expect(model.discoverPackageIDToScrollIntoView == nil)
}

@MainActor
@Test func dashboardDataIsLoadingSafeWithoutInventory() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: root)
    )

    #expect(model.dashboardIsLoadingData)
    #expect(model.dashboardInstalledCount == nil)
    #expect(model.dashboardOutdatedCount == nil)
    #expect(model.dashboardActiveEcosystemCount == nil)
    #expect(model.dashboardInstalledThisWeekText == nil)
    #expect(model.dashboardLastUpdatedText == nil)
}

@MainActor
@Test func dashboardUsesPersistedCatalogBeforeInventoryLoads() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let newPackage = ManagedPackage(
        manager: .homebrew,
        name: "mise",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-03T00:00:00Z",
        pulseKind: "new"
    )
    let recommended = ManagedPackage(
        manager: .homebrew,
        name: "ripgrep",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        lastUpdatedAt: "2026-06-02T00:00:00Z",
        pulseKind: "updated"
    )
    let store = PackageHostStore(directory: root)
    try store.save(PackageHostSnapshot(
        catalogPackages: [recommended, newPackage],
        isRefreshing: true,
        loadingManagers: Set(PackageManagerKind.allCases)
    ))

    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: store,
        usesPackageHostNotifications: false
    )

    await model.waitForHostSync()

    #expect(model.dashboardIsLoadingData)
    #expect(!model.dashboardCatalogIsLoading)
    #expect(model.dashboardWhatsNewPackages == [newPackage])
    #expect(model.dashboardRecommendedPackages == [recommended])
    #expect(model.visibleCategorySections.contains(.developerTools))
}

@MainActor
@Test func dashboardUsesBundledCatalogBeforeHostSnapshotExists() async {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = ManagedPackage(
        manager: .homebrew,
        name: "ripgrep",
        installedVersion: nil,
        latestVersion: "1",
        category: "developer-tools",
        pulseKind: "updated"
    )

    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: root),
        bundledCatalog: [package],
        usesPackageHostNotifications: false
    )

    await model.waitForHostSync()

    #expect(model.dashboardIsLoadingData)
    #expect(!model.dashboardCatalogIsLoading)
    #expect(model.dashboardRecommendedPackages == [package])
    #expect(model.visibleCategorySections.contains(.developerTools))
}

@Test func newUpdatedSectionOnlyShowsNewPackages() {
    let newPackage = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:git",
        displayName: "git",
        installedVersion: nil,
        latestVersion: "2.50.0",
        summary: "Distributed revision control",
        category: "developer-tools",
        homepage: "https://git-scm.com/",
        repo: "https://github.com/git/git",
        lastUpdatedAt: "2026-06-01T00:00:00Z",
        pulseKind: "new"
    )
    let updatedPackage = ManagedPackage(
        manager: .homebrew,
        identifier: "brew:curl",
        displayName: "curl",
        installedVersion: nil,
        latestVersion: "8.0.0",
        summary: nil,
        category: "networking",
        homepage: nil,
        repo: nil,
        lastUpdatedAt: "2026-06-02T00:00:00Z",
        pulseKind: "updated"
    )
    let index = PackageIndex(packages: [], catalogPackages: [newPackage, updatedPackage], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.newUpdated] == [newPackage])
}


@Test func packageLinksUseHomepageRepoDocsOrderAndSkipInvalidURLs() {
    let links = mainWindowLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "git",
        installedVersion: nil,
        latestVersion: nil,
        homepage: "https://git-scm.com/",
        docs: "https://git-scm.com/docs",
        repo: "https://github.com/git/git"
    ))

    #expect(links.map(\.tab) == [.homepage, .repo, .docs, .registry])
    #expect(links.map(\.url.absoluteString) == ["https://git-scm.com/", "https://github.com/git/git", "https://git-scm.com/docs", "https://formulae.brew.sh/formula/git"])
}

@Test func advisoryAppLinksExposeTheirUpdateDestination() {
    let links = mainWindowLinks(for: ManagedPackage(
        manager: .macApp,
        identifier: "mac-app:com.example.Fork",
        displayName: "Fork",
        installedVersion: "1.0.0",
        latestVersion: "2.0.0",
        bundleIdentifier: "com.example.Fork",
        appProvenance: .direct,
        advisoryURL: "https://example.com/download"
    ))

    #expect(links.map(\.tab) == [.update])
    #expect(links.first?.url.absoluteString == "https://example.com/download")
}

@Test func packageLinksFallBackToRepoThenDocsWhenHomepageIsMissing() {
    let links = mainWindowLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        docs: "https://example.com/docs",
        repo: "https://example.com/repo"
    ))

    #expect(links.first?.tab == .repo)
}

@Test func packageLinksPreferRepoAndDocsOverDuplicateHomepage() {
    let repoLinks = mainWindowLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        homepage: "https://example.com/repo",
        docs: "https://example.com/docs",
        repo: "https://example.com/repo"
    ))
    let docsLinks = mainWindowLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        homepage: "https://example.com/docs",
        docs: "https://example.com/docs",
        repo: "https://example.com/repo"
    ))

    #expect(repoLinks.map(\.tab) == [.repo, .docs, .registry])
    #expect(docsLinks.map(\.tab) == [.repo, .docs, .registry])
}

@Test func packageLinksSkipInvalidURLs() {
    let links = mainWindowLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        homepage: "not a url",
        docs: "https://example.com/docs",
        repo: "https://example.com/repo"
    ))

    #expect(links.map(\.tab) == [.repo, .docs, .registry])
}

@Test func packageRegistryLinksUseKnownPackageRegistryPages() {
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .homebrew, identifier: "brew:git", installedVersion: nil, latestVersion: nil)) == "https://formulae.brew.sh/formula/git")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .homebrew, identifier: "brew:cask:visual-studio-code", installedVersion: nil, latestVersion: nil)) == "https://formulae.brew.sh/cask/visual-studio-code")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .npm, identifier: "npm:@scope/tool", installedVersion: nil, latestVersion: nil)) == "https://www.npmjs.com/package/@scope/tool")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .bun, identifier: "bun:@scope/tool", installedVersion: nil, latestVersion: nil)) == "https://www.npmjs.com/package/@scope/tool")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .cargoInstall, identifier: "cargo:ripgrep", installedVersion: nil, latestVersion: nil)) == "https://crates.io/crates/ripgrep")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .goInstall, identifier: "go:github.com/rakyll/hey", installedVersion: nil, latestVersion: nil)) == "https://pkg.go.dev/github.com/rakyll/hey")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .pkgx, identifier: "pkgx:charm.sh/gum", installedVersion: nil, latestVersion: nil)) == "https://pkgx.dev/pkgs/charm.sh/gum/")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .pipx, identifier: "pipx:cowsay", installedVersion: nil, latestVersion: nil)) == "https://pypi.org/project/cowsay/")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .pipx, identifier: "pipx:cowsay-x", catalogIdentifier: "pipx:cowsay", installedVersion: nil, latestVersion: nil)) == "https://pypi.org/project/cowsay/")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .uv, identifier: "uv:tool:ruff", installedVersion: nil, latestVersion: nil)) == "https://pypi.org/project/ruff/")
    #expect(mainWindowRegistryURLString(for: ManagedPackage(manager: .uv, identifier: "uv:cpython:3.13", installedVersion: nil, latestVersion: nil)) == nil)
}

@Test func selectedBrowserLinkUsesFirstLinkWhenNoTabIsSelected() {
    let links = mainWindowBrowserLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        docs: "https://example.com/docs",
        repo: "https://example.com/repo"
    ))

    #expect(mainWindowSelectedBrowserLink(in: links, selectedTab: nil)?.tab == .repo)
}

@Test func outdatedBrowserLinksShowChangelogAfterExternalURLs() {
    let links = mainWindowBrowserLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: "1.0.0",
        latestVersion: "2.0.0",
        homepage: "https://example.com",
        docs: "https://example.com/docs",
        repo: "https://github.com/foo/bar"
    ))

    #expect(links.map(\.title) == ["Home", "Repo", "Docs", "Registry", "Changelog"])
    #expect(mainWindowSelectedBrowserLink(in: links, selectedTab: nil)?.title == "Changelog")
    #expect(mainWindowSelectedBrowserLink(in: links, selectedTab: .releases)?.title == "Changelog")
}

@Test func selectedBrowserLinkFallsBackToFirstAvailableLink() {
    let links = mainWindowBrowserLinks(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: nil,
        latestVersion: nil,
        repo: "https://example.com/repo"
    ))

    #expect(mainWindowSelectedBrowserLink(in: links, selectedTab: .docs)?.tab == .repo)
}

@Test func browserDisplayURLDropsSchemeAndTrailingSlash() {
    #expect(mainWindowBrowserDisplayURL(URL(string: "https://example.com/docs/")!) == "example.com/docs")
    #expect(mainWindowBrowserDisplayURL(URL(string: "http://example.com")!) == "example.com")
}

@Test func packageLocationsUseInstallAndBinaryPaths() {
    let package = ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: "1.0.0",
        latestVersion: nil,
        installLocation: "/opt/homebrew/Cellar/pkg/1.0.0",
        binaryPath: "/opt/homebrew/bin/pkg"
    )

    #expect(mainWindowPackageLocations(for: package) == [
        MainWindowPackageLocation(label: "Install Root", path: "/opt/homebrew/Cellar/pkg/1.0.0"),
        MainWindowPackageLocation(label: "Binary", path: "/opt/homebrew/bin/pkg"),
    ])
}

@Test func executablePathUsesKnownBinaryDirectory() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    let tool = bin.appendingPathComponent("pkg-tool")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: tool.path, contents: Data())
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    let package = ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: "1.0.0",
        latestVersion: nil,
        binaryPath: bin.appendingPathComponent("pkg").path
    )

    #expect(mainWindowExecutablePath(named: "pkg-tool", for: package, findExecutable: { _ in nil }) == tool.path)
    #expect(mainWindowExecutablePath(named: "../pkg-tool", for: package, findExecutable: { _ in nil }) == nil)
}

@Test func configurationLocationsShowOnlyMacOSAndUnixPaths() throws {
    let dossier = try JSONDecoder().decode(PackageDossierPage.self, from: Data("""
    {
      "data": {
        "configFileLocations": {
          "macos": "$XDG_CONFIG_HOME/tool/config",
          "unix": ["~/.toolrc", "$HOME/.toolrc", "/etc/toolrc", ".envrc"],
          "linux": "/etc/linux-only",
          "windows": "C:\\\\Users\\\\user\\\\toolrc"
        },
        "credentialsFileLocations": {
          "macos": "~/Library/Application Support/Tool/credentials",
          "unix": ["~/.toolrc", "~/.tool-credentials"],
          "linux": "/etc/linux-secret"
        }
      }
    }
    """.utf8))

    let locations = mainWindowConfigurationLocations(for: dossier) {
        $0.replacingOccurrences(of: "$XDG_CONFIG_HOME", with: "/Users/me/.config")
            .replacingOccurrences(of: "$HOME", with: "/Users/me")
            .replacingOccurrences(of: "~", with: "/Users/me")
    }

    #expect(locations == [
        MainWindowConfigurationLocation(path: "/Users/me/.config/tool/config"),
        MainWindowConfigurationLocation(path: "/Users/me/.toolrc"),
        MainWindowConfigurationLocation(path: "/etc/toolrc"),
        MainWindowConfigurationLocation(path: "/Users/me/Library/Application Support/Tool/credentials"),
        MainWindowConfigurationLocation(path: "/Users/me/.tool-credentials"),
    ])
}

@Test func configurationPathVariablesSkipUnsetSimpleReferences() {
    let environment = ["HOME": "/Users/me"]

    #expect(mainWindowReferencesUnsetEnvironmentVariable("$XDG_CONFIG_HOME/direnv/direnv.toml", environment: environment))
    #expect(mainWindowReferencesUnsetEnvironmentVariable("${XDG_CONFIG_HOME}/direnv/direnv.toml", environment: environment))
    #expect(!mainWindowReferencesUnsetEnvironmentVariable("$HOME/.config/direnv/direnv.toml", environment: environment))
    #expect(!mainWindowReferencesUnsetEnvironmentVariable("${XDG_CONFIG_HOME:-$HOME/.config}/direnv/direnv.toml", environment: environment))
}

@Test func categoryTitleHumanizesPackageCategories() {
    #expect(mainWindowCategoryTitle("ai") == "AI")
    #expect(mainWindowCategoryTitle("developer-tools") == "Developer Tools")
    #expect(mainWindowCategoryTitle("custom-category") == "Custom Category")
    #expect(mainWindowCategoryTitle(nil) == nil)
}

@Test func prepareEditableFileCreatesMissingConfigFile() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("direnv/direnv.toml").path

    #expect(try mainWindowPrepareEditableFile(at: path) == path)
    #expect(FileManager.default.fileExists(atPath: path))
}

@Test func shellPathResolutionKeepsTildeFallbackWhenSimpleVariableIsUnset() {
    let home = NSHomeDirectory()

    #expect(mainWindowResolveShellPaths([
        "$PMM_UNSET_CONFIG_HOME_DO_NOT_SET/direnv/direnv.toml",
        "~/.config/direnv/direnv.toml",
    ]) == ["\(home)/.config/direnv/direnv.toml"])
}

@Test func shellPathResolutionUsesTheResolvedCommandEnvironment() {
    #expect(mainWindowResolveShellPaths(
        ["$CARGO_INSTALL_ROOT/config.toml"],
        environment: [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin",
            "CARGO_INSTALL_ROOT": "/tmp/pmm-cargo-root",
        ]
    ) == ["/tmp/pmm-cargo-root/config.toml"])
}

@Test func outdatedGitHubPackageLoadsLatestReleaseNotes() {
    let url = mainWindowReleaseNotesURL(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: "1.0.0",
        latestVersion: "2.0.0",
        homepage: "https://example.com",
        docs: "https://github.com/foo/bar/tree/main/docs"
    ))

    #expect(url?.absoluteString == "https://github.com/foo/bar/releases/latest")
}

@Test func currentGitHubPackageDoesNotLoadReleaseNotes() {
    let url = mainWindowReleaseNotesURL(for: ManagedPackage(
        manager: .homebrew,
        name: "pkg",
        installedVersion: "2.0.0",
        latestVersion: "2.0.0",
        repo: "https://github.com/foo/bar"
    ))

    #expect(url == nil)
}

private func package(
    _ manager: PackageManagerKind,
    _ name: String,
    installedVersion: String? = "1.0.0",
    latestVersion: String? = "1.0.0",
    category: String? = nil,
    lastUpdatedAt: String? = nil
) -> ManagedPackage {
    ManagedPackage(
        manager: manager,
        name: name,
        installedVersion: installedVersion,
        latestVersion: latestVersion,
        category: category,
        lastUpdatedAt: lastUpdatedAt
    )
}

@MainActor
@Test func remoteHostsPersistRejectDuplicatesAndRemoveCleanly() throws {
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let response = RemoteControlResponse(inventory: PackageInventory(packages: []))
    let runner = MainWindowRemoteRunner(response: response)
    let model = MainWindowModel(
        userDefaults: defaults,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    #expect(!model.hasMultipleHosts)
    #expect(!model.showsHostManagement)

    let host = try model.saveRemoteHost(name: "Build Mac", destination: "builder")
    #expect(model.hasMultipleHosts)
    #expect(MainWindowModel.sidebarHostName(
        localHostName: "maliwan",
        fallback: "customer.example.isp.invalid"
    ) == "Maliwan")
    #expect(MainWindowModel.droppingLocalSuffix("workstation.local") == "workstation")
    model.showHostManagement()
    #expect(model.showsHostManagement)
    #expect(throws: RemoteHostConfigurationError.duplicateDestination) {
        try model.saveRemoteHost(name: nil, destination: "builder")
    }
    let restored = MainWindowModel(
        userDefaults: defaults,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    #expect(restored.remoteHosts == [host])

    model.selectRemoteHost(host.id, section: .installed)
    model.removeRemoteHost(host.id)
    #expect(model.remoteHosts.isEmpty)
    #expect(!model.hasMultipleHosts)
    #expect(!model.isRemoteSelection)
    #expect(model.selectedSection == .home)
}

@MainActor
@Test func remoteSelectionFiltersInventoryAndGatesLocalInstall() async throws {
    let outdated = package(.npm, "eslint", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let current = package(.homebrew, "wget")
    let response = RemoteControlResponse(inventory: PackageInventory(packages: [outdated, current]))
    let runner = MainWindowRemoteRunner(response: response)
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    let host = try model.saveRemoteHost(name: "Server", destination: "server")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }

    model.selectRemoteHost(host.id, section: .outdated)
    #expect(model.sidebarSelection == .remote(hostID: host.id, section: .outdated))
    #expect(model.displayedPackages.map(\.identifier) == [outdated.identifier])
    #expect(model.count(for: .installed, on: host.id) == 2)
    #expect(model.count(for: .outdated, on: host.id) == 1)
    #expect(model.showsUpdateAllOutdatedPackages)
    #expect(!model.canInstall(outdated))
    #expect(!model.showsLocalFilesystemActions)

    model.searchText = "no-package-matches-this-unique-search-query"
    await model.waitForSearch()
    #expect(model.displayedPackages.isEmpty)
    #expect(model.count(for: .outdated, on: host.id) == 1)
    #expect(model.activeSidebarSection == .search)

    model.searchText = ""
    await model.waitForSearch()
    model.select(outdated)
    model.updateAllOutdatedPackages()
    await waitForRemoteModel { runner.invocationCount == 2 }
    #expect(runner.lastArguments?.last?.contains("'remote' 'update-all'") == true)
}

@MainActor
@Test(arguments: [false, true])
func linuxUpdateAllIncludesOutdatedNPMPackages(systemOutdated: Bool) async throws {
    let npm = package(.npm, "npm", installedVersion: "10", latestVersion: "11")
    let bash = package(.dnf, "bash", installedVersion: "1", latestVersion: systemOutdated ? "2" : "1")
    let runner = MainWindowRemoteRunner(response: RemoteControlResponse(
        inventory: PackageInventory(packages: [bash, npm]), systemPackageManager: .dnf, canManageSystemPackages: true
    ))
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
                                remoteClient: RemoteSSHClient(runner: runner), usesPackageHostNotifications: false)
    let host = try model.saveRemoteHost(name: "Atlas", destination: "atlas")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }
    model.selectRemoteHost(host.id, section: .outdated)

    #expect(model.canUpdateAllOutdatedPackages)
    model.updateAllOutdatedPackages()
    await waitForRemoteModel { !model.isRunningAction(on: host.id) }
    let commands = runner.arguments.dropFirst().compactMap(\.last)
    #expect(commands.count == (systemOutdated ? 2 : 1))
    #expect(commands.contains { $0.contains("'--id' '\(npm.id)'") })
    #expect(commands.contains { $0.contains("'--id' '\(bash.id)'") } == systemOutdated)
}

@MainActor
@Test func remoteDNFPackagesAreReadOnlyWithoutPasswordlessSudo() async throws {
    let package = package(.dnf, "bash", installedVersion: "1", latestVersion: "2")
    let runner = MainWindowRemoteRunner(response: RemoteControlResponse(
        inventory: PackageInventory(packages: [package]),
        hostDescription: "Amazon Linux 2023 (aarch64)",
        systemPackageManager: .dnf,
        canManageSystemPackages: false
    ))
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    let host = try model.saveRemoteHost(name: "Atlas", destination: "atlas")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }
    model.selectRemoteHost(host.id, section: .outdated)

    #expect(model.remoteHostStates[host.id]?.hostDescription == "Amazon Linux 2023 (aarch64)")
    #expect(!model.canUpdateAllOutdatedPackages)
    #expect(!model.canUpdate(package))
    #expect(!model.canUninstall(package))
    #expect(model.isReadOnlySystemPackage(package))
}

@MainActor
@Test(arguments: [1, 2]) func remoteSelectionUpdatesOnlySelectedPackages(count: Int) async throws {
    let eslint = package(.npm, "eslint", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let prettier = package(.npm, "prettier", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let runner = MainWindowRemoteRunner(response: RemoteControlResponse(inventory: PackageInventory(packages: [eslint, prettier])))
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    let host = try model.saveRemoteHost(name: "Server", destination: "server")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }

    model.selectRemoteHost(host.id, section: .outdated)
    model.selectPackages(Set([eslint.id, prettier.id].prefix(count)))
    model.updateSelectedOutdatedPackages()

    await waitForRemoteModel { runner.invocationCount == 1 + count }
    if count == 1 {
        #expect(runner.lastArguments?.last?.contains("eslint") == true)
    }
    #expect(runner.lastArguments?.last?.contains("'remote' 'update'") == true)
    #expect(runner.lastArguments?.last?.contains("'remote' 'update-all'") == false)
}

@MainActor
@Test func remoteUninstallRequiresConfirmationAndNamesHost() async throws {
    let installed = package(.npm, "eslint")
    let response = RemoteControlResponse(inventory: PackageInventory(packages: [installed]))
    let runner = MainWindowRemoteRunner(response: response)
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    let host = try model.saveRemoteHost(name: "Server", destination: "server")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }
    model.selectRemoteHost(host.id, section: .installed)

    model.uninstall(installed)
    #expect(model.pendingRemoteUninstall == RemoteUninstallConfirmation(host: host, package: installed))
    #expect(runner.invocationCount == 1)

    model.confirmRemoteUninstall()
    await waitForRemoteModel { runner.invocationCount == 2 }
    #expect(model.pendingRemoteUninstall == nil)
    #expect(runner.lastArguments?.last?.contains("'remote' 'uninstall'") == true)
    #expect(model.packageActionCommand?.contains("Server") == false)
    #expect(model.packageActionCommand?.contains("server") == true)
}

@MainActor
@Test func remoteActionOutputIsCappedAndFinallyFlushed() async throws {
    let outdated = package(.npm, "eslint", installedVersion: "1.0.0", latestVersion: "2.0.0")
    let response = RemoteControlResponse(inventory: PackageInventory(packages: [outdated]))
    let runner = MainWindowRemoteRunner(
        response: response,
        progressChunks: ["prefix", String(repeating: "x", count: 100_001)]
    )
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        remoteClient: RemoteSSHClient(runner: runner),
        usesPackageHostNotifications: false
    )
    let host = try model.saveRemoteHost(name: "Server", destination: "server")
    await waitForRemoteModel { model.remoteHostStates[host.id]?.inventory != nil }
    model.selectRemoteHost(host.id, section: .outdated)

    model.update(outdated)
    await waitForRemoteModel { !model.isRunningAction(on: host.id) && runner.invocationCount == 2 }

    #expect(model.packageActionOutput.count == 100_000)
    #expect(model.packageActionOutput == String(repeating: "x", count: 100_000))
}

@MainActor
@Test func helperInstallStateComesFromTheHostNotTheClick() {
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        usesPackageHostNotifications: false
    )
    let crate = ManagedPackage(manager: .cargoInstall, name: "just", installedVersion: "1", latestVersion: nil)
    let idle = PackageHostSnapshot(inventory: PackageInventory(packages: [crate]))
    let helperID = CargoHelper.binstall.promptKey
    model.apply(snapshot: idle)

    // The host refuses a request that arrives while it is busy, so clicking must not claim an
    // install that may never start.
    model.installHelper(helperID)
    #expect(!model.isInstallingHelper)

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [crate]),
        runningAction: PackageHostRunningAction(kind: .install, packageID: helperID, displayName: "cargo-binstall")
    ))
    #expect(model.isInstallingHelper)

    model.apply(snapshot: idle)
    #expect(!model.isInstallingHelper)
}

@MainActor
@Test func anOrdinaryPackageInstallIsNotAHelperInstall() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let package = ManagedPackage(manager: .homebrew, name: "curl", installedVersion: nil, latestVersion: "8")

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        runningAction: PackageHostRunningAction(kind: .install, packageID: package.id, displayName: "curl")
    ))

    #expect(model.installingPackageName == "curl")
    #expect(!model.isInstallingHelper)
}

@MainActor
@Test func helperInstallIsOfferedOnlyWhenTheHostWouldAcceptIt() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let crate = ManagedPackage(manager: .cargoInstall, name: "just", installedVersion: "1", latestVersion: nil)

    // The host rejects while it is refreshing or running an action, so the button goes with it
    // rather than offering a click that lands nowhere.
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate]), isRefreshing: true))
    #expect(!model.canInstallHelper)

    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [crate]),
        runningAction: PackageHostRunningAction(kind: .update, packageID: crate.id, displayName: "just")
    ))
    #expect(!model.canInstallHelper)

    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate])))
    #expect(model.canInstallHelper)
}

@MainActor
@Test func setupCardSlotReportsDetectionSeparatelyFromHavingNothingToOffer() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let crate = ManagedPackage(manager: .cargoInstall, name: "just", installedVersion: "1", latestVersion: nil)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate])))
    model.selectedSection = .rust

    // Detection shells out, so before it lands the slot has to say "still looking" rather than
    // render identically to "nothing to offer".
    #expect(model.isDetectingSetupOffer(for: .rust))
    // Only in the section the offer would appear in.
    #expect(!model.isDetectingSetupOffer(for: .homebrew))

    // A user with no Rust packages is never going to be offered a cargo helper.
    let other = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    other.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: [ManagedPackage(manager: .homebrew, name: "curl", installedVersion: "8", latestVersion: nil)])
    ))
    other.selectedSection = .rust
    #expect(!other.isDetectingSetupOffer(for: .rust))
}

@MainActor
@Test func outdatedCargoPackagesShowSetupOfferAndDetection() async {
    let store = temporaryPreferencesStore()
    defer { store.remove() }
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        usesPackageHostNotifications: false,
        preferencesStore: store.store,
        detectCargoSetup: { preferences in
            CargoSetupState(status: CargoToolchainStatus(cargo: "/c", binstall: nil, installUpdate: nil), preferences: preferences)
        }
    )
    let crate = package(.cargoInstall, "cargo-llvm-cov", installedVersion: "0.9.0", latestVersion: "0.9.1")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate])))
    model.selectedSection = .outdated
    #expect(model.isDetectingSetupOffer(for: .outdated))
    #expect(!model.isDetectingSetupOffer(for: .rust))

    model.refreshSetupOffers()
    await waitForModel { model.setupOffer != nil }
    #expect(model.setupOffer(for: .outdated)?.id == CargoHelper.binstall.promptKey)
    #expect(!model.isDetectingSetupOffer(for: .outdated))

    let currentCrate = package(.cargoInstall, "cargo-llvm-cov", installedVersion: "0.9.1", latestVersion: "0.9.1")
    let outdatedBrew = package(.homebrew, "curl", installedVersion: "1", latestVersion: "2")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [currentCrate, outdatedBrew])))
    #expect(model.setupOffer(for: .outdated) == nil)
    model.selectedSection = .rust
    #expect(model.setupOffer(for: .rust)?.id == CargoHelper.binstall.promptKey)

    model.selectedSection = .installed
    #expect(model.setupOffer(for: .installed) == nil)
}

@MainActor
@Test func dismissingTwoHelpersInARowPersistsBoth() throws {
    // The offer advances the moment the first is dismissed, so the second dismissal follows almost
    // immediately. Both have to survive, whatever order their writes land in.
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("pmm-prefs-model-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = PackagePreferencesStore(url: url)
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        preferencesStore: store
    )

    model.dismissHelper(CargoHelper.binstall.promptKey)
    model.dismissHelper(CargoHelper.installUpdate.promptKey)
    store.flush()

    let loaded = store.load()
    #expect(loaded.hasDismissed(CargoHelper.binstall.promptKey))
    #expect(loaded.hasDismissed(CargoHelper.installUpdate.promptKey))
}

@MainActor
@Test func aStaleDetectionCannotOverwriteANewerOne() async {
    // Detection is kicked on every section change, so two can be in flight at once. The slow one
    // finishing last must not put back the tool status from before the fast one — that is how a
    // just-installed helper gets re-offered.
    let detector = CargoSetupDetectorStub()
    // A store of its own: the default one is the real user file, which `dismissHelper` writes to
    // and detection reads back, so a shared store makes these assertions depend on this machine.
    let store = temporaryPreferencesStore()
    defer { store.remove() }
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        preferencesStore: store.store,
        detectCargoSetup: detector.detect
    )
    let crate = ManagedPackage(manager: .cargoInstall, name: "just", installedVersion: "1", latestVersion: nil)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate])))

    // Run one: slow, and reports the world as it was before binstall was installed.
    detector.next = CargoToolchainStatus(cargo: "/c", binstall: nil, installUpdate: nil)
    detector.blocks = true
    model.refreshSetupOffers()
    // Wait until run one is actually parked inside the detector before changing anything, or run
    // two's settings could be the ones it reads and the two runs become indistinguishable.
    await waitForModel { detector.entries == 1 }

    // Run two: fast, and sees binstall present.
    detector.blocks = false
    detector.next = CargoToolchainStatus(cargo: "/c", binstall: "/b", installUpdate: nil)
    model.refreshSetupOffers()
    await waitForModel { detector.completions == 1 }
    await waitForModel { model.setupOffer != nil }
    // Only now does the stale run finish. Waiting for it to return is not enough — what has to be
    // given every chance to happen is the continuation that would apply its result.
    detector.release()
    await waitForModel { detector.completions == 2 }
    for _ in 0..<2_000 { await Task.yield() }

    #expect(model.setupOffer?.id == CargoHelper.installUpdate.promptKey)
}

@MainActor
@Test func aDismissalSurvivesADetectionThatWasAlreadyInFlight() async {
    // The dismissal exists only in memory until its write lands; a detection that read preferences
    // before it must not bring the card back.
    let detector = CargoSetupDetectorStub()
    detector.next = CargoToolchainStatus(cargo: "/c", binstall: nil, installUpdate: nil)
    detector.blocks = true
    let store = temporaryPreferencesStore()
    defer { store.remove() }
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        preferencesStore: store.store,
        detectCargoSetup: detector.detect
    )
    let crate = ManagedPackage(manager: .cargoInstall, name: "just", installedVersion: "1", latestVersion: nil)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [crate])))

    model.refreshSetupOffers()
    await waitForModel { detector.entries == 1 }
    model.dismissHelper(CargoHelper.binstall.promptKey)
    // The in-flight read now returns, carrying preferences from before the dismissal.
    detector.release()
    await waitForModel { model.setupOffer != nil }

    #expect(model.setupOffer?.id == CargoHelper.installUpdate.promptKey)
}

@MainActor
@Test func aHostThatForgetsItsInventoryDoesNotStrandTheInstallingCard() {
    // A snapshot with no inventory resets the action fields. Missing the helper here would leave
    // the card spinning and its button permanently refused, with no way back but a relaunch.
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        runningAction: PackageHostRunningAction(
            kind: .install,
            packageID: CargoHelper.binstall.promptKey,
            displayName: "cargo-binstall"
        )
    ))
    #expect(model.isInstallingHelper)

    model.apply(snapshot: PackageHostSnapshot())

    #expect(!model.isInstallingHelper)
}

/// A preferences store in a temporary file.
///
/// `PackagePreferencesStore()` defaults to the real user file, so a test that dismisses anything
/// without one of these writes into the running app's state and then reads its own writes back.
private func temporaryPreferencesStore() -> (store: PackagePreferencesStore, remove: () -> Void) {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("pmm-prefs-\(UUID().uuidString).json")
    return (PackagePreferencesStore(url: url), { try? FileManager.default.removeItem(at: url) })
}

/// Stands in for the real toolchain probe so a test can decide when detection finishes.
private final class CargoSetupDetectorStub: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var status = CargoToolchainStatus(cargo: nil, binstall: nil, installUpdate: nil)
    private var shouldBlock = false
    private var entered = 0
    private var finished = 0

    /// How many detections have been entered. A test waits on this before changing the stub's
    /// settings, so a detection cannot pick up the settings meant for the next one.
    var entries: Int { lock.withLock { entered } }
    /// How many have returned, so a test can wait for the slow one rather than guess at timing.
    var completions: Int { lock.withLock { finished } }

    var next: CargoToolchainStatus {
        get { lock.withLock { status } }
        set { lock.withLock { status = newValue } }
    }

    var blocks: Bool {
        get { lock.withLock { shouldBlock } }
        set { lock.withLock { shouldBlock = newValue } }
    }

    func release() { gate.signal() }

    var detect: @Sendable (PackagePreferences) -> CargoSetupState {
        { [self] preferences in
            let (blocking, value) = lock.withLock {
                entered += 1
                return (shouldBlock, status)
            }
            if blocking { gate.wait() }
            lock.withLock { finished += 1 }
            return CargoSetupState(status: value, preferences: preferences)
        }
    }
}

@MainActor
private func waitForModel(_ predicate: @MainActor () -> Bool) async {
    for _ in 0..<10_000 {
        if predicate() { return }
        await Task.yield()
    }
    Issue.record("Timed out waiting for model state")
}

@MainActor
private func waitForRemoteModel(_ predicate: @MainActor () -> Bool) async {
    // A yield count can expire before a background inventory task gets scheduled.
    let deadline = ContinuousClock.now + .seconds(5)
    while !predicate() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for remote model state")
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

private final class MainWindowRemoteRunner: CommandRunning, @unchecked Sendable {
    private let response: RemoteControlResponse
    private let progressChunks: [String]
    private let lock = NSLock()
    private var invocations = [[String]]()

    init(response: RemoteControlResponse, progressChunks: [String] = ["remote progress\n"]) {
        self.response = response
        self.progressChunks = progressChunks
    }

    var invocationCount: Int { lock.withLock { invocations.count } }
    var arguments: [[String]] { lock.withLock { invocations } }
    var lastArguments: [String]? { lock.withLock { invocations.last } }

    func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
        try result(arguments)
    }

    func run(
        _ executable: String,
        _ arguments: [String],
        options: CommandRunOptions,
        onOutput: (@Sendable (String) -> Void)?
    ) throws -> CommandResult {
        for chunk in progressChunks { onOutput?(chunk) }
        return try result(arguments)
    }

    private func result(_ arguments: [String]) throws -> CommandResult {
        lock.withLock { invocations.append(arguments) }
        return CommandResult(
            stdout: String(decoding: try JSONEncoder().encode(response), as: UTF8.self),
            stderr: "",
            status: 0
        )
    }
}

private func nativeTestPackage(receipted: Bool = true, provenance: MacAppProvenance = .direct) -> ManagedPackage {
    let receipt = NativeCaskInstallation(token: "example", version: "1.0", appPath: "/Applications/Example.app",
        bundleIdentifier: "com.example.native", teamIdentifier: "TEAM", shortVersion: "1.0", bundleVersion: "1")
    return ManagedPackage(manager: .macApp, identifier: "mac-app:com.example.native", catalogIdentifier: "brew:cask:example",
        installedVersion: "1.0", latestVersion: "2.0", installLocation: receipt.appPath, bundleIdentifier: receipt.bundleIdentifier,
        appProvenance: provenance, nativeCaskInstallation: receipted ? receipt : nil)
}

@MainActor
@Test func nativeModelDefaultsOffKeepsInventoryAndPreservesHomebrewActions() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-model-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let preferences = PackagePreferencesStore(url: url)
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false,
        preferencesStore: preferences, nativeRecipeLoader: { _ in throw NativeCaskError("Unsupported recipe") })
    let native = nativeTestPackage()
    let brew = ManagedPackage(manager: .homebrew, identifier: "brew:cask:another", installedVersion: "1", latestVersion: "2")
    let catalog = ManagedPackage(manager: .homebrew, identifier: "brew:cask:new-app", installedVersion: nil, latestVersion: "2")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [native, brew]), catalogPackages: [catalog], homebrewAvailable: false))
    await model.reloadNativePreferences()
    #expect(!model.canUpdate(native))
    #expect(!model.canUninstall(native))
    #expect(!model.canInstall(catalog))
    #expect(model.canUpdate(brew))
    #expect(model.canUninstall(brew))
    #expect(model.packages.contains(native))
    try await preferences.setNativeCaskManagementEnabled(true)
    await model.reloadNativePreferences()
    #expect(model.canUpdate(native))
    #expect(model.canUninstall(native))
    #expect(model.canInstall(catalog))
    #expect(model.isLoadingNativeRecipe(catalog))
    await model.loadNativeCaskRecipe(for: catalog)
    #expect(!model.isLoadingNativeRecipe(catalog))
    #expect(!model.canInstall(catalog))
    #expect(model.nativeCaskMessage(catalog) == "Unsupported recipe")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [native, brew]), catalogPackages: [catalog], homebrewAvailable: true))
    #expect(model.canInstall(catalog)) // Homebrew remains the fallback for unsupported recipes.
    let merged = PackageIndex(packages: [native], catalogPackages: [ManagedPackage(manager: .homebrew, identifier: "brew:cask:example", installedVersion: nil, latestVersion: "99")], newUpdatedLastClickedAt: nil)
    #expect(merged.packagesBySection[.apps]?.first?.nativeCaskInstallation == native.nativeCaskInstallation)
    #expect(merged.packagesBySection[.apps]?.first?.latestVersion == "2.0")
}

@MainActor
@Test(arguments: [false, true]) func nativeRemoteUpdateAllHonorsBothMacSettings(receipted: Bool) async throws {
    let native = nativeTestPackage(receipted: receipted)
    let npm = package(.npm, "eslint", installedVersion: "1", latestVersion: "2")
    for remoteEnabled: Bool? in [nil, false, true] {
        let response = RemoteControlResponse(inventory: PackageInventory(packages: [native, npm]), nativeCaskManagementEnabled: remoteEnabled)
        let runner = MainWindowRemoteRunner(response: response)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-remote-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let preferences = PackagePreferencesStore(url: url)
        let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
            remoteClient: RemoteSSHClient(runner: runner), usesPackageHostNotifications: false, preferencesStore: preferences)
        let host = try model.saveRemoteHost(name: "Remote", destination: "example-host")
        await waitForModel { model.remoteHostStates[host.id]?.inventory != nil }
        model.selectRemoteHost(host.id, section: .outdated)
        await model.reloadNativePreferences()
        #expect(!model.canUpdate(native))
        model.updateAllOutdatedPackages()
        await waitForModel { !model.isRunningAction(on: host.id) && runner.invocationCount == 2 }
        #expect(runner.lastArguments?.joined(separator: " ").contains("update-all") == false)
        #expect(runner.lastArguments?.joined(separator: " ").contains("eslint") == true)
        try await preferences.setNativeCaskManagementEnabled(true)
        await model.reloadNativePreferences()
        #expect(model.canUpdate(native) == (remoteEnabled == true))
        #expect(model.canUninstall(native) == (remoteEnabled == true))
    }
}

@MainActor
@Test func recognizedAppsNeedOnlyTheSettingToBeManaged() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("automatic-native-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let preferences = PackagePreferencesStore(url: url)
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false,
        preferencesStore: preferences, nativeRecipeLoader: { _ in throw NativeCaskError("Unsupported recipe") })
    let direct = nativeTestPackage(receipted: false)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [direct]), homebrewAvailable: false))
    await model.reloadNativePreferences()
    #expect(!model.canUpdate(direct))
    #expect(!model.canUninstall(direct))
    try await preferences.setNativeCaskManagementEnabled(true)
    await model.reloadNativePreferences()
    #expect(model.canUpdate(direct))
    #expect(model.canUninstall(direct))
    for provenance: MacAppProvenance in [.appStore, .setapp, .homebrew, .unknown] {
        let excluded = nativeTestPackage(receipted: false, provenance: provenance)
        #expect(!model.canUpdate(excluded))
        #expect(!model.canUninstall(excluded))
    }
    await model.loadNativeCaskRecipe(for: direct)
    #expect(!model.canUpdate(direct))
    #expect(!model.canUninstall(direct))
}

@MainActor
@Test func unsupportedNativeRecipeKeepsActionsVisibleAfterLoading() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-actions-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let preferences = PackagePreferencesStore(url: url)
    try await preferences.setNativeCaskManagementEnabled(true)
    // Spotify's API recipe explicitly omits a download checksum.
    let recipe = Data(#"{"token":"spotify","tap":"homebrew/cask","version":"1.2.99.317","url":"https://download.scdn.co/Spotify.dmg","sha256":"no_check","artifacts":[{"app":["Spotify.app"]}]}"#.utf8)
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false,
        preferencesStore: preferences, nativeRecipeLoader: { token in try NativeCaskRecipe.decode(recipe, token: token) })
    let spotify = ManagedPackage(manager: .macApp, identifier: "mac-app:com.spotify.client", catalogIdentifier: "brew:cask:spotify",
        installedVersion: "1.2.94.583", latestVersion: "1.2.99.317", installLocation: "/Applications/Spotify.app",
        bundleIdentifier: "com.spotify.client", appProvenance: .direct)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [spotify]), homebrewAvailable: false))
    await model.reloadNativePreferences()
    #expect(model.isLoadingNativeRecipe(spotify))
    #expect(model.showsUpdateAction(spotify))
    #expect(model.showsUninstallAction(spotify))
    await model.loadNativeCaskRecipe(for: spotify)
    #expect(!model.isLoadingNativeRecipe(spotify))
    #expect(model.showsUpdateAction(spotify))
    #expect(model.showsUninstallAction(spotify))
    #expect(!model.canUpdate(spotify))
    #expect(!model.canUninstall(spotify))
    #expect(model.nativeCaskMessage(spotify)?.contains("checksum") == true)
}

@MainActor
@Test func sparkleDownloadOffersUpdateWithoutNativeCaskSetting() {
    let package = ManagedPackage(manager: .macApp, identifier: "mac-app:dev.thanhtran.macgit", displayName: "Commit+",
        installedVersion: "1.0.9", latestVersion: "1.1.0", installLocation: "/Applications/Commit+.app",
        bundleIdentifier: "dev.thanhtran.macgit", appProvenance: .direct, versionSource: .sparkle,
        updateDownloadURL: "https://example.com/Commit+-1.1.0-arm64.zip")
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [package])))
    model.selectSection(.outdated)
    #expect(model.showsUpdateAction(package))
    #expect(model.canUpdate(package))
    #expect(!model.isLoadingNativeRecipe(package))
    #expect(model.canUpdateAllOutdatedPackages)
}

@Test func sparkleGitHubDownloadSuppliesRepositoryAndBrowserLinks() throws {
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:dev.thanhtran.macgit",
        installedVersion: "1.0.9", latestVersion: "1.1.0", appProvenance: .direct, versionSource: .sparkle,
        advisoryURL: "https://github.com/Commit-Plus/macgit/releases/download/v1.1.0/Commit+-1.1.0-arm64.zip")
    #expect(app.repo == "https://github.com/Commit-Plus/macgit")
    #expect(app.sourceTitle == "Sparkle App")
    #expect(mainWindowBrowserLinks(for: app).contains { $0.tab == .repo && $0.url.absoluteString == app.repo })
    #expect(try JSONDecoder().decode(ManagedPackage.self, from: JSONEncoder().encode(app)).repo == app.repo)
}

@Test func appSourceLabelsAndExplicitRepositoriesArePreserved() {
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:example", installedVersion: "1", latestVersion: "2",
        repo: "https://example.com/project", appProvenance: .appStore,
        updateDownloadURL: "https://github.com/owner/repo/releases/download/v2/app.zip")
    #expect(app.repo == "https://example.com/project")
    #expect(app.sourceTitle == "Mac App Store")
    let unknown = ManagedPackage(manager: .macApp, identifier: "mac-app:other", installedVersion: "1", latestVersion: "2",
        appProvenance: .direct, advisoryURL: "https://downloads.example.com/app.zip")
    #expect(unknown.repo == nil)
    #expect(unknown.sourceTitle == "Direct Download")
}

@Test func packageListHidesSourcesForAppsAndHomebrew() {
    let app = ManagedPackage(manager: .macApp, name: "Claude", installedVersion: "1", latestVersion: "2",
        summary: "Anthropic's official Claude AI desktop app", bundleIdentifier: "com.example.claude", appProvenance: .direct)
    let npm = ManagedPackage(manager: .npm, name: "npm", installedVersion: "1", latestVersion: "2",
        summary: "a package manager for JavaScript")
    let brew = ManagedPackage(manager: .homebrew, name: "ripgrep", installedVersion: "1", latestVersion: "2",
        summary: "Searches files quickly")
    #expect(mainWindowPackageSubtitle(app, showsManager: true) == app.summary)
    #expect(mainWindowPackageSubtitle(brew, showsManager: true) == brew.summary)
    #expect(mainWindowPackageSubtitle(npm, showsManager: true) == "npm · a package manager for JavaScript")
}

@Test func packageListFallsBackToBundleIDThenSource() {
    for summary: String? in [nil, "  \n"] {
        let app = ManagedPackage(manager: .macApp, name: "Standard Music", installedVersion: "1", latestVersion: "2",
            summary: summary, bundleIdentifier: "com.example.music")
        #expect(mainWindowPackageSubtitle(app, showsManager: true) == "com.example.music")
        #expect(mainWindowPackageSubtitle(app, showsManager: false) == "com.example.music")
    }
    let brew = ManagedPackage(manager: .homebrew, name: "curl", installedVersion: "1", latestVersion: "2")
    #expect(mainWindowPackageSubtitle(brew, showsManager: true) == brew.sourceTitle)
}

@MainActor
@Test(arguments: [false, true])
func appStoreUpdateFallsBackWhenMasIsMissing(available: Bool) {
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:com.example.mas-test", installedVersion: "1", latestVersion: "2",
        appProvenance: .appStore, advisoryURL: "https://apps.apple.com/us/app/example/id123456")
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [app]), masAvailable: available))
    model.selectSection(.outdated)
    #expect(model.showsAppStoreFallback(app) == !available)
    #expect(model.canUpdate(app) == available)
    #expect(model.canUpdateAllOutdatedPackages == available)
}

@MainActor
@Test func bulkUpdateFailureAppearsOnceAfterAllPackagesFinish() {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false)
    let inventory = PackageInventory(packages: [])
    for name in ["ChatGPT", "another-package"] {
        model.apply(snapshot: PackageHostSnapshot(inventory: inventory,
            runningAction: PackageHostRunningAction(kind: .update, packageID: name, displayName: name)))
        #expect(model.updateAllFailureMessage == nil)
    }
    let error = "ChatGPT: Quit ChatGPT, then try Update again."
    let finished = PackageHostSnapshot(inventory: inventory, errorMessage: error, updateAllFailureMessage: error)
    model.apply(snapshot: finished)
    #expect(model.updatingPackageName == nil)
    #expect(model.updateAllFailureMessage == error)
    model.dismissPackageAction()
    #expect(model.updateAllFailureMessage == nil)
    model.apply(snapshot: finished)
    #expect(model.updateAllFailureMessage == nil)
    #expect(model.packageActionError == nil)
}

@MainActor
@Test func longUpdateFailuresKeepTheDialogWithinTheScreen() {
    let view = NSHostingView(rootView: PackageCommandProgressView(
        command: nil,
        output: "",
        error: String(repeating: "Package update failed: extensive command output.\n", count: 2_000),
        failureTitle: "Some updates failed",
        dismiss: {}
    ))

    #expect(view.fittingSize.height < 500)
    #expect(view.fittingSize.width < 800)
}

@MainActor
@Test func updateAllLeavesCloseChecksToEachPackage() {
    let app = ManagedPackage(manager: .macApp, identifier: "mac-app:test", installedVersion: "1", latestVersion: "2",
        installLocation: "/Applications/Test.app", bundleIdentifier: "test", appProvenance: .direct,
        versionSource: .sparkle, updateDownloadURL: "https://example.com/Test.zip")
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, usesPackageHostNotifications: false)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [app])))
    model.selectSection(.outdated)
    #expect(model.canUpdateAllOutdatedPackages)
    model.updateAllOutdatedPackages()
    #expect(!model.isCheckingAppsBeforeUpdate)
    #expect(model.appsToCloseMessage == nil)
}

@MainActor
@Test func categorySortOrderAppliesToFilteredResultsAndPreservesSelection() async {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let alpha = ManagedPackage(manager: .homebrew, name: "alpha", installedVersion: nil, latestVersion: "1",
                               category: "games", lastUpdatedAt: "2026-09-01")
    let zulu = ManagedPackage(manager: .homebrew, name: "zulu", installedVersion: nil, latestVersion: "1",
                              category: "games", lastUpdatedAt: "2026-09-24")
    model.apply(snapshot: PackageHostSnapshot(
        inventory: PackageInventory(packages: []),
        catalogPackages: [alpha, zulu],
        isRefreshing: false
    ))
    model.selectedSection = .category("games")
    model.select(zulu)
    #expect(model.displayedPackages.map(\.id) == [zulu.id, alpha.id])
    model.categorySortOrder = .nameAscending
    #expect(model.displayedPackages.map(\.id) == [alpha.id, zulu.id])
    #expect(model.selectedPackage?.id == zulu.id)
    model.categorySortOrder = .nameDescending
    #expect(model.displayedPackages.map(\.id) == [zulu.id, alpha.id])
    model.searchText = "alpha"
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.id) == [alpha.id])
    model.searchText = ""
    await model.waitForSearch()
    model.categorySortOrder = .recentlyUpdated
    #expect(model.displayedPackages.map(\.id) == [zulu.id, alpha.id])
    #expect(mainWindowVersionText(alpha, section: .category("games")) == "")
}

@MainActor
@Test func searchSidebarSelectionFollowsTextAndRestoresPreviousSection() async {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    model.selectSection(.python)
    #expect(!model.hasSearchText)
    model.searchText = "python"
    await model.waitForSearch()
    #expect(model.hasSearchText)
    #expect(model.activeSidebarSection == .search)
    #expect(!model.showsDashboard)
    model.searchText = "pip"
    await model.waitForSearch()
    model.searchText = ""
    await model.waitForSearch()
    #expect(!model.hasSearchText)
    #expect(model.activeSidebarSection == .python)

    model.searchText = " "
    await model.waitForSearch()
    #expect(model.hasSearchText)
    #expect(model.displayedPackages.isEmpty)
    model.selectSection(.installed)
    model.searchText = ""
    await model.waitForSearch()
    #expect(model.activeSidebarSection == .installed)
}

@Test func searchIndexMergesInstalledCatalogEntriesAndIncludesUncategorizedPackages() {
    let installed = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: nil)
    let catalog = ManagedPackage(manager: .homebrew, name: "git", installedVersion: nil, latestVersion: "2", summary: "Version control")
    let uncategorized = ManagedPackage(manager: .homebrew, name: "fd", installedVersion: nil, latestVersion: "1")
    let index = PackageIndex(packages: [installed], catalogPackages: [catalog, uncategorized], newUpdatedLastClickedAt: nil)

    #expect(index.packagesBySection[.search]?.map(\.displayName) == ["fd", "git"])
    #expect(index.packagesBySection[.search]?.last?.installedVersion == "1")
    #expect(index.packagesBySection[.search]?.last?.summary == "Version control")
}

@MainActor
@Test func searchRanksExactNamesBeforeSubstringMatchesAndKeepsInstalledState() async {
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let installed = ManagedPackage(manager: .homebrew, name: "unar", catalogIdentifier: "brew:unar", installedVersion: "1.10.8_8", latestVersion: nil)
    let catalog = [
        ManagedPackage(manager: .homebrew, name: "unar", catalogIdentifier: "brew:unar", installedVersion: nil, latestVersion: "1.10.8"),
        ManagedPackage(manager: .homebrew, name: "lunar", installedVersion: nil, latestVersion: "6"),
        ManagedPackage(manager: .homebrew, name: "unarchiver", installedVersion: nil, latestVersion: "4"),
    ]
    model.apply(
        inventory: PackageInventory(packages: [installed]),
        index: PackageIndex(packages: [installed], catalogPackages: catalog, newUpdatedLastClickedAt: nil)
    )

    model.searchText = "  UNAR  "
    await model.waitForSearch()
    #expect(model.displayedPackages.map(\.displayName) == ["unar", "lunar", "unarchiver"])
    #expect(model.displayedPackages.first?.installedVersion == "1.10.8_8")
    #expect(model.displayedPackages.dropFirst().allSatisfy { $0.installedVersion == nil })

    model.searchText = "brew:unar"
    await model.waitForSearch()
    #expect(model.displayedPackages.first?.identifier == installed.identifier)

    model.searchText = "unar"
    await model.waitForSearch()
    model.selectSection(.installed)
    #expect(model.displayedPackages.map(\.displayName) == ["unar"])
}
