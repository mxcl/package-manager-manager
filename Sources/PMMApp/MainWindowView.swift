import AppKit
import PMMCore
import Foundation
import SwiftUI
import WebKit

struct MainWindowSidebarView: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        List(selection: sidebarSelection) {
            if model.hasSearchText {
                Section {
                    sidebarRow(.search)
                }
            }
            if model.hasMultipleHosts {
                Section {
                    sidebarRow(.home)
                }
                Section(MainWindowModel.localSidebarHostName) {
                    sidebarRow(.installed)
                    ForEach(model.visibleManagerSections) {
                        sidebarRow($0)
                            .padding(.leading)
                    }
                    sidebarRow(.outdated)
                }
            } else {
                Section {
                    ForEach(MainWindowSection.librarySections) { sidebarRow($0) }
                }
            }
            if !model.visibleManagerSections.isEmpty {
                if model.hasMultipleHosts {
                    // Section {
                    //     ForEach(model.visibleManagerSections) { sidebarRow($0) }
                    // }
                } else {
                    Section("Ecosystems") {
                        ForEach(model.visibleManagerSections) { sidebarRow($0) }
                    }
                }
            }
            ForEach(model.remoteHosts) { host in
                Section {
                    ForEach(RemoteHostSection.allCases) { section in
                        remoteSidebarRow(section, host: host)
                    }
                } header: {
                    remoteHostLabel(host)
                }
            }
            if !model.visibleCategorySections.isEmpty {
                Section("Categories") {
                    ForEach(model.visibleCategorySections) { sidebarRow($0) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var sidebarSelection: Binding<MainWindowSidebarSelection?> {
        Binding {
            model.sidebarSelection
        } set: { selection in
            switch selection {
            case .local(let section):
                model.selectSection(section)
            case .remote(let hostID, let section):
                model.selectRemoteHost(hostID, section: section)
            case nil:
                break
            }
        }
    }

    private func sidebarRow(_ section: MainWindowSection) -> some View {
        HStack(spacing: 8) {
            sidebarIcon(section)
            Text(section.title)
                .lineLimit(1)
                .foregroundStyle(model.activeSidebarSection == section ? Color.accentColor : .primary)
            Spacer(minLength: 6)
            if model.isLoadingCount(for: section) {
                ProgressView()
                    .controlSize(.small)
                    .fixedSize()
            } else if let count = model.count(for: section), count > 0 {
                if section == .newUpdated {
                    CountPill(count: count)
                        .fixedSize()
                } else {
                    SidebarCountText(count: count)
                        .fixedSize()
                }
            }
        }
        .tag(MainWindowSidebarSelection.local(section))
    }

    private func remoteSidebarRow(_ section: RemoteHostSection, host: RemoteHost) -> some View {
        let selected = model.sidebarSelection == .remote(hostID: host.id, section: section)
        return HStack(spacing: 8) {
            Image(systemName: section.systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 20, height: 20)
            Text(section.title)
                .foregroundStyle(selected ? Color.accentColor : .primary)
            Spacer(minLength: 6)
            if model.isLoading(host.id) {
                ProgressView().controlSize(.small).fixedSize()
            } else if let count = model.count(for: section, on: host.id), count > 0 {
                SidebarCountText(count: count).fixedSize()
            }
        }
        .tag(MainWindowSidebarSelection.remote(hostID: host.id, section: section))
    }

    private func remoteHostLabel(_ host: RemoteHost) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Text(host.displayName).lineLimit(1)
                Image(systemName: "globe")
                    .font(.caption2.weight(.light))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 6)
            if let error = model.error(for: host.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(error)
                    .accessibilityLabel("Connection error: \(error)")
            }
        }
    }

    @ViewBuilder
    private func sidebarIcon(_ section: MainWindowSection) -> some View {
        Group {
            if let image = section.sidebarImage {
                Image(image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .scaleEffect(section.iconScale)
            } else {
                Image(systemName: section.systemImage)
                    .font(.system(size: 14, weight: .semibold))
            }
        }
        .foregroundStyle(model.activeSidebarSection == section ? Color.accentColor : .primary)
        .frame(width: 20, height: 20)
    }
}

struct RemoteHostsManagementView: View {
    @ObservedObject var model: MainWindowModel
    @Environment(\.dismiss) private var dismiss
    @State private var editingHost: RemoteHostEditorItem?

    var body: some View {
        NavigationStack {
            Group {
                if model.remoteHosts.isEmpty {
                    ContentUnavailableView {
                        Label("No Remote Hosts", systemImage: "desktopcomputer")
                    } description: {
                        Text("Add a Mac or Linux host you can already access with SSH.")
                    } actions: {
                        Button("Add Host") { editingHost = RemoteHostEditorItem(host: nil) }
                    }
                } else {
                    List(model.remoteHosts) { host in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(host.displayName)
                                if host.name != nil {
                                    Text(host.destination)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let description = model.remoteHostStates[host.id]?.hostDescription {
                                    Text(description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if model.isLoading(host.id) {
                                ProgressView().controlSize(.small)
                            } else if let error = model.error(for: host.id) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .help(error)
                            }
                            Button { editingHost = RemoteHostEditorItem(host: host) } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("Edit \(host.displayName)")
                            .disabled(model.isRunningAction(on: host.id))
                            Button(role: .destructive) { model.removeRemoteHost(host.id) } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove \(host.displayName)")
                            .disabled(model.isRunningAction(on: host.id))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Add / Edit Hosts")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if !model.remoteHosts.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button { editingHost = RemoteHostEditorItem(host: nil) } label: {
                            Label("Add Host", systemImage: "plus")
                        }
                    }
                }
            }
        }
        .frame(width: 520, height: 340)
        .sheet(item: $editingHost) { item in
            RemoteHostEditorView(model: model, host: item.host)
        }
    }
}

private struct RemoteHostEditorItem: Identifiable {
    let id = UUID()
    let host: RemoteHost?
}

private struct RemoteHostEditorView: View {
    @ObservedObject var model: MainWindowModel
    let host: RemoteHost?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var destination: String
    @State private var error: String?

