import AppKit
import WebKit
import Foundation
import PMMCore
import Testing
@testable import PMMApp

@MainActor
private func browserFixture(_ packages: [ManagedPackage]) -> MainWindowModel {
    let model = MainWindowModel(
        userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
        store: PackageHostStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        bundledCatalog: [], usesPackageHostNotifications: false
    )
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: packages)))
    return model
}

@MainActor
@Test func nativeTableSynchronizesSelectionAndPreservesItAcrossMetadataChanges() {
    let first = ManagedPackage(manager: .homebrew, name: "alpha", installedVersion: "1", latestVersion: "2")
    let second = ManagedPackage(manager: .homebrew, name: "beta", installedVersion: "1", latestVersion: "2")
    let model = browserFixture([first, second])
    model.selectSection(.outdated)
    let controller = PackageListController(model: model)
    _ = controller.view
    #expect(controller.table.numberOfRows == 2)
    #expect(controller.table.allowsMultipleSelection)
    controller.table.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
    #expect(model.selectedPackageIDs == [first.id, second.id])
    #expect(model.hasMultipleSelectedPackages)

    let added = ManagedPackage(manager: .homebrew, name: "gamma", installedVersion: "1", latestVersion: "3")
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [first, second, added])))
    controller.refresh()
    #expect(controller.table.numberOfRows == 3)
    #expect(controller.table.selectedRowIndexes.count == 2)
    #expect(model.selectedPackageIDs == [first.id, second.id])

    model.selectSection(.installed)
    controller.refresh()
    #expect(!controller.table.allowsMultipleSelection)
    #expect(controller.table.selectedRowIndexes.isEmpty)
}

@MainActor
@Test func nativeTableFollowsDeepLinkSelectionAndHandlesRemovedRows() {
    let package = ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")
    let model = browserFixture([package])
    model.selectSection(.installed)
    let controller = PackageListController(model: model)
    _ = controller.view
    model.select(package)
    controller.refresh()
    #expect(controller.table.selectedRow == 0)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [])))
    controller.refresh()
    #expect(controller.table.numberOfRows == 0)
    #expect(controller.table.selectedRow == -1)
    #expect(model.selectedPackage == nil)
}

@MainActor
@Test func searchPublishesOnlyTheNewestRequestAndPreservesExactMatchRanking() async {
    let packages = ["git", "git-lfs", "ripgrep"].map {
        ManagedPackage(manager: .homebrew, name: $0, installedVersion: "1", latestVersion: "1")
    }
    let model = browserFixture(packages)
    model.searchText = "ripgrep"
    model.searchText = "git"
    #expect(model.searchIsLoading)
    await model.waitForSearch()
    #expect(!model.searchIsLoading)
    #expect(model.displayedPackages.map(\.displayName) == ["git", "git-lfs"])
    model.searchText = "ripgrep"
    model.searchText = ""
    await model.waitForSearch()
    #expect(model.activeSidebarSection == .home)
    #expect(!model.searchIsLoading)
}

@MainActor
@Test func explicitInventoryCannotBeOverwrittenByAnOlderPendingDiskLoad() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageHostStore(directory: directory)
    let old = ManagedPackage(manager: .homebrew, name: "old", installedVersion: "1", latestVersion: "1")
    let fresh = ManagedPackage(manager: .homebrew, name: "fresh", installedVersion: "1", latestVersion: "1")
    try store.save(PackageHostSnapshot(inventory: PackageInventory(packages: [old])))
    let model = MainWindowModel(userDefaults: UserDefaults(suiteName: UUID().uuidString)!, store: store,
                                bundledCatalog: [], usesPackageHostNotifications: false)
    model.apply(snapshot: PackageHostSnapshot(inventory: PackageInventory(packages: [fresh])))
    await model.waitForHostSync()
    #expect(model.packages == [fresh])
}

