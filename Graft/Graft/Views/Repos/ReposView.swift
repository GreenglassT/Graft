import AppKit
import SwiftUI

struct ReposView: View {
    static let noRepos = "No repos. Paste an APT repo URL above."
    static let removeLabel = "Remove…"
    static func removeTitle(_ repoName: String) -> String { "Remove \(repoName)?" }
    static let removeMessage = "This removes the repo from Graft. Downloaded tweaks are kept in the tweaks folder."

    @ObservedObject var store: RepoStore
    /// The filenames in the tweaks library, for the "Downloaded" mark.
    var downloadedFilenames: Set<String> = []
    @State private var pendingRemove: RepoRecord?
    @State private var selectedRepo: RepoRecord.ID?
    @State private var newRepoURL: String = ""
    @State private var filter: String = ""

    /// `selectedRepo` is the repo the page opens on: none in the app, one in
    /// a test that reads the packages toolbar.
    init(store: RepoStore, selectedRepo: RepoRecord.ID? = nil, downloadedFilenames: Set<String> = []) {
        self.store = store
        self.downloadedFilenames = downloadedFilenames
        self._selectedRepo = State(initialValue: selectedRepo)
    }

    var body: some View {
        // HStack instead of a nested NavigationSplitView: the inner sidebar of
        // a NavigationSplitView is user-collapsible (macOS shows a toggle in
        // the toolbar), and collapsing it hides the add-URL bar, the repo
        // list AND any error banner — leaving the view looking inexplicably
        // blank. Keeping the two panes in an HStack means the controls are
        // always visible.
        //
        // Read for its width: the repo list and the package table's columns
        // are sized to the pane (`layout(paneWidth:)`), so every row's
        // Download is in sight in the narrowest window.
        GeometryReader { pane in
            let layout = Self.layout(paneWidth: pane.size.width)
            HStack(spacing: 0) {
                repoColumn
                    .frame(width: layout.repoList)
                    .frame(maxHeight: .infinity)
                Divider().background(Palette.line)
                packagesPane(layout)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Repos")
        .alert(
            pendingRemove.map { Self.removeTitle($0.name) } ?? "",
            isPresented: $pendingRemove.isPresent(),
            presenting: pendingRemove
        ) { repo in
            Button("Cancel", role: .cancel) {}
            // Passed the value: dismissing clears the binding.
            Button("Remove", role: .destructive) { Task { await removeRepo(url: repo.url) } }
        } message: { _ in
            Text(Self.removeMessage)
        }
        .task(id: selectedRepo) {
            filter = ""
            store.fetchResult = nil
            guard let url = selectedRepo else { return }
            await loadPackages(url: url, refresh: false)
        }
    }

    // MARK: - Repo column

    private var repoColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            addBar
                .padding(.horizontal, Metrics.columnGutter).padding(.vertical, 10)
            Divider().background(Palette.line)
            if let errorMsg = store.lastError {
                ErrorBanner(
                    message: errorMsg,
                    // Deliberately not "Couldn't add repo": `store.lastError`
                    // is this whole section's one error channel — remove,
                    // load-packages and download all set it too, and so does
                    // an add that landed but whose refresh failed. A title
                    // naming an operation it can't know happened is simply
                    // wrong three times out of four; the message carries the
                    // specifics.
                    title: "Couldn't apply that change",
                    fit: .fullBleed(gutter: Metrics.columnGutter),
                    onDismiss: { store.lastError = nil }
                )
            }
            if store.repos.isEmpty {
                Text(Self.noRepos)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
                    .padding(Metrics.columnGutter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                List(store.repos, selection: $selectedRepo) { repo in
                    repoRow(repo)
                        .tag(repo.id)
                        .contextMenu {
                            Button("Remove…", role: .destructive) {
                                pendingRemove = repo
                            }
                        }
                }
                // Inset, as the Library's other lists are: the sidebar style
                // draws an unfocused selection in a material meant for the
                // window's sidebar, which reads black on this plain background.
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Palette.bg)
    }

    private var addBar: some View {
        HStack(spacing: 6) {
            SearchField(placeholder: "https://apt.repo.url", text: $newRepoURL, onSubmit: addRepo)
            Button("Add", action: addRepo)
                .disabled(newRepoURL.trimmingCharacters(in: .whitespaces).isEmpty || store.isAdding)
            if store.isAdding {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func repoRow(_ repo: RepoRecord) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(repo.name).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
            Text(pluralized(repo.packageCount, "package")).font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Packages pane

    @ViewBuilder
    private func packagesPane(_ layout: Layout) -> some View {
        if let url = selectedRepo {
            VStack(alignment: .leading, spacing: 0) {
                packagesToolbar(url: url)
                    .padding(.horizontal, Metrics.paneGutter).padding(.vertical, 10)
                Divider().background(Palette.line)
                if case let .downloaded(tweak)? = store.fetchResult {
                    DownloadedTweakLine(tweak: tweak)
                }
                packagesContent(layout)
            }
            .background(Palette.bg)
        } else {
            Text("Select a repo to browse its packages.")
                .foregroundStyle(Palette.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.bg)
        }
    }

    static let filterPlaceholder = "Filter packages"

    /// The filter field's least width: its whole placeholder at the field's
    /// font, `AppFont.body`, with the field's glyph, padding and the text
    /// field's own inset around it (`SearchField`).
    static var filterLeast: CGFloat {
        let words = (filterPlaceholder as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        return (words + filterChrome).rounded(.up)
    }

    /// `SearchField`'s width past its text: 10 points of padding a side,
    /// the glyph and the 6 after it, and the text field's inset.
    static let filterChrome: CGFloat = 56

    /// The count's place on the toolbar's one line: a five-digit count's
    /// width at the count's font, whatever it says, so what the toolbar says
    /// never changes which layout it takes.
    static var countSlot: CGFloat {
        ("99999 packages" as NSString).size(withAttributes: [.font: AppFont.monoSmallNSFont]).width.rounded(.up)
    }

    /// The filter field, Refresh and Remove…, and the count, each whole: on
    /// one line where the pane has room for them, else the filter field on
    /// a line of its own, over the rest. Which one depends on the pane's
    /// width alone: on the one line every part asks for a width that doesn't
    /// change with what it says (`countSlot`), and the spinner's place is
    /// kept while it's hidden, so a Download, a Refresh or the filter never
    /// moves the toolbar from one layout to the other, or takes the field
    /// from under the typing.
    private func packagesToolbar(url: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                filterField
                toolbarButtons(url: url)
                busySpinner
                Spacer(minLength: Metrics.controlGap)
                packagesCount(slot: true)
            }
            VStack(alignment: .leading, spacing: Metrics.controlGap) {
                HStack {
                    filterField
                    busySpinner
                }
                HStack {
                    toolbarButtons(url: url)
                    Spacer(minLength: Metrics.controlGap)
                    packagesCount(slot: false)
                }
            }
        }
    }

    private var filterField: some View {
        SearchField(placeholder: Self.filterPlaceholder, text: $filter, onSubmit: {})
            .frame(minWidth: Self.filterLeast, idealWidth: Self.filterLeast, maxWidth: .infinity)
    }

    @ViewBuilder
    private func toolbarButtons(url: String) -> some View {
        Button("Refresh") {
            Task { await loadPackages(url: url, refresh: true) }
        }
        .fixedSize()
        .disabled(store.isRefreshing)
        Button(Self.removeLabel) {
            pendingRemove = store.repos.first { $0.url == url }
        }
        .fixedSize()
        .disabled(store.repos.first { $0.url == url } == nil)
    }

    /// While the packages load or refresh; its place kept, empty, while
    /// they don't.
    private var busySpinner: some View {
        let busy = store.isRefreshing || store.isLoading
        return ProgressView()
            .controlSize(.small)
            .opacity(busy ? 1 : 0)
            .accessibilityHidden(!busy)
    }

    /// How many packages the filter shows, on one line, or what a Download
    /// is doing, cut in its middle with its whole text in its tooltip. In
    /// `countSlot` on the toolbar's one line; on the second line, the count
    /// whole and the status in what's left.
    @ViewBuilder
    private func packagesCount(slot: Bool) -> some View {
        if case let .status(status)? = store.fetchResult {
            let line = Text(status).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(status)
            if slot {
                line.frame(width: Self.countSlot, alignment: .trailing)
            } else {
                line
            }
        } else {
            let line = Text(pluralized(filteredPackages.count, "package"))
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1)
            if slot {
                line.frame(width: Self.countSlot, alignment: .trailing)
            } else {
                line.fixedSize()
            }
        }
    }

    @ViewBuilder
    private func packagesContent(_ layout: Layout) -> some View {
        if filteredPackages.isEmpty {
            Text(store.isLoading || store.isRefreshing ? "Loading…" : "No packages.")
                .font(AppFont.body)
                .foregroundStyle(Palette.textDim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            packageTable(layout)
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .background(Palette.bg)
        }
    }

    /// The package table, with Section where the pane has room for it
    /// (`Layout.showsSection`) and without it in a narrower pane. Two
    /// tables, as a column can come and go inside one only from macOS 14.4:
    /// crossing `sectionHidesBelow` swaps one for the other.
    @ViewBuilder
    private func packageTable(_ layout: Layout) -> some View {
        if layout.showsSection {
            Table(filteredPackages) {
                TableColumn("Package", content: packageCell)
                TableColumn("Version", content: versionCell)
                    .width(layout.version)
                TableColumn("Section", content: sectionCell)
                    .width(layout.section)
                // Titled, as Canister's Fetch is: an empty header is a sort
                // button VoiceOver can't name.
                TableColumn("Download", content: downloadCell)
                    .width(layout.download)
            }
        } else {
            // Package starts narrower here (`packageNarrowStart`) and takes
            // the rest, as it does beside Section.
            Table(filteredPackages) {
                TableColumn("Package", content: packageCell)
                    .width(ideal: Self.packageNarrowStart)
                TableColumn("Version", content: versionCell)
                    .width(layout.version)
                TableColumn("Download", content: downloadCell)
                    .width(layout.download)
            }
        }
    }

    // The name takes the shortfall: one line, cut at its end, whole in its
    // tooltip. The ID under it is cut in its middle, as a bundle ID is
    // elsewhere, and whole in its tooltip too.
    private func packageCell(_ pkg: RepoPackage) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pkg.name).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(pkg.name)
            Text(pkg.packageId).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(pkg.packageId)
        }
    }

    // Version and Section can narrow (`Layout.narrowest`): one line each,
    // whole in the tooltip.
    private func versionCell(_ pkg: RepoPackage) -> some View {
        Text(pkg.version).font(AppFont.mono).foregroundStyle(Palette.textMuted)
            .lineLimit(1)
            .help(pkg.version)
    }

    private func sectionCell(_ pkg: RepoPackage) -> some View {
        TagChip(label: pkg.section.isEmpty ? "—" : pkg.section)
            .lineLimit(1)
            .help(pkg.section)
    }

    @ViewBuilder
    private func downloadCell(_ pkg: RepoPackage) -> some View {
        if let file = DownloadedMark.filename(
            packageId: pkg.packageId, version: pkg.version, in: downloadedFilenames
        ) {
            DownloadedMark(filename: file)
        } else {
            Button("Download") {
                Task { await download(pkg) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var filteredPackages: [RepoPackage] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.packages }
        return store.packages.filter {
            $0.name.lowercased().contains(q) || $0.packageId.lowercased().contains(q)
        }
    }

    // MARK: - Widths

    /// The repo list's width and the package table's Version, Section and
    /// Download columns, in a pane of a given width, and whether Section
    /// shows. Package, the name, is the one column that isn't fixed: it
    /// takes the rest of the table, so the table looks the same however the
    /// window got to its width.
    struct Layout: Equatable {
        var repoList: CGFloat
        var version: CGFloat
        /// Section's width where it shows.
        var section: CGFloat
        var download: CGFloat
        /// False in a pane narrower than `sectionHidesBelow`.
        var showsSection = true

        /// Every width while Package keeps `packageWidth` beside them.
        static let roomy = Layout(repoList: 280, version: 80, section: 110, download: 96)

        /// The least each gives. The repo list keeps the add field's
        /// placeholder whole, Download its button (72 points) and its
        /// header, Section a section like Utilities, and Version a version
        /// like 1.2.3-1.
        static let narrowest = Layout(repoList: 240, version: 56, section: 70, download: 80)
    }

    /// What Package keeps before the others give: about fifteen characters
    /// of a name. Package starts at 100 (`packageFloor`), so a table a few
    /// points narrower than planned (another macOS's spacing, say) narrows
    /// Package and doesn't scroll sideways.
    static let packageWidth: CGFloat = 110

    /// The least Package gets beside Section: 100, where SwiftUI starts a
    /// column given no width.
    static let packageFloor: CGFloat = 100

    /// The narrowest pane that shows Section, 630 points: the repo list,
    /// Version, Section and Download at their least (`Layout.narrowest`) and
    /// Package at its floor, `packageFloor`. The default window's 640, and a
    /// sidebar dragged a few points past its usual 260, keep Section.
    /// Measured 2026-12-10: at 630 the rows are 389 points wide in a
    /// 389-point table with Package at 100; from 631 to 639 Package takes
    /// 101 to 109 and the rest is as at 640, opened there or resized there a
    /// point at a time; at 629, with Section, Package dropped to 85. In a
    /// narrower pane, such as 540 beside the sidebar at its widest, Section
    /// hides and nothing else does.
    static let sectionHidesBelow: CGFloat = Layout.narrowest.repoList + 1
        + Metrics.insetTableChrome(columns: 4) + packageFloor
        + Layout.narrowest.version + Layout.narrowest.section + Layout.narrowest.download

    /// Where Package starts in the table without Section, before it takes
    /// the rest: 10 points under the 97 it gets in the narrowest pane, 540
    /// (the repo list 240, Version 56, Download 80), for the same slack as
    /// beside Section. Started at 100, Package measured 85 there, short of
    /// the 97 the table has for it.
    static let packageNarrowStart: CGFloat = 87

    /// `Layout.roomy` while there's room for it and `packageWidth`. In a
    /// narrower pane the shortfall comes from the repo list, then the room
    /// beside Download's button, then Section, then Version, each down to
    /// `Layout.narrowest`; Package takes what's left, and truncates. Below
    /// `sectionHidesBelow` Section hides, and Package takes its room too.
    static func layout(paneWidth: CGFloat) -> Layout {
        var layout = Layout.roomy
        let taken = layout.repoList + 1 + Metrics.insetTableChrome(columns: 4)
            + layout.version + layout.section + layout.download
        var shortfall = max(0, packageWidth - (paneWidth - taken))
        let order: [WritableKeyPath<Layout, CGFloat>] = [\.repoList, \.download, \.section, \.version]
        for width in order {
            let given = min(shortfall, layout[keyPath: width] - Layout.narrowest[keyPath: width])
            layout[keyPath: width] -= given
            shortfall -= given
        }
        layout.showsSection = paneWidth >= sectionHidesBelow
        return layout
    }

    // MARK: - Actions

    private func addRepo() {
        let url = newRepoURL
        Task {
            store.lastError = nil
            do {
                try await store.addRepo(url: url)
                newRepoURL = ""
            } catch {
                store.lastError = error.localizedDescription
            }
        }
    }

    private func removeRepo(url: String) async {
        store.lastError = nil
        do {
            try await store.removeRepo(url: url)
            if selectedRepo == url { selectedRepo = nil }
        } catch {
            store.lastError = error.localizedDescription
        }
    }

    private func loadPackages(url: String, refresh: Bool) async {
        store.lastError = nil
        do {
            _ = try await store.loadPackages(repoURL: url, refresh: refresh)
        } catch is CancellationError {
            // superseded by a newer selection — ignore
        } catch {
            store.lastError = error.localizedDescription
        }
    }

    private func download(_ pkg: RepoPackage) async {
        store.lastError = nil
        do {
            try await store.download(pkg)
        } catch {
            store.lastError = error.localizedDescription
        }
    }
}