    init(model: MainWindowModel, host: RemoteHost?) {
        self.model = model
        self.host = host
        name = host?.name ?? ""
        destination = host?.destination ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (optional)", text: $name)
                TextField("SSH host or alias", text: $destination)
                    .textContentType(.URL)
                Text("PMM uses your existing SSH config, keys, agent, and known_hosts. Connect successfully in Terminal before adding the host here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(host == nil ? "Add SSH Host" : "Edit SSH Host")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!RemoteHost.isValidDestination(destination.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
        .frame(width: 460, height: 250)
    }

    private func save() {
        do {
            _ = try model.saveRemoteHost(id: host?.id, name: name, destination: destination)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MainWindowPackageListView: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let displayedPackages = model.displayedPackages
                if model.displayedPackagesAreLoading && displayedPackages.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else if let error = model.displayedPackagesError, displayedPackages.isEmpty {
                    ContentUnavailableView {
                        Label("Host Unavailable", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        if let hostID = model.selectedRemoteHostID {
                            Button("Retry") { model.refreshRemoteHost(hostID) }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    LazyVStack(spacing: 0) {
                        if let section = model.activeSidebarSection {
                            if let offer = model.setupOffer(for: section) {
                                ManagerSetupCard(
                                    offer: offer,
                                    isInstalling: model.isInstallingHelper,
                                    canInstall: model.canInstallHelper,
                                    install: { model.installHelper(offer.id) },
                                    dismiss: { model.dismissHelper(offer.id) }
                                )
                            } else if model.isDetectingSetupOffer(for: section) {
                                ManagerSetupDetectionCard()
                            }
                        }
                        ForEach(displayedPackages) { package in
                            PackageRow(
                                package: package,
                                selected: model.selectedPackageIDs.contains(package.id),
                                showsInstalledStatus: model.activeSidebarSection == .search,
                                showsManager: model.activeSidebarSection == .search || model.isRemoteSelection || model.activeSidebarSection == .outdated || (model.activeSidebarSection?.packageManagers.count ?? 0) > 1,
                                section: model.selectedRemoteSection == .outdated ? .outdated : model.activeSidebarSection
                            ) {
                                let modifiers = NSEvent.modifierFlags
                                model.select(
                                    package,
                                    extendingSelection: modifiers.contains(.command),
                                    selectingRange: modifiers.contains(.shift)
                                )
                            }
                            .id(package.id)
                        }
                    }
                }
            }
            .task(id: model.discoverPackageIDToScrollIntoView) {
                await scrollToDiscoverPackage(model.discoverPackageIDToScrollIntoView, proxy: proxy)
            }
            .task(id: model.selectedSection) { model.refreshSetupOffers() }
        }
        .safeAreaBar(edge: .top, alignment: .leading, spacing: 0) {
            Text(model.displayedSectionTitle)
                .frame(width: 228, alignment: .leading)
                .overlay(alignment: .trailing) {
                    HStack {
                        if model.displayedPackagesAreLoading { ProgressView().controlSize(.small) }
                        if model.activeSidebarSection?.categoryIdentifier != nil {
                            Menu {
                                Toggle("CLIs", isOn: $model.showsCategoryCLIs)
                                Toggle("GUIs", isOn: $model.showsCategoryGUIs)
                                Divider()
                                Picker("Sort Order", selection: $model.categorySortOrder) {
                                    ForEach(CategorySortOrder.allCases, id: \.self) { order in
                                        Text(order.rawValue).tag(order)
                                    }
                                }
                                .pickerStyle(.inline)
                            } label: {
                                Label("Package Options", systemImage: "rectangle.grid.3x2")
                            }
                            .menuStyle(.button)
                            .labelStyle(.iconOnly)
                            .controlSize(.small)
                            .help("Filter and sort packages")
                        }
                    }
                }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color.secondary)
            .frame(minHeight: 42)
            .padding(.horizontal, 12)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .ignoresSafeArea(.container, edges: .top)
    }

    @MainActor
    private func scrollToDiscoverPackage(_ id: String?, proxy: ScrollViewProxy) async {
        guard let id else { return }
        await Task.yield()
        guard !Task.isCancelled, model.discoverPackageIDToScrollIntoView == id else { return }
        withAnimation {
            proxy.scrollTo(id, anchor: .center)
        }
        model.consumeDiscoverPackageScrollRequest()
    }
}

/// Holds the setup card's slot while detection is still running.
///
/// Detecting the helper tools shells out, and without this "not detected yet" would render exactly
/// like "nothing to offer" — the card would simply pop in once the answer arrived.
struct ManagerSetupDetectionCard: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Checking for optional tools…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// A one-time offer to install an optional helper tool. Dismissing it is remembered.
struct ManagerSetupCard: View {
    let offer: ManagerSetupOffer
    let isInstalling: Bool
    let canInstall: Bool
    let install: () -> Void
    let dismiss: () -> Void

    var body: some View {
        // Text spans the full width and the buttons get their own row: this column is narrow and
        // resizable, and a side-by-side layout wraps the copy into a few words per line.
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: offer.symbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(.tint)
                Text(offer.title)
                    .font(.system(size: 13, weight: .semibold))
            }

            Text(offer.explanation)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("Not Now") { dismiss() }
                    .buttonStyle(.link)
                    .disabled(isInstalling)
                Button(isInstalling ? "Installing…" : "Install") { install() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstalling || !canInstall)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

}

struct MainWindowDossierView: View {
    @ObservedObject var model: MainWindowModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            ScrollView {
                if let package = model.selectedPackage {
                    VStack(alignment: .leading, spacing: 20) {
                        DossierHeader(package: package)
                        if model.isManagedByPMM(package) {
                            Label("Managed by PMM", systemImage: "shippingbox")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if model.isLoadingNativeRecipe(package) {
                            ProgressView("Checking native app support…")
                        }
                        if let message = model.nativeCaskMessage(package) {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                        }
                        if model.canInstall(package) && !model.isLoadingNativeRecipe(package) {
                            Button {
                                model.install(package)
                            } label: {
                                Label("Install", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(isPackageActionRunning)
                        }
                        if package.isOutdated {
                            if package.appStoreID != nil && model.masAvailable == nil && !model.isRemoteSelection {
                                ProgressView().controlSize(.small)
                            } else if model.showsAppStoreFallback(package) {
                                Button("Update in App Store…") { model.updateInAppStore(package) }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.large)
                                    .tint(SystemColor.orange)
                                    .disabled(isPackageActionRunning || model.isCheckingAppsBeforeUpdate)
                            } else if model.showsUpdateAction(package) {
                                Button {
                                    model.update(package)
                                } label: {
                                    HStack {
                                        if model.isCheckingAppsBeforeUpdate { ProgressView().controlSize(.small) }
                                        Label(updateButtonTitle(for: package), systemImage: "arrow.down.circle")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .tint(SystemColor.orange)
                                .disabled(isPackageActionRunning || model.isCheckingAppsBeforeUpdate || model.isLoadingNativeRecipe(package) || !model.canUpdate(package))
                            }
                        }
                        if model.showsUninstallAction(package) {
                            Button { model.uninstall(package) } label: {
                                Label("Uninstall", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .tint(.red)
                            .disabled(isPackageActionRunning || !model.canUninstall(package) || (PackageActions.canAdopt(package) && model.isLoadingNativeRecipe(package)))
                        }
                        if model.isReadOnlySystemPackage(package) {
                            Label("Read-only: passwordless sudo is unavailable on this host.", systemImage: "lock")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        PackagePageSection(model: model)
                        if model.showsLocalFilesystemActions {
                            PackageConfigurationSection(locations: model.selectedPackageConfigurationLocations)
                            PackageLocationSection(package: package)
                            if let path = [package.installLocation, package.binaryPath].compactMap({ $0 }).first(where: { $0.lowercased().hasSuffix(".app") })
                                ?? (package.appProvenance == .homebrew ? package.installLocation : nil) {
                                DefaultApplicationSection(path: path).id(path)
                            }
                        }
                        if package.manager == .macApp {
                            MacAppDetailsSection(package: package)
                        }
                        if !mainWindowBrowserLinks(for: package).isEmpty {
                            InfoSection(title: "External URLs") {
                                PackageLinkStack(model: model)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((colorScheme == .dark ? Color.black.opacity(0.08) : Color.white.opacity(0.1)))
        .task(id: "\(model.selectedPackage?.id ?? ""):\(model.nativeCaskManagementEnabled):\(model.nativeRecipeRefreshID)") {
            if let package = model.selectedPackage { await model.loadNativeCaskRecipe(for: package) }
        }
    }

    private var isPackageActionRunning: Bool {
        model.installingPackageName != nil || model.uninstallingPackageName != nil || model.updatingPackageName != nil
    }

    private func updateButtonTitle(for package: ManagedPackage) -> String {
        package.latestVersion.map { "Update → \(packageVersionDisplayText($0))" } ?? "Update"
    }
}

struct MainWindowLinksView: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        let links = mainWindowBrowserLinks(for: model.selectedPackage)
        let selectedURL = selectedLink(in: links).flatMap { link in
            link.tab == .update && ["dmg", "pkg", "zip"].contains(link.url.pathExtension.lowercased()) ? nil : link.url
        }

        PackageWebView(url: selectedURL)
            .id(model.selectedPackage?.id)
            .ignoresSafeArea(.container, edges: .top)
            .background(LiquidGlassSurface(material: .ultraThinMaterial, tint: SystemColor.windowTint).ignoresSafeArea())
            .onChange(of: links) { _, links in
                if let selectedTab = model.selectedLinkTab, !links.contains(where: { $0.tab == selectedTab }) {
                    model.selectedLinkTab = nil
                }
            }
    }

    private func selectedLink(in links: [MainWindowBrowserLink]) -> MainWindowBrowserLink? {
        mainWindowSelectedBrowserLink(in: links, selectedTab: model.selectedLinkTab)
    }
}

struct MainWindowBrowserLink: Equatable, Identifiable {
    let title: String
    let tab: MainWindowLinkTab?
    let url: URL

    var id: String { tab?.rawValue ?? url.absoluteString }
}

struct MainWindowConfigurationLocation: Equatable, Identifiable {
    let path: String

    var id: String { path }
}

struct MainWindowPackageLocation: Equatable, Identifiable {
    let label: String
    let path: String

    var id: String { "\(label):\(path)" }
    var displayValue: String { mainWindowHomeRelativePath(path) }
}

func mainWindowPackageLocations(for package: ManagedPackage) -> [MainWindowPackageLocation] {
    [
        package.installLocation.map { MainWindowPackageLocation(label: "Install Root", path: $0) },
        package.binaryPath.map { MainWindowPackageLocation(label: "Binary", path: $0) },
    ].compactMap { $0 }
}

func mainWindowExecutablePath(
    named name: String,
    for package: ManagedPackage,
    fileManager: FileManager = .default,
    findExecutable: (String) -> String? = { firstExecutable(named: $0) }
) -> String? {
    guard !name.isEmpty, !name.contains("/") else { return nil }

    let binaryPath = package.binaryPath.map(mainWindowExpandTilde)
    let binaryURL = binaryPath.map { URL(fileURLWithPath: $0) }
    let installLocation = package.installLocation.map(mainWindowExpandTilde)
    let candidates = [
        binaryURL?.lastPathComponent == name ? binaryPath : nil,
        binaryURL?.deletingLastPathComponent().appendingPathComponent(name).path,
        installLocation.map { URL(fileURLWithPath: $0).appendingPathComponent("bin").appendingPathComponent(name).path },
    ].compactMap { $0 }

    if let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
        return path
    }
    guard let path = findExecutable(name), fileManager.isExecutableFile(atPath: path) else { return nil }
    return path
}

func mainWindowConfigurationLocations(for dossier: PackageDossierPage?, resolve: (String) -> String = { $0 }) -> [MainWindowConfigurationLocation] {
    let paths = mainWindowRawConfigurationPaths(for: dossier)
        .map(resolve)
        .filter(mainWindowIsAbsolutePath)
    var seen = Set<String>()
    return paths.filter { seen.insert($0).inserted }.map { MainWindowConfigurationLocation(path: $0) }
}

func mainWindowResolvedConfigurationLocations(for dossier: PackageDossierPage?) async -> [MainWindowConfigurationLocation] {
    await Task.detached {
        let resolvedPaths = mainWindowResolveShellPaths(mainWindowRawConfigurationPaths(for: dossier))
            .filter(mainWindowIsAbsolutePath)
        var seen = Set<String>()
        return resolvedPaths.filter { seen.insert($0).inserted }.map { MainWindowConfigurationLocation(path: $0) }
    }.value
}

private func mainWindowRawConfigurationPaths(for dossier: PackageDossierPage?) -> [String] {
    guard let dossier else { return [] }
    return [dossier.configFileLocations, dossier.credentialsFileLocations].flatMap { locations in
        ["macos", "unix"].flatMap { platform in
            locations[platform] ?? []
        }
    }
}

private func mainWindowIsAbsolutePath(_ path: String) -> Bool {
    path.hasPrefix("/")
}

func mainWindowResolveShellPaths(
    _ paths: [String],
    environment: [String: String]? = nil,
    runner: CommandRunning = SystemCommandRunner()
) -> [String] {
    let environment = environment ?? commandEnvironment()
    let paths = paths.filter { !mainWindowReferencesUnsetEnvironmentVariable($0, environment: environment) }
    guard !paths.isEmpty else { return [] }
    guard let result = try? runner.run(
        "/bin/zsh",
        ["-lc", #"for p in "$@"; do print -r -- ${(e)p}; done"#, "--"] + paths.map(mainWindowShellExpandablePath),
        options: CommandRunOptions(environment: environment)
    ), result.status == 0 else { return paths.map(mainWindowExpandTilde) }
    let resolved = result.stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let resolvedPaths = resolved.last == "" ? Array(resolved.dropLast()) : resolved
    return resolvedPaths.map(mainWindowExpandTilde)
}

private func mainWindowShellExpandablePath(_ path: String) -> String {
    let unsafe = CharacterSet(charactersIn: "`();&|<>\n\r")
    return path.rangeOfCharacter(from: unsafe) == nil ? path : mainWindowExpandTilde(path)
}

private func mainWindowExpandTilde(_ path: String) -> String {
    NSString(string: path).expandingTildeInPath
}

func mainWindowReferencesUnsetEnvironmentVariable(_ path: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    var index = path.startIndex
    while index < path.endIndex {
        guard path[index] == "$" else {
            index = path.index(after: index)
            continue
        }

        let next = path.index(after: index)
        guard next < path.endIndex else { return false }

        if path[next] == "{" {
            guard let close = path[next...].firstIndex(of: "}") else { return false }
            let nameStart = path.index(after: next)
            let name = String(path[nameStart..<close])
            if mainWindowIsEnvironmentName(name), environment[name]?.isEmpty != false { return true }
            index = path.index(after: close)
        } else if mainWindowIsEnvironmentNameStart(path[next]) {
            var end = next
            while end < path.endIndex, mainWindowIsEnvironmentNameCharacter(path[end]) {
                end = path.index(after: end)
            }
            let name = String(path[next..<end])
            if environment[name]?.isEmpty != false { return true }
            index = end
        } else {
            index = next
        }
    }
    return false
}

private func mainWindowIsEnvironmentName(_ name: String) -> Bool {
    guard let first = name.first, mainWindowIsEnvironmentNameStart(first) else { return false }
    return name.allSatisfy(mainWindowIsEnvironmentNameCharacter)
}

private func mainWindowIsEnvironmentNameStart(_ character: Character) -> Bool {
    character == "_" || character.isLetter
}

private func mainWindowIsEnvironmentNameCharacter(_ character: Character) -> Bool {
    character == "_" || character.isLetter || character.isNumber
}

func mainWindowBrowserLinks(for package: ManagedPackage?) -> [MainWindowBrowserLink] {
    let links = mainWindowLinks(for: package).map {
        MainWindowBrowserLink(title: $0.tab.title, tab: $0.tab, url: $0.url)
    }
    if let releaseNotesURL = mainWindowReleaseNotesURL(for: package) {
        return links + [MainWindowBrowserLink(title: MainWindowLinkTab.releases.title, tab: .releases, url: releaseNotesURL)]
    }
    return links
}

func mainWindowSelectedBrowserLink(in links: [MainWindowBrowserLink], selectedTab: MainWindowLinkTab?) -> MainWindowBrowserLink? {
    if let selectedTab {
        return links.first { $0.tab == selectedTab } ?? links.first
    }
    return links.first { $0.tab == .releases } ?? links.first
}

func mainWindowBrowserDisplayURL(_ url: URL) -> String {
    var string = url.absoluteString
    for prefix in ["https://", "http://"] where string.hasPrefix(prefix) {
        string.removeFirst(prefix.count)
        break
    }
    if string.count > 1, string.hasSuffix("/") {
        string.removeLast()
    }
    return string
}

func mainWindowUpdateTarget(_ package: ManagedPackage) -> String {
    "→ \(packageVersionDisplayText(package.latestVersion ?? "?"))"
}

func mainWindowVersionText(_ package: ManagedPackage, section: MainWindowSection? = nil) -> String {
    if section == .newUpdated, let pulseKind = package.pulseKind {
        return pulseKind.capitalized
    }
    if section?.categoryIdentifier != nil, package.installedVersion == nil {
        return ""
    }
    if package.isOutdated {
        if section == nil || section == .outdated {
            return "\(packageVersionDisplayText(package.installedVersion ?? "?")) \(mainWindowUpdateTarget(package))"
        }
        return packageVersionDisplayText(package.installedVersion ?? package.latestVersion ?? "available")
    }
    return packageVersionDisplayText(package.installedVersion ?? package.latestVersion ?? "available")
}

private func mainWindowHomeRelativePath(_ path: String?) -> String {
    guard let path else { return "unknown" }
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~/" + String(path.dropFirst(home.count + 1)) }
    return path
}

func mainWindowCategoryTitle(_ category: String?) -> String? {
    guard let category, !category.isEmpty else { return nil }
    return MainWindowSection.category(category).title
}

private struct PackageLinkStack: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        let links = mainWindowBrowserLinks(for: model.selectedPackage)
        let selected = mainWindowSelectedBrowserLink(in: links, selectedTab: model.selectedLinkTab)

        if !links.isEmpty {
            VStack(spacing: 2) {
                ForEach(links) { link in
                    PackageLinkRow(
                        link: link,
                        selected: link.id == selected?.id
                    ) {
                        model.selectedLinkTab = link.tab
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PackageLinkRow: View {
    let link: MainWindowBrowserLink
    let selected: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(link.title.uppercased())
                        .font(.system(size: 9, weight: .medium))
                        .tracking(1)
                        .foregroundStyle(selected ? SystemColor.primaryText : SystemColor.quietText)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(mainWindowBrowserDisplayURL(link.url))
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? SystemColor.secondaryText : SystemColor.quietText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                NSWorkspace.shared.open(link.url)
            } label: {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? SystemColor.primaryText : SystemColor.quietText)
            }
            .buttonStyle(.plain)
            .help("Open in Browser")
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.selection.opacity(0.22))
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.ultraThinMaterial)
                    }
            }
        }
        .contextMenu {
            Button("Open in Browser") {
                NSWorkspace.shared.open(link.url)
            }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
            }
        }
    }
}

private struct PackageLocationSection: View {
    let package: ManagedPackage

    var body: some View {
        InfoSection(title: "Location") {
            if let installLocation = package.installLocation {
                LocationButton(label: "Install Root", path: installLocation, action: mainWindowRevealInFinder)
            } else {
                InfoRow(label: "Install Root", value: "unknown")
            }
            if let binaryPath = package.binaryPath {
                LocationButton(label: "Binary", path: binaryPath, action: mainWindowRevealInFinder)
            } else {
                InfoRow(label: "Binary", value: "unknown")
            }
        }
    }
}

private func mainWindowRevealInFinder(_ path: String) {
    let expandedPath = mainWindowExpandTilde(path)
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expandedPath)])
}

private struct LocationButton: View {
    let label: String
    let path: String
    let action: (String) -> Void

    var body: some View {
        Button {
            action(path)
        } label: {
            InfoRow(label: label, value: mainWindowHomeRelativePath(path))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

private struct PackageConfigurationSection: View {
    let locations: [MainWindowConfigurationLocation]

    var body: some View {
        if !locations.isEmpty {
            InfoSection(title: "Configuration") {
                VStack(spacing: 2) {
                    ForEach(locations) { location in
                        ConfigurationLocationRow(location: location) {
                            openConfigurationFile(at: location.path)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func openConfigurationFile(at path: String) {
        Task.detached {
            let expandedPath = (try? mainWindowPrepareEditableFile(at: path)) ?? NSString(string: path).expandingTildeInPath
            _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-t", expandedPath])
        }
    }
}

func mainWindowPrepareEditableFile(at path: String) throws -> String {
    let expandedPath = NSString(string: path).expandingTildeInPath
    let url = URL(fileURLWithPath: expandedPath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: expandedPath) {
        _ = FileManager.default.createFile(atPath: expandedPath, contents: Data())
    }
    return expandedPath
}

private struct ConfigurationLocationRow: View {
    let location: MainWindowConfigurationLocation
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mainWindowHomeRelativePath(location.path))
                    .font(.system(size: 12))
                    .foregroundStyle(SystemColor.quietText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PackagePageSection: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        if model.isLoadingSelectedPackageMetadata {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        } else if let dossier = model.selectedPackageDossier {
            VStack(alignment: .leading, spacing: 12) {
                if let license = nonEmpty(dossier.license) {
                    InfoRow(label: "License", value: license)
                }
                if !dossier.executables.isEmpty {
                    DossierExecutableStack(
                        executables: dossier.executables,
                        package: model.selectedPackage,
                        allowsReveal: model.showsLocalFilesystemActions
                    )
                }
                if !dossier.dependencies.isEmpty {
                    InfoRow(label: "Dependencies", value: dossier.dependencies.prefix(12).joined(separator: ", "))
                }
                if !dossier.alsoAvailableVia.isEmpty {
                    InfoRow(label: "Also Available", value: dossier.alsoAvailableVia.prefix(5).compactMap(formatRelatedPackage).joined(separator: "\n"))
                }
                if let registry = dossier.registryInsights, let text = formatRegistryInsights(registry) {
                    InfoRow(label: "Registry", value: text)
                }
            }
        } else if let error = model.selectedPackageDossierError {
            InfoRow(label: "Package Page", value: error)
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func formatRelatedPackage(_ package: PackageDossierRelatedPackage) -> String? {
        let label = nonEmpty(package.label) ?? nonEmpty(package.name)
        guard let label else { return nil }
        return [nonEmpty(package.provider), label].compactMap { $0 }.joined(separator: ": ")
    }

    private func formatRegistryInsights(_ registry: PackageDossierRegistryInsights) -> String? {
        var rows = [String]()
        if let source = nonEmpty(registry.sourceDatabase) { rows.append(source) }
        if let publisher = nonEmpty(registry.publisher) { rows.append("publisher: \(publisher)") }
        if let versionCount = registry.versionCount { rows.append("\(versionCount) versions") }
        if let latestPublishedAt = nonEmpty(registry.latestPublishedAt) { rows.append("latest: \(latestPublishedAt)") }
        if let maintainers = registry.maintainers?.prefix(4).joined(separator: ", "), !maintainers.isEmpty {
            rows.append("maintainers: \(maintainers)")
        }
        let text = rows.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}

private struct DossierExecutableStack: View {
    let executables: [String]
    let package: ManagedPackage?
    let allowsReveal: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Executables")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SystemColor.quietText)
            VStack(spacing: 2) {
                ForEach(executables, id: \.self) { executable in
                    Button {
                        guard allowsReveal else { return }
                        revealExecutableInFinder(executable)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(executable)
                                .font(.system(size: 12))
                                .foregroundStyle(SystemColor.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!allowsReveal)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func revealExecutableInFinder(_ executable: String) {
        guard let package else { return }
        Task {
            // Tool lookup blocks on the login-shell probe when this beats priming, so it belongs on
            // a Dispatch queue rather than one of the cooperative pool's threads.
            let path = await runBlocking { mainWindowExecutablePath(named: executable, for: package) }
            guard let path else { return }
            await MainActor.run { mainWindowRevealInFinder(path) }
        }
    }
}

private struct PackageRow: View {
    let package: ManagedPackage
    let selected: Bool
    let showsInstalledStatus: Bool
    let showsManager: Bool
    let section: MainWindowSection?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                let version = mainWindowVersionText(package, section: section)
                if section == .outdated && package.isOutdated {
                    ViewThatFits(in: .horizontal) {
                        heading(version: version)
                        heading(version: mainWindowUpdateTarget(package))
                    }
                } else {
                    heading(version: version)
                }
                Text(mainWindowPackageSubtitle(package, showsManager: showsManager))
                    .font(.system(size: 12))
                    .foregroundStyle(SystemColor.quietText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(height: 66, alignment: .topLeading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.selection.opacity(0.22))
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.ultraThinMaterial)
                        }
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func heading(version: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(package.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SystemColor.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            PackageEcosystemMark(package: package)
            if package.manager == .mise { MiseMark() }
            if showsInstalledStatus && package.installedVersion != nil {
                PackageBadgePill(text: "Installed", color: .green)
            }
            if package.isOutdated && (section == .apps || !showsManager) {
                PackageBadgePill(text: "Outdated", color: SystemColor.orange)
            }
            if !version.isEmpty {
                Spacer(minLength: 8)
                Text(version)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SystemColor.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(section == .outdated ? 2 : 0)
            }
        }
    }
}

func mainWindowPackageSubtitle(_ package: ManagedPackage, showsManager: Bool) -> String {
    guard let summary = package.summary, summary.contains(where: { !$0.isWhitespace }) else {
        if let bundleID = package.bundleIdentifier, bundleID.contains(where: { !$0.isWhitespace }) {
            return bundleID
        }
        return package.sourceTitle
    }
    if !showsManager || package.manager == .macApp || package.manager == .homebrew { return summary }
    return "\(package.sourceTitle) · \(summary)"
}

struct PackageEcosystemMark: View {
    let package: ManagedPackage
    var size: CGFloat = 15
    var isBaselineAligned = true

    var body: some View {
        Group {
            if section == .apps {
                macAppMark(mainWindowMacAppMark(for: package.appProvenance))
            } else if let image = section.sidebarImage {
                Image(image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .scaleEffect(section.iconScale)
                    .offset(y: isBaselineAligned ? imageOffset : 0)
            } else {
                Image(systemName: section.systemImage)
                    .font(.system(size: size * 0.73, weight: .semibold))
            }
        }
        .foregroundStyle(color)
        .frame(height: size + 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private func macAppMark(_ mark: MainWindowMacAppMark) -> some View {
        switch mark {
        case .asset(let name):
            Image(name)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .offset(y: isBaselineAligned ? 1 : 0)
        case .paired(let asset, let system):
            HStack(spacing: 2) {
                Image(asset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(.orange)
                Image(systemName: system)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: size * 0.9, weight: .semibold))
                    .foregroundStyle(.teal)
            }
            .offset(y: isBaselineAligned ? 1 : 0)
        case .system(let name):
            Image(systemName: name)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: size * 0.9, weight: .semibold))
                .offset(y: isBaselineAligned ? 1 : 0)
        case .text(let title):
            Text(title)
                    .font(.system(size: 7, weight: .black, design: .rounded))
                    .tracking(0.35)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.12), in: Capsule())
        }
    }

    private var section: MainWindowSection { mainWindowManagerSection(for: package) }

    private var accessibilityLabel: String {
        guard section == .apps else { return section.title }
        return package.appProvenance == .homebrew
            ? "Homebrew Cask app"
            : package.sourceTitle
    }

    private var color: Color {
        switch section {
        case .apps: .teal
        case .homebrew: .orange
        case .javascript: .yellow
        case .python: .blue
        case .rust: .red
        case .skills: .purple
        default: SystemColor.secondaryText
        }
    }

    private var imageOffset: CGFloat {
        if section == .go {
            return 3
        }
        return section == .homebrew ? 3 : 4.5
    }
}

private struct MiseMark: View {
    var body: some View {
        Text("MISE")
            .font(.system(size: 7, weight: .black, design: .rounded))
            .foregroundStyle(.white)
            .tracking(0.4)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.black, in: Capsule())
            .accessibilityLabel("Installed by mise")
    }
}

private enum SidebarCountMetrics {
    static let columnWidth: CGFloat = 18
    static let pillHorizontalPadding: CGFloat = 8
}

private struct SidebarCountText: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(.system(size: 11, weight: .regular))
            .foregroundStyle(SystemColor.quietText)
            .monospacedDigit()
            .lineLimit(1)
            .frame(minWidth: SidebarCountMetrics.columnWidth, alignment: .trailing)
    }
}

private struct CountPill: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(SystemColor.secondaryText)
            .monospacedDigit()
            .padding(.horizontal, SidebarCountMetrics.pillHorizontalPadding)
            .frame(height: 20)
            .background(SystemColor.controlFill, in: Capsule())
            .padding(.trailing, -SidebarCountMetrics.pillHorizontalPadding)
    }
}

struct PackageBadgePill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .tracking(0.5)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct DossierHeader: View {
    let package: ManagedPackage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(package.displayName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(SystemColor.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let version = package.installedVersion ?? package.latestVersion {
                    Text(packageVersionDisplayText(version))
                        .font(.system(size: 14, weight: .thin))
                        .foregroundStyle(SystemColor.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if package.manager == .mise { MiseMark() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(package.sourceTitle.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(SystemColor.quietText)
                    .tracking(0.8)
                if let category = mainWindowCategoryTitle(package.category) {
                    Text("·")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                    Text(category)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            if let summary = package.summary {
                Text(mainWindowDossierSummary(summary))
                    .font(.system(size: 13))
                    .foregroundStyle(SystemColor.secondaryText)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacAppDetailsSection: View {
    let package: ManagedPackage

    var body: some View {
        InfoSection(title: "App") {
            InfoRow(label: "Source", value: package.sourceTitle)
            if let bundleIdentifier = package.bundleIdentifier {
                InfoRow(label: "Bundle Identifier", value: bundleIdentifier)
            }
            if let bundleVersion = package.bundleVersion {
                InfoRow(label: "Build", value: bundleVersion)
            }
            if let versionSource = package.versionSource {
                InfoRow(label: "Version Source", value: versionSource.title)
            }
            if let checkedAt = package.versionCheckedAt {
                InfoRow(label: "Checked", value: checkedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }
}

struct InfoSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(SystemColor.quietText)
                    .tracking(0.8)
                Rectangle()
                    .fill(SystemColor.hairline)
                    .frame(height: 1)
            }
            content
        }
    }
}

private struct InfoRow: View {
    let label: String
    let value: String
    var valueLineLimit: Int? = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SystemColor.quietText)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(SystemColor.secondaryText)
                .lineLimit(valueLineLimit)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PackageCommandProgressView: View {
    let command: String?
    let output: String
    let error: String?
    var failureTitle = "Action failed"
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if error != nil {
                Label(failureTitle, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
            } else if let command {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("$")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                    Text(command)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(SystemColor.primaryText)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Running action…")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(SystemColor.secondaryText)
                }
            }
            ZStack(alignment: .center) {
                if let error {
                    ScrollView {
                        Text(error)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    TerminalOutputTextView(output: output)
                }
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && error == nil {
                    ProgressView()
                        .controlSize(.regular)
                }
            }
            .frame(width: TerminalOutputTextView.scrollViewWidth, height: 300)
            if error != nil {
                HStack {
                    Spacer()
                    Button("Dismiss", action: dismiss)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(width: TerminalOutputTextView.scrollViewWidth)
        .padding(14)
        .background(LiquidGlassSurface(material: .ultraThinMaterial, tint: SystemColor.windowTint))
    }
}

private struct PackageWebView: NSViewRepresentable {
    let url: URL?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: packageWebViewUserScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        // WebKit stores a resolved color, so refresh it even when only the appearance changes.
        NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            webView.underPageBackgroundColor = .windowBackgroundColor
        }
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        context.coordinator.allowsEmbeddedNavigation = true
        if let url {
            webView.setValue(true, forKey: "drawsBackground")
            webView.load(URLRequest(url: initialBrowserURL(for: url)))
        } else {
            webView.stopLoading()
            webView.setValue(false, forKey: "drawsBackground")
            webView.loadHTMLString("", baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?
        var allowsEmbeddedNavigation = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            allowsEmbeddedNavigation = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let policy = packageWebViewNavigationPolicy(
                navigationType: navigationAction.navigationType,
                allowsEmbeddedNavigation: allowsEmbeddedNavigation,
                targetFrameIsMainFrame: navigationAction.targetFrame?.isMainFrame
            )
            decisionHandler(policy)
        }
    }
}

let packageWebViewUserScriptSource = """
if (location.hostname === "apps.apple.com") {
    const style = document.createElement("style");
    style.textContent = ".navigation-container{display:none!important}.app-container{grid-template-columns:minmax(0,1fr)!important}";
    document.head.append(style);
}
"""

func mainWindowDossierSummary(_ summary: String) -> String {
    summary
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .prefix { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Determines the navigation policy for the embedded package web view.
///
/// To prevent malicious or unsolicited popups from opening in the user's default browser,
/// web navigation callbacks never invoke system URLs directly. Native UI actions (such as
/// toolbar or link buttons) provide explicit browser access instead.
///
/// Subframe (iframe) loading/navigation is allowed. Nil-target popups (e.g. `window.open`
/// or `target="_blank"`) are always cancelled, even if triggered via programmatic clicks
/// producing `.linkActivated`. Main frame navigation is permitted only during initial load.
func packageWebViewNavigationPolicy(
    navigationType: WKNavigationType = .linkActivated,
    allowsEmbeddedNavigation: Bool,
    targetFrameIsMainFrame: Bool?
) -> WKNavigationActionPolicy {
    guard let isMainFrame = targetFrameIsMainFrame else {
        // targetFrame == nil represents a new window/popup request; always block it.
        return .cancel
    }
    if isMainFrame {
        // Main frame navigation is only allowed during the initial embedded page load.
        return allowsEmbeddedNavigation ? .allow : .cancel
    }
    // Subframe (iframe) loading/navigation is allowed.
    return .allow
}

func initialBrowserURL(for url: URL) -> URL {
    guard url.host() == "github.com", url.fragment() == nil else { return url }
    let parts = url.pathComponents.filter { $0 != "/" }
    guard parts.count == 2, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.fragment = "readme"
    return components.url ?? url
}

struct LiquidGlassSurface: View {
    let material: Material
    let tint: Color
    var body: some View {
        Rectangle().fill(material).overlay(tint)
    }
}

enum SystemColor {
    static let packageBrown = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.97, green: 0.75, blue: 0.50, alpha: 1)
            : NSColor(red: 0.85, green: 0.54, blue: 0.25, alpha: 1)
    })
    static let windowTint = Color.clear
    static let primaryText = Color.primary
    static let secondaryText = Color.secondary
    static let quietText = Color(nsColor: .tertiaryLabelColor)
    static let hairline = Color(nsColor: .separatorColor)
    static let controlFill = Color(nsColor: .controlBackgroundColor)
    static let cardTint = Color(nsColor: .controlBackgroundColor).opacity(0.5)
    static let controlBorder = Color(nsColor: .separatorColor)
    static let orange = Color.orange
}

#Preview("MainWindowSidebarView.sidebarRow") {
    // We need MainWindowModel and MainWindowSection to construct the view.
    // Please provide these types or accessible fixtures/mocks to proceed.
}