@MainActor
@Test func nativeSidebarRestoresSelectionAfterSearch() async {
    let model = browserFixture([])
    model.selectSection(.installed)
    let controller = SidebarController(model: model)
    _ = controller.view
    let installedRow = controller.outline.selectedRow
    #expect(installedRow >= 0)
    controller.search.stringValue = "git"
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    await model.waitForSearch()
    controller.refresh()
    #expect(model.activeSidebarSection == .search)
    #expect(controller.outline.selectedRow == 0)
    controller.search.stringValue = ""
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    controller.refresh()
    #expect(model.activeSidebarSection == .installed)
    #expect(controller.outline.selectedRow == installedRow)
}

@MainActor
@Test func nativeTableKeepsExistingCellsForUnrelatedStateChanges() {
    let model = browserFixture([ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "1")])
    model.selectSection(.installed)
    let controller = PackageListController(model: model)
    _ = controller.view
    let cell = controller.table.view(atColumn: 0, row: 0, makeIfNecessary: true)
    model.selectedLinkTab = .repo
    controller.refresh()
    #expect(cell != nil)
    #expect(controller.table.view(atColumn: 0, row: 0, makeIfNecessary: false) === cell)
}

@MainActor
@Test func outdatedRowHidesInstalledVersionBeforeTruncatingName() throws {
    let package = ManagedPackage(manager: .homebrew, name: "uv Managed Python 3.11",
                                 installedVersion: "3.11.10", latestVersion: "3.11.18")
    let model = browserFixture([package])
    model.selectSection(.outdated)
    let controller = PackageListController(model: model)
    _ = controller.view
    let cell = try #require(controller.tableView(controller.table, viewFor: controller.table.tableColumns.first, row: 0) as? NSTableCellView)
    let name = try #require(cell.textField)
    let heading = try #require(name.superview as? NSStackView)
    let version = try #require(heading.arrangedSubviews.last as? NSTextField)

    for (width, expectedVersion) in [(400, "3.11.10 → 3.11.18"), (252, "→ 3.11.18"), (400, "3.11.10 → 3.11.18")] {
        cell.setFrameSize(NSSize(width: width, height: 70))
        cell.layoutSubtreeIfNeeded()
        #expect(version.stringValue == expectedVersion)
        #expect(name.frame.width >= name.intrinsicContentSize.width)
    }
}

@MainActor
@Test func outdatedWindowUsesNativeToolbarAndScrollsUnderItsTitle() async throws {
    let model = browserFixture((0..<24).map {
        ManagedPackage(manager: .homebrew, name: "package-\($0)", installedVersion: "1", latestVersion: "2")
    })
    model.selectSection(.outdated)
    model.select(try #require(model.displayedPackages.first))
    let controller = MainWindowController(model: model, usesNativeBrowser: true)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 1200, height: 700))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    window.layoutIfNeeded()
    window.displayIfNeeded()
    #expect(window.title == "Outdated")
    #expect(window.toolbarStyle == .unified)
    let item = try #require(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "update-packages" })
    let selected = try #require(window.toolbar?.items.first { $0.title == "Update Selected" })
    #expect(selected.isEnabled)
    #expect(item.isEnabled)
    #expect(item.title == "Update All")
    #expect(item.view == nil)

    func descendant<T: NSView>(in view: NSView, matching predicate: (T) -> Bool) -> T? {
        if let match = view as? T, predicate(match) { return match }
        for child in view.subviews {
            if let match = descendant(in: child, matching: predicate) { return match }
        }
        return nil
    }
    let table = try #require(descendant(in: controller.view) { (table: NSTableView) in
        table.accessibilityIdentifier() == "package-list"
    })
    let search = try #require(descendant(in: controller.view) { (_: NSSearchField) in true })
    #expect(search.controlSize == .large)
    let outline = try #require(descendant(in: controller.view) { (_: NSOutlineView) in true })
    #expect(outline.convert(outline.rect(ofRow: 0), to: nil).maxY <= search.convert(search.bounds, to: nil).minY)
    controller.focusSearch(nil)
    #expect(search.currentEditor() != nil)
    let web = try #require(descendant(in: controller.view) { (_: WKWebView) in true })
    #expect(web.convert(web.bounds, to: nil).maxY == controller.view.convert(controller.view.bounds, to: nil).maxY)
    let separator = try #require(window.toolbar?.items.compactMap { $0 as? NSTrackingSeparatorToolbarItem }.first { $0.dividerIndex == 1 })
    #expect(table.isDescendant(of: separator.splitView.arrangedSubviews[1]))
    let scroll = try #require(table.enclosingScrollView)
    #expect(scroll.convert(scroll.bounds, to: nil).maxY > window.contentLayoutRect.maxY)
    #expect(table.convert(table.rect(ofRow: 0), to: nil).maxY <= window.contentLayoutRect.maxY + 1)
    #expect(window.titlebarAppearsTransparent)
    let dossier = try #require(descendant(in: separator.splitView.arrangedSubviews[2]) { (view: NSScrollView) in
        !view.isDescendant(of: web)
    })
    let document = try #require(dossier.documentView)
    let windowTop = controller.view.convert(controller.view.bounds, to: nil).maxY
    #expect(document.convert(document.bounds, to: nil).maxY == windowTop)
    let background = try #require(web.underPageBackgroundColor?.usingColorSpace(.sRGB))
    #expect(background.brightnessComponent < 0.5)

    let split = try #require(controller.children.first as? NSSplitViewController)
    let edge = try #require(split.splitViewItems[1].topAlignedAccessoryViewControllers.first)
    #expect(edge.view.bounds.height > 0)
    #expect(edge.view.convert(edge.view.bounds, to: nil).maxX <= dossier.convert(dossier.bounds, to: nil).minX)
    if #available(macOS 26.1, *) {
        #expect(edge.preferredScrollEdgeEffectStyle == .hard)
    }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
    #expect(window.titlebarAppearsTransparent)
    #expect(document.convert(document.bounds, to: nil).maxY == windowTop)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
    #expect(window.titlebarAppearsTransparent)
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
    let buttonFrames = buttons.map { $0.convert($0.bounds, to: nil) }
    model.selectSection(.home)
    await Task.yield()
    window.layoutIfNeeded()
    #expect(window.toolbar?.items.isEmpty == true)
    #expect(buttons.map { $0.convert($0.bounds, to: nil) } == buttonFrames)
    let feed = try #require(descendant(in: controller.view) { (collection: NSCollectionView) in
        collection.accessibilityIdentifier() == "discover-feed"
    })
    let clip = try #require(feed.enclosingScrollView?.contentView)
    var aboveHeading = clip.bounds
    aboveHeading.origin.y = -100
    #expect(clip.constrainBoundsRect(aboveHeading).minY == 0)
    #expect(window.titlebarAppearsTransparent)
    model.selectSection(.installed)
    await Task.yield()
    #expect(window.toolbar?.items.contains(separator) == true)
    #expect(!separator.splitView.isSubviewCollapsed(separator.splitView.arrangedSubviews[1]))
}

@MainActor
@Test func sidebarCountFollowsRowEmphasis() throws {
    let model = browserFixture([ManagedPackage(manager: .homebrew, name: "git", installedVersion: "1", latestVersion: "2")])
    model.selectSection(.installed)
    let sidebar = SidebarController(model: model)
    let window = NSWindow(contentViewController: sidebar)
    window.setContentSize(NSSize(width: 250, height: 500))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    window.makeFirstResponder(sidebar.outline)
    window.displayIfNeeded()
    let outline = sidebar.outline
    let row = try #require(outline.rowView(atRow: outline.selectedRow, makeIfNecessary: true))
    let cell = try #require(row.view(atColumn: 0) as? NSTableCellView)
    func countField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == "1" { return field }
        return view.subviews.lazy.compactMap(countField).first
    }
    let count = try #require(countField(in: cell))
    row.isSelected = true
    row.isEmphasized = true
    window.display()
    #expect(row.interiorBackgroundStyle == .emphasized)
    window.appearance = NSAppearance(named: .darkAqua)
    window.display()
    #expect(count.textColor == .black)
    #expect(cell.textField?.textColor == .black)
    #expect(cell.imageView?.contentTintColor == .black)
    window.appearance = NSAppearance(named: .aqua)
    window.display()
    #expect(count.cell?.backgroundStyle == .emphasized)
    #expect(count.textColor == .labelColor)
    outline.deselectAll(nil)
    window.display()
    #expect(count.textColor == .secondaryLabelColor)
}
