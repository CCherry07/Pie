//
//  SidebarView.swift
//  PiCode
//
//  Projects and their Pi sessions.
//
//  The sidebar reads Pi's session directory; it never edits a session file.
//  Renaming goes through Pi's own `set_session_name` so the file stays Pi's, and
//  deleting is a separate, confirmed action. Pin/hide state is PiCode-only and
//  lives in app preferences.
//

import Foundation
import SwiftUI

/// Sidebar row metrics and colours.
///
/// A project and its chats are the same rank of information, so they share one
/// text size, one weight and one colour. That has to be an explicit size:
/// semantic styles do not line up here (macOS puts `.callout` and `.body` at the
/// same 13pt while a section header at `.caption` is smaller).
enum SidebarStyle {
    /// One size for a project and for every chat under it — the app's one reading
    /// size (`Typography.baseSize`). 13pt regular: a menu of names, not a document,
    /// and nothing in it is a heading.
    static let rowFont = Typography.body
    /// Project and chat names sit slightly below full label ink so the sidebar
    /// stays quieter than the active conversation without becoming secondary.
    static let rowTextOpacity = 0.94
    /// Inset for the sidebar's highlight shapes and trailing controls. Leading
    /// row glyphs use `trafficLightColumn` so they align with the window.
    static let sidebarMargin: CGFloat = 10
    /// The close traffic light's horizontal column in the compact title bar.
    /// Sidebar glyphs and standalone labels share this mark so every line starts
    /// on the same vertical axis as the window controls above it.
    static let trafficLightColumn: CGFloat = 20
    /// Slightly larger than the text, the way a Finder folder glyph sits next to
    /// its name. Fixed width *and* height so the glyph cannot make a project row
    /// taller than a chat row — the two must keep the same vertical rhythm.
    static let projectIconSize: CGFloat = 11
    /// How far left of its row the project glyph is drawn. The list style insets
    /// rows about 19pt from the sidebar edge while the search field sits at 10, so
    /// the glyph is shifted by the difference to line up with the field; 9pt puts
    /// its ink exactly on the field's edge. The shift is drawing-only, which leaves
    /// the project name (and therefore every chat title under it) exactly where it
    /// was.
    static let projectIconShift: CGFloat = 9
    /// …and then back to the right until its leading edge meets the close traffic
    /// light above it. Drawing-only too, so the label does not move. Measured, not
    /// derived:
    /// `run-sidebar-align.sh` fails if the glyph's ink is not
    /// `sidebarMargin + projectIconRightShift` from the sidebar's edge.
    static var projectIconRightShift: CGFloat { trafficLightColumn - sidebarMargin }
    /// What `.offset(x:)` actually applies. One name for the drawn position, so the
    /// view and the harness cannot disagree about which number is in force.
    static var projectIconOffset: CGFloat { projectIconShift - projectIconRightShift }
    /// Gap between the folder glyph and the project name.
    static let iconTextSpacing: CGFloat = 14
    /// Not a metric, but the rule the two below encode: **no row carries vertical
    /// margin**. One chat sits as far below the previous chat as below a project,
    /// and a project sits as far below the chat above it as a chat does. The rhythm
    /// is the list's, and the folder glyph — not air — is what says where one
    /// project's chats end and the next one begins. (A 12pt `projectTopMargin` used
    /// to sit here; it made a project read as a heading, and it is gone. Do not
    /// bring it back as padding: `listRowBackground` fills the row's cell, so
    /// padding a row also makes its highlight taller.) The one place air is allowed
    /// is above a group heading — a label, not a row, and the only thing in the
    /// column that is meant to stand apart from the list's pitch.
    static let rowHighlightInset: CGFloat = sidebarMargin
    /// The fill of a highlighted row — the *only* one. Hover and the active row are
    /// the same neutral grey: the pointer and the selection are the same statement
    /// ("this is the row you mean"), so they do not need two colours, and a grey
    /// rather than `accentColor` means the highlight does not change colour when the
    /// window loses focus. Add `SidebarStyle.rowHighlightFill` to `.clear`, never a
    /// new literal.
    static let rowHighlightFill = AppTheme.sidebarRowHighlight
    /// The highlight pill's corners. Shared by both row types through
    /// `sidebarRow(fill:)`, so a project's pill and a chat's cannot be two shapes.
    static let rowHighlightRadius: CGFloat = 9
    /// Inner leading padding inside the highlight pill so leading icons land on
    /// `trafficLightColumn` (`rowHighlightInset + rowContentLeading == trafficLightColumn`).
    static var rowContentLeading: CGFloat { trafficLightColumn - rowHighlightInset }
    /// Resting trailing padding inside the highlight pill, symmetric with leading.
    static let rowContentTrailing: CGFloat = 10
    /// Trailing inset for hover action controls inside the highlight pill.
    static let rowTrailingActionInset: CGFloat = 6
    /// The floor under a row's content, kept for reference metrics.
    static let rowMinHeight: CGFloat = 23
    /// Exact painted & interactive height of every sidebar row pill. Together with
    /// `rowPillVerticalInset` (1pt top + 1pt bottom), every row sits on a uniform
    /// 32pt vertical pitch with a 2pt gap between touching highlights, and the
    /// clickable button, `.onHover` region, and visual pill share identical bounds.
    static let rowPillHeight: CGFloat = 30
    /// 1pt outer vertical margin on each side of a pill (2pt gap between rows).
    static let rowPillVerticalInset: CGFloat = 1
    /// Air above a group heading ("Pinned", "Projects"). A heading has to read as
    /// the start of a group, and air is the only thing that can say that without a
    /// rule or a weight; 24pt is enough to break the list's pitch and leave the
    /// rows themselves untouched. This is the one air the sidebar allows.
    static let sectionLabelTopPadding: CGFloat = 12
    /// Air below a group heading: none, the same as between two chats. The label is
    /// a row like any other on its bottom side, so the first project under it keeps
    /// the list's own pitch rather than inheriting a second margin from its heading.
    static let sectionLabelBottomPadding: CGFloat = 4
    /// How many rows a group draws before the rest go behind a "Show more…": a
    /// project's chats, and the projects under one heading. Ten rows is a screenful
    /// at the sidebar's own pitch — enough to see the shape of a project without
    /// the column turning into a directory listing, and the rest is one click away
    /// rather than gone. Both lists are already sorted newest-first
    /// (`AppState.sort`), so the ten a group draws are its ten most recent.
    static let visibleRowLimit = 10
    /// Secondary and empty-state text. Regular weight, like everything else in this
    /// menu: there is no bold, medium or semibold type anywhere in it, and the
    /// semantic styles are avoided here because they drag a weight along with their
    /// size. `run-sidebar-align.sh` fails on a heavier weight appearing in this
    /// file.
    static let captionFont = Font.system(size: 11, weight: .regular)
    static let messageFont = Typography.body
    /// How far a chat title is inset from the row's leading edge so it starts where
    /// its project's *name* starts rather than under the folder glyph. Exact because
    /// a project is a row like a chat is, so both get the same leading inset (a
    /// `Section` header does not: it sits two points further left, which is why this
    /// used to need a correction). A chat supplies it with its leading mark slot —
    /// `projectIconSize` plus `iconTextSpacing` — and the empty-state line uses the
    /// number directly. `Tools/SmokeTest/run-sidebar-align.sh` measures it.
    static var titleIndent: CGFloat { projectIconSize + iconTextSpacing }

    /// The square a row's trailing action icon draws in.
    static let topBarButtonSize: CGFloat = 22
    /// The ink of a row's trailing controls while the pointer is on the row but
    /// not yet on the control: primary at just over half, so the glyph reads as
    /// something to aim at on the sidebar surface instead of as state.
    /// Hovering the control itself lifts it to full.
    ///
    /// An `opacity` on the control rather than a colour inside its label, for two
    /// measured reasons (§10): a `borderlessButton` menu snapshots its label as a
    /// template image, so a colour set on the image is discarded, and a literal
    /// `NSColor` there resolves against whichever appearance the body is
    /// evaluated in — which is how these glyphs came out black on a dark sidebar.
    static let actionIdleOpacity = 0.55
}

/// The highlight pill behind a sidebar row. Every row paints it through here, so a
/// project's highlight and a chat's can only differ in colour — which is the point:
/// the two are the same rank of information and must hover alike.
///
/// The background pill, the `Button` hit area (`.sidebarRowHitArea`), `.onHover`,
/// and `.contextMenu` all share this exact `RoundedRectangle` frame (`rowPillHeight`
/// tall, full width inside `.sidebarRowOuterPadding()`), so the clickable region
/// and painted highlight match pixel-for-pixel on every edge.
struct SidebarRowChrome: ViewModifier {
    var fill: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SidebarStyle.rowHighlightRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowPillHeight, alignment: .leading)
            .background(shape.fill(fill))
            .contentShape(shape)
            .pointerStyle(.link)
    }
}

extension View {
    /// Expands a sidebar row's `Button` label to fill the entire highlight pill so
    /// clicking any pixel inside the pill triggers the row action.
    func sidebarRowHitArea(
        leading: CGFloat = SidebarStyle.rowContentLeading,
        trailing: CGFloat = SidebarStyle.rowContentTrailing
    ) -> some View {
        self
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowPillHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: SidebarStyle.rowHighlightRadius, style: .continuous))
    }

    /// Give a sidebar row its highlight: `SidebarStyle.rowHighlightFill` while it is
    /// hovered or active, `.clear` otherwise. See `SidebarRowChrome`.
    func sidebarRow(fill: Color) -> some View {
        modifier(SidebarRowChrome(fill: fill))
    }

    /// Outer horizontal margin and 1pt vertical gap around a sidebar row pill.
    /// Apply *after* `.onHover` / `.contextMenu` so hover, click, and painted pill
    /// all share identical bounds.
    func sidebarRowOuterPadding() -> some View {
        self
            .padding(.horizontal, SidebarStyle.rowHighlightInset)
            .padding(.vertical, SidebarStyle.rowPillVerticalInset)
    }
}

/// Which sidebar row the pointer is on — one value for the whole list.
///
/// Per-row hover token box so moving the pointer across the sidebar invalidates
/// ONLY the previously hovered row and the newly hovered row (O(1), 2 rows)
/// instead of every visible row in the sidebar list (O(V)).
@Observable
@MainActor
final class SidebarRowHoverState {
    var isHovering = false
}

/// Coordinates single-active-row hover across the sidebar without O(V) fan-out.
/// Entering any row immediately clears the previous row's box so menus and list
/// recycling can never leave a stale highlight behind.
@MainActor
@Observable
final class SidebarHover {
    @ObservationIgnored private var activeID: String?
    @ObservationIgnored private var boxes: [String: SidebarRowHoverState] = [:]

    func box(for id: String) -> SidebarRowHoverState {
        if let existing = boxes[id] { return existing }
        let created = SidebarRowHoverState()
        created.isHovering = (activeID == id)
        boxes[id] = created
        return created
    }

    func release(_ id: String) {
        if activeID == id { activeID = nil }
        boxes.removeValue(forKey: id)
    }

    func set(_ id: String, hovering: Bool) {
        if hovering {
            guard activeID != id else { return }
            if let old = activeID {
                boxes[old]?.isHovering = false
            }
            activeID = id
            box(for: id).isHovering = true
        } else if activeID == id {
            boxes[id]?.isHovering = false
            activeID = nil
        }
    }

    func clear() {
        if let old = activeID {
            boxes[old]?.isHovering = false
            activeID = nil
        }
    }
}

/// Per-row selection box so clicking a chat row invalidates ONLY the previously
/// selected row and the newly selected row (O(1), 2 rows) instead of re-evaluating
/// `SidebarView.body` and rebuilding every project's `SessionBranchTree`.
@Observable
@MainActor
final class SidebarRowSelectionState {
    var isSelected = false
}

@MainActor
@Observable
final class SidebarSelection {
    @ObservationIgnored private var selectedKey: String?
    @ObservationIgnored private var boxes: [String: SidebarRowSelectionState] = [:]

    func box(for key: String) -> SidebarRowSelectionState {
        if let existing = boxes[key] { return existing }
        let created = SidebarRowSelectionState()
        created.isSelected = (selectedKey == key)
        boxes[key] = created
        return created
    }

    func update(selectedKey nextKey: String?) {
        guard selectedKey != nextKey else { return }
        if let old = selectedKey {
            boxes[old]?.isSelected = false
        }
        selectedKey = nextKey
        if let nextKey {
            boxes[nextKey]?.isSelected = true
        }
        if boxes.count > 1_024 {
            let kept = selectedKey
            boxes = boxes.filter { $0.key == kept }
        }
    }
}

struct SidebarView: View {
    @Bindable var state: AppState
    @State private var hover = SidebarHover()
    @State private var selection = SidebarSelection()
    @State private var branchTreeCache = SidebarBranchTreeCache()
    /// Raises the command palette, whose search covers both sessions and
    /// commands. The sheet lives on `RootView`, so the closure is passed down
    /// rather than reached for.
    var onOpenPalette: () -> Void
    /// Presents the window-owned settings modal from the fixed footer row.
    var onOpenSettings: () -> Void

    @State private var isNewChatHovering = false
    @State private var isAddProjectHovering = false
    @State private var isRefreshHovering = false
    /// The projects whose chat lists are past `SidebarStyle.visibleRowLimit`: a
    /// project's list is capped until its own "Show more…" is clicked, and folding
    /// the project drops it from here again, so reopening one shows the first ten
    /// chats the way it did before. See the `onChange` on `list`.
    @State private var expandedChatLists: Set<String> = []
    /// The two project headings, capped the same way. They have no fold to be
    /// reset by, so once a heading is opened it stays open for the session.
    @State private var showsAllProjects = false
    @State private var showsAllPinnedProjects = false
    /// Whether each group is folded to just its heading. Remembered across launches.
    @AppStorage("sidebar.pinnedCollapsed") private var isPinnedCollapsed = false
    @AppStorage("sidebar.projectsCollapsed") private var isProjectsCollapsed = false
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        return VStack(spacing: 0) {
            SidebarHeader(state: state, onOpenPalette: onOpenPalette)
            if state.phase.isReady {
                list
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        SidebarFooterBar(state: state, onOpenSettings: onOpenSettings)
                    }
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Indexing sessions…")
                        .font(SidebarStyle.messageFont)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    SidebarFooterBar(state: state, onOpenSettings: onOpenSettings)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: { url in
                var isDirectory = ObjCBool(false)
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }) else { return false }
            Task { await state.addProject(path: folder.path) }
            return true
        }
    }

    // MARK: - New chat

    /// *New chat* is a row in the list, not a bar above it: it is drawn with the
    /// same glyph size, spacing and highlight as a project, and sits in the same
    /// column, so it reads as the first place in the list rather than as chrome.
    ///
    /// The search *field* that used to live in a bar here is gone. A field filtered
    /// the list in place, which meant finding an older chat depended on a list that
    /// had already changed under you, and the prompt text Pi indexed was not
    /// searched at all. The palette searches the whole index — project names,
    /// session names and prompt/response text — so search is now a single icon in
    /// the titlebar row (`searchButton`).
    private var newChatRow: some View {
        Button {
            Task { await state.newChatInCurrentProject() }
        } label: {
            HStack(spacing: SidebarStyle.iconTextSpacing) {
                HugeIcon(name: "add-01")
                    .font(.system(size: SidebarStyle.projectIconSize + 2, weight: .regular))
                    .frame(width: SidebarStyle.projectIconSize,
                           height: SidebarStyle.projectIconSize,
                           alignment: .leading)
                Text("New chat")
                    .font(SidebarStyle.rowFont)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .sidebarRowHitArea()
        }
        .buttonStyle(.plain)
        .sidebarRow(fill: isNewChatHovering ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { isNewChatHovering = $0 }
        .help("Start a chat in the current project (⌘N)")
        .sidebarRowOuterPadding()
    }

    // MARK: - List

    private var list: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                newChatRow
                SidebarActiveSessionsGroup(state: state)
                // Pinned projects get their own group above the rest, and only when
                // there is one: an empty "Pinned" heading would be a section that says
                // nothing. Projects keep one heading of their own either way. Each
                // heading draws `SidebarStyle.visibleRowLimit` projects — the list is
                // sorted newest-first, so those are the ten most recently worked in —
                // and puts the rest behind one "Show more…" row.
                if !state.projects.isEmpty {
                    let partitioned = partitionedProjects
                    if !partitioned.pinned.isEmpty {
                        let pinned = capped(partitioned.pinned, showingAll: showsAllPinnedProjects)
                        sectionLabel(
                            L10n.string("Pinned"),
                            showHelp: "Show Pinned",
                            hideHelp: "Hide Pinned",
                            isCollapsed: $isPinnedCollapsed
                        )
                        if !isPinnedCollapsed {
                            ForEach(pinned.rows) { project in
                                ProjectRow(state: state, project: project, showsPin: false)
                                chats(of: project)
                            }
                        }
                        if pinned.hidden > 0 && !isPinnedCollapsed {
                            ShowMoreRow(hiddenCount: pinned.hidden, noun: .projects) {
                                showsAllPinnedProjects = true
                            }
                        }
                    }
                    let rest = capped(partitioned.unpinned, showingAll: showsAllProjects)
                    projectsSectionLabel
                    if !isProjectsCollapsed {
                        ForEach(rest.rows) { project in
                            ProjectRow(state: state, project: project)
                            chats(of: project)
                        }
                    }
                    if rest.hidden > 0 && !isProjectsCollapsed {
                        ShowMoreRow(hiddenCount: rest.hidden, noun: .projects) {
                            showsAllProjects = true
                        }
                    }
                }
                SidebarRemoteHostsGroup(state: state)
            }
            .padding(.top, 2)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A fold forgets the expansion, so clicking a project away and back shows
        // its first ten chats again — the fold is what says "not now" to the whole
        // group, including the part that was opened. Read from the expanded set
        // rather than from the click, so every way of folding a project resets it
        // the same way.
        .onChange(of: state.expandedProjects) { _, expanded in
            expandedChatLists.formIntersection(expanded)
        }
        .environment(hover)
        .environment(selection)
        .background(SidebarSelectionSync(state: state, selection: selection))
        // Leaving the list, or the list changing under a still pointer (scroll,
        // fold, a deleted row), drops the highlight instead of trusting every row
        // to have seen its own exit.
        .onHover { if !$0 { hover.clear() } }
        .modifier(ClearHoverOnScroll(hover: hover))
        .overlay {
            if state.projects.isEmpty {
                VStack(spacing: 8) {
                    HugeIcon(name: "folder-02", size: 26)
                        .foregroundStyle(.tertiary)
                    Text("No projects yet")
                        .font(SidebarStyle.messageFont)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("New Project…") { state.run(.createProject) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .pointerStyle(.link)
                        Button("Open Project Folder…") { Task { await state.addProject() } }
                            .controlSize(.small)
                            .pointerStyle(.link)
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: - Group headings

    /// Partitions projects into Pinned and Projects in a single pass for the active
    /// harness instead of filtering `state.projects` twice per body evaluation.
    private var partitionedProjects: (pinned: [ProjectGroup], unpinned: [ProjectGroup]) {
        let harnessID = state.preferences.defaultHarnessID
        var pinned: [ProjectGroup] = []
        var unpinned: [ProjectGroup] = []
        pinned.reserveCapacity(state.projects.count)
        unpinned.reserveCapacity(state.projects.count)
        for raw in state.projects {
            var project = raw
            project.sessions = raw.sessions.filter { $0.harnessID == harnessID }
            if project.isPinned {
                pinned.append(project)
            } else {
                unpinned.append(project)
            }
        }
        return (pinned, unpinned)
    }

    /// A group heading, drawn as a row rather than a `Section` header: the sidebar
    /// list style turns those into a collapsible group with a chevron, and these
    /// groups do not fold. It stands on the project glyph's own mark — the same
    /// `projectIconOffset` every row's leading slot uses — so it labels the folder
    /// column rather than the names beside it. At the row size and dimmed, it is a
    /// quiet label and not a heading; it takes air above and none below, so the
    /// first project under it keeps the list's own pitch, the same as between two
    /// chats.
    private func sectionLabel(
        _ title: String,
        showHelp: LocalizedStringKey,
        hideHelp: LocalizedStringKey,
        isCollapsed: Binding<Bool>
    ) -> some View {
        collapseToggle(
            title,
            showHelp: showHelp,
            hideHelp: hideHelp,
            isCollapsed: isCollapsed
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, SidebarStyle.trafficLightColumn)
        .padding(.trailing, SidebarStyle.rowHighlightInset + SidebarStyle.rowTrailingActionInset)
        .padding(.top, SidebarStyle.sectionLabelTopPadding)
        .padding(.bottom, SidebarStyle.sectionLabelBottomPadding)
    }

    /// The heading text with a chevron; clicking it folds or unfolds its group.
    private func collapseToggle(
        _ title: String,
        showHelp: LocalizedStringKey,
        hideHelp: LocalizedStringKey,
        isCollapsed: Binding<Bool>
    ) -> some View {
        Button {
            isCollapsed.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(isCollapsed.wrappedValue ? 0 : 90))
            }
            .font(SidebarStyle.rowFont)
            .fontWeight(.regular)
            .foregroundStyle(.secondary)
            .opacity(0.90)
            .padding(.trailing, 4)
            .frame(minHeight: 22, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(isCollapsed.wrappedValue
            ? L10n.string("\(title), collapsed")
            : L10n.string("\(title), expanded"))
        .help(isCollapsed.wrappedValue ? showHelp : hideHelp)
    }

    /// The refresh action belongs to the project collection, so it sits at the
    /// trailing end of that collection's label instead of occupying a footer row.
    private var projectsSectionLabel: some View {
        HStack(spacing: 2) {
            collapseToggle(
                L10n.string("Projects"),
                showHelp: "Show Projects",
                hideHelp: "Hide Projects",
                isCollapsed: $isProjectsCollapsed
            )

            Spacer(minLength: 0)

            if state.isIndexing {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            }

            Menu {
                Button {
                    state.run(.createProject)
                } label: {
                    Label("New Project…", huge: "folder-add")
                }
                Button {
                    state.run(.createWorkspace)
                } label: {
                    Label("New Multi-Repo Workspace…", huge: "package")
                }
                Button {
                    state.run(.addProject)
                } label: {
                    Label("Open Project Folder…", huge: "folder-02")
                }
            } label: {
                Text(hugeIconImage("add-01"))
                    .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                    .frame(width: SidebarStyle.topBarButtonSize, height: SidebarStyle.topBarButtonSize)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.primary)
            .opacity(isAddProjectHovering ? 1 : SidebarStyle.actionIdleOpacity)
            .onHover { isAddProjectHovering = $0 }
            .pointerStyle(.link)
            .help("New or open project (⇧⌘N / ⇧⌘O)")
            .accessibilityLabel("Add project")

            Button {
                Task { await state.refreshIndex() }
            } label: {
                HugeIcon(name: "refresh")
                    .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                    .frame(width: SidebarStyle.topBarButtonSize, height: SidebarStyle.topBarButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .opacity(isRefreshHovering ? 1 : SidebarStyle.actionIdleOpacity)
            .onHover { isRefreshHovering = $0 }
            .pointerStyle(.link)
            .help("Reload sessions from disk (⌘R)")
            .accessibilityLabel("Reload sessions from disk")
        }
        .padding(.leading, SidebarStyle.trafficLightColumn)
        .padding(.trailing, SidebarStyle.rowHighlightInset + SidebarStyle.rowTrailingActionInset)
        .padding(.top, SidebarStyle.sectionLabelTopPadding)
        .padding(.bottom, SidebarStyle.sectionLabelBottomPadding)
        .frame(maxWidth: .infinity)
    }

    /// The rows belonging to one project.
    ///
    /// These are plain rows rather than a `Section`: the sidebar list style turns
    /// a section into a collapsible group with a disclosure chevron, and a project
    /// is folded by clicking it instead (see `ProjectRow`). Rows also share the
    /// project's leading inset, which is what lets a chat title line up with the
    /// project's name.
    @ViewBuilder
    private func chats(of project: ProjectGroup) -> some View {
        if state.showsChats(of: project) {
            ProjectEphemeralRow(
                state: state,
                projectID: project.id,
                projectPath: project.path,
                persistedSessions: project.sessions
            )
            let tree = branchTreeCache.tree(for: project.id, sessions: project.sessions)
            let shown = capped(tree.roots, showingAll: expandedChatLists.contains(project.id))
            ForEach(shown.rows.flatMap { tree.rows(from: $0) }) { entry in
                SessionRow(
                    state: state,
                    session: entry.session,
                    depth: entry.depth,
                    guides: entry.guides
                )
            }
            if shown.hidden > 0 {
                ShowMoreRow(hiddenCount: shown.hidden, noun: .chats) {
                    expandedChatLists.insert(project.id)
                }
            }
        }
    }

    // MARK: - Helpers

    /// The rows a group draws, and how many are still behind its "Show more…": the
    /// first `SidebarStyle.visibleRowLimit` of a list that is already sorted
    /// newest-first, or all of it once the group has been opened. One rule for a
    /// project's chats and for the projects under a heading, so the two cannot
    /// disagree about what "ten" means or about when the row appears.
    private func capped<T>(_ items: [T], showingAll: Bool) -> (rows: [T], hidden: Int) {
        guard !showingAll, items.count > SidebarStyle.visibleRowLimit else { return (items, 0) }
        let limit = SidebarStyle.visibleRowLimit
        return (Array(items.prefix(limit)), items.count - limit)
    }
}

/// Isolated observer view so `state.selectedSessionKey` updates ONLY the two
/// affected `SessionRow` boxes instead of invalidating `SidebarView.body`.
private struct SidebarSelectionSync: View {
    var state: AppState
    var selection: SidebarSelection

    var body: some View {
        let key = state.selectedSessionKey
        Color.clear
            .onAppear { selection.update(selectedKey: key) }
            .onChange(of: key) { _, next in selection.update(selectedKey: next) }
    }
}

/// Isolated dynamic "Active (N)" section surfaced at the top of the sidebar
/// ONLY when at least one session across any project (including collapsed or
/// capped projects) is running, waiting for approval, failed, or unread-done.
/// Keeps `SidebarView.body` unsubscribed from `state.controllers` while making
/// parallel Worktree/Agent sessions impossible to lose behind collapsed folders.
private struct SidebarActiveSessionsGroup: View {
    @Bindable var state: AppState
    @AppStorage("sidebar.activeCollapsed") private var isCollapsed = false

    var body: some View {
        let entries = state.activeSidebarEntries
        if !entries.isEmpty {
            let title = L10n.string("Active (\(entries.count))")
            Button {
                isCollapsed.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                }
                .font(SidebarStyle.rowFont)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
                .opacity(0.90)
                .padding(.trailing, 4)
                .frame(minHeight: 22, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(isCollapsed
                ? L10n.string("\(title), collapsed")
                : L10n.string("\(title), expanded"))
            .help(isCollapsed ? "Show Active" : "Hide Active")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, SidebarStyle.trafficLightColumn)
            .padding(.trailing, SidebarStyle.rowHighlightInset + SidebarStyle.rowTrailingActionInset)
            .padding(.top, SidebarStyle.sectionLabelTopPadding)
            .padding(.bottom, SidebarStyle.sectionLabelBottomPadding)

            if !isCollapsed {
                ForEach(entries) { entry in
                    SessionRow(
                        state: state,
                        session: entry.session,
                        isSelected: entry.session.controllerKey == state.selectedSessionKey,
                        isEphemeral: entry.isEphemeral
                    )
                    .id("active::\(entry.id)")
                }
            }
        }
    }
}

/// Isolated leaf view for in-memory new chat rows (and empty-project label)
/// so `SidebarView.body` never subscribes to `state.selectedSessionKey` or
/// `state.controllers`.
private struct ProjectEphemeralRow: View {
    @Bindable var state: AppState
    var projectID: String
    var projectPath: String
    var persistedSessions: [SessionRef]

    var body: some View {
        let ephemerals = state.ephemeralSessions(
            forProjectID: projectID,
            projectPath: projectPath,
            persistedSessions: persistedSessions
        )
        if !ephemerals.isEmpty {
            ForEach(ephemerals) { ephemeral in
                SessionRow(
                    state: state,
                    session: ephemeral,
                    isSelected: ephemeral.controllerKey == state.selectedSessionKey,
                    isEphemeral: true
                )
            }
        } else if persistedSessions.isEmpty {
            Text("No sessions yet")
                .font(SidebarStyle.rowFont)
                .foregroundStyle(.tertiary)
                .padding(.leading, SidebarStyle.trafficLightColumn + SidebarStyle.titleIndent)
                .padding(.trailing, SidebarStyle.trafficLightColumn)
                .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowPillHeight, alignment: .leading)
                .padding(.vertical, SidebarStyle.rowPillVerticalInset)
        }
    }
}

/// Caches per-project `SessionBranchTree` builds keyed by exact `[SessionRef]`
/// so unrelated sidebar refreshes never re-sort or re-link unchanged chat forests.
@MainActor
private final class SidebarBranchTreeCache {
    private struct Entry {
        var sessions: [SessionRef]
        var tree: SessionBranchTree
    }

    private var byProjectPath: [String: Entry] = [:]

    func tree(for projectPath: String, sessions: [SessionRef]) -> SessionBranchTree {
        if let cached = byProjectPath[projectPath], cached.sessions == sessions {
            return cached.tree
        }
        let built = SessionBranchTree(sessions: sessions)
        if byProjectPath.count > 128 {
            byProjectPath.removeAll(keepingCapacity: true)
        }
        byProjectPath[projectPath] = Entry(sessions: sessions, tree: built)
        return built
    }
}

// MARK: - Project row

/// A project, as the first row of its own group of chats.
///
/// It reads exactly like a chat — same size, same weight, same primary colour — so
/// the sidebar is one list of places you have worked, not a hierarchy with a
/// shouted heading on top. The folder glyph and the indent are what say which
/// chats belong to it, and clicking the row folds them away, which is why there is
/// no disclosure chevron: the row itself is the disclosure.
struct ProjectRow: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    /// Whether to draw the pin glyph. A project under the "Pinned" heading is
    /// already in the pin's section, so repeating the glyph there would say the
    /// same thing twice; a project under "Projects" carries it, which is what
    /// makes a pinned project recognisable at a glance.
    var showsPin: Bool = true

    @Environment(SidebarHover.self) private var hover
    @State private var rowToken = UUID().uuidString
    private var isHovering: Bool { hover.box(for: rowToken).isHovering }
    @State private var isNewChatHovering = false
    @State private var isMenuHovering = false

    var body: some View {
        Button {
            state.toggleCollapsed(project: project)
        } label: {
            HStack(spacing: SidebarStyle.iconTextSpacing) {
                HugeIcon(name: project.isWorkspace
                    ? "package"
                    : (state.isCollapsed(project: project) ? "folder-02" : "folder-open"))
                    .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                    // Fixed height as well as width: a taller glyph would make the
                    // row taller than a chat row and change the rhythm below it.
                    .frame(width: SidebarStyle.projectIconSize,
                           height: SidebarStyle.projectIconSize,
                           alignment: .leading)
                Text(project.name)
                    .font(SidebarStyle.rowFont)
                    .lineLimit(1)
                    .opacity(SidebarStyle.rowTextOpacity)
                    .accessibilityAddTraits(.isHeader)
                if project.isMultiRoot {
                    Text(verbatim: "\(project.effectiveRoots.count)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .fixedSize()
                }
                if showsPin && project.isPinned {
                    HugeIcon(name: "bookmark-02")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            // The two trailing controls are drawn only while the pointer is on
            // the row, so the room they need is reserved only then: a quiet
            // project's name (and its pin) run to the row's own trailing edge
            // instead of stopping a two-button gap short of it. See `SessionRow`.
            .sidebarRowHitArea(
                trailing: isHovering
                    ? SidebarStyle.topBarButtonSize * 2 + SidebarStyle.rowTrailingActionInset
                    : SidebarStyle.rowContentTrailing
            )
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if isHovering {
                HStack(spacing: 0) {
                    Menu {
                        ProjectRowMenu(state: state, project: project)
                    } label: {
                        // `Text(Image(…))`, not a bare `Image`: keeps the glyph
                        // crisply rendered across AppKit menu button snapshots.
                        Text(hugeIconImage("more-horizontal"))
                            .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                            .frame(
                                width: SidebarStyle.topBarButtonSize,
                                height: SidebarStyle.rowPillHeight
                            )
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(.primary)
                    .opacity(isMenuHovering ? 1 : SidebarStyle.actionIdleOpacity)
                    .onHover { isMenuHovering = $0 }
                    .pointerStyle(.link)
                    .help("Project actions")
                    .accessibilityLabel("Project actions for \(project.name)")

                    Button {
                        Task { await state.startNewSession(projectPath: project.id) }
                    } label: {
                        HugeIcon(name: "edit-02")
                            .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                            .frame(
                                width: SidebarStyle.topBarButtonSize,
                                height: SidebarStyle.rowPillHeight
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .opacity(isNewChatHovering ? 1 : SidebarStyle.actionIdleOpacity)
                    .onHover { isNewChatHovering = $0 }
                    .pointerStyle(.link)
                    .help("New chat in \(project.name)")
                    .accessibilityLabel("New chat in \(project.name)")
                }
                .padding(.trailing, SidebarStyle.rowTrailingActionInset)
            }
        }
        // A project is highlighted exactly like a chat: one fill, one shape, one
        // height. See `SidebarRowChrome`.
        .sidebarRow(fill: isHovering ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { hover.set(rowToken, hovering: $0) }
        .onDisappear { hover.release(rowToken) }
        .onChange(of: isHovering) { _, now in
            if !now { isMenuHovering = false; isNewChatHovering = false }
        }
        .accessibilityValue(state.isCollapsed(project: project) ? LocalizedStringKey("chats hidden") : LocalizedStringKey("chats shown"))
        .contextMenu { ProjectRowMenu(state: state, project: project) }
        .help(helpText)
        .sidebarRowOuterPadding()
    }

    private var helpText: String {
        let fold = state.isCollapsed(project: project)
            ? L10n.string("Click to show its chats")
            : L10n.string("Click to hide its chats")
        let chats = project.sessions.count == 1
            ? L10n.string("1 chat")
            : L10n.string("\(project.sessions.count) chats")
        if project.isMultiRoot {
            let rootNames = project.effectiveRoots.map(\.name).joined(separator: ", ")
            return L10n.string("\(project.effectiveRoots.count) folders (\(rootNames)) — \(chats). \(fold).")
        }
        return L10n.string("\(project.displayPath) — \(chats). \(fold).")
    }
}

// MARK: - Session row

struct SessionRow: View {
    @Bindable var state: AppState
    var session: SessionRef
    var isSelected: Bool? = nil
    var isEphemeral: Bool = false
    /// How many branches deep this chat is. A branch is drawn under the chat it
    /// was forked from, indented, with a curved guide on its left.
    var depth: Int = 0
    /// One flag per ancestor level plus this row's own as the last entry: whether
    /// a later sibling at that level still follows (so its line carries on).
    var guides: [Bool] = []

    @Environment(SidebarHover.self) private var hover
    @Environment(SidebarSelection.self) private var selection: SidebarSelection?
    @State private var rowToken = UUID().uuidString
    private var isHovering: Bool { hover.box(for: rowToken).isHovering }
    private var resolvedIsSelected: Bool {
        isSelected ?? (selection?.box(for: session.controllerKey).isSelected ?? false)
    }
    @State private var isMenuHovering = false
    @State private var isTrashHovering = false

    var body: some View {
        Button {
            Task { await state.open(session: session) }
        } label: {
            // The leading slot is a project's own mark, not a chat glyph: it stays
            // empty for a quiet chat so the title lines up with the project's name,
            // and fills with the highest-priority live state dot or spinner.
            // Reserving the slot either way keeps the title from shifting.
            // Active in-memory controllers also show quiet trailing micro-metadata
            // (`+N -M` or relative time) when not hovered.
            HStack(spacing: SidebarStyle.iconTextSpacing) {
                // Leading 11pt attention slot shared with the folder glyph column so
                // titles stay aligned across idle and active sessions.
                // Priority: .needsInput > isRunning > .failed > .unreadDone.
                let attention = state.attention(for: session)
                Group {
                    if attention == .needsInput {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Waiting for input")
                    } else if state.isRunning(session) {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityLabel("Working")
                    } else if attention == .failed {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Failed")
                    } else if attention == .unreadDone {
                        Circle()
                            .fill(AppTheme.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Completed")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: SidebarStyle.projectIconSize,
                       height: SidebarStyle.projectIconSize,
                       alignment: .center)

                // A name too long for the row ends in an ellipsis rather than
                // running to the row's edge and stopping mid-letter: one line is
                // all the row has, so the ellipsis is what says the rest is in
                // the chat itself. It takes the slack before the pin so the pin
                // and the actions stay on the row's trailing edge.
                Text(session.displayName)
                    .font(SidebarStyle.rowFont)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)
                    .opacity(SidebarStyle.rowTextOpacity)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if session.formatVersion == .legacyV3 {
                    Text(verbatim: "v3")
                        .font(SidebarStyle.captionFont)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .accessibilityLabel("Legacy v3 session")
                }

                if session.isWorktreeSession, !isHovering {
                    HugeIcon(name: "git-branch", size: 10)
                        .foregroundStyle(.tertiary)
                        .help(session.worktreeBranch ?? session.cwd.abbreviatingHomeDirectory)
                        .accessibilityLabel(L10n.string("Isolated Git worktree"))
                }

                if session.isPinned {
                    HugeIcon(name: "bookmark-02")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }

                if !isHovering {
                    if let diffSummary = state.diffSummary(for: session) {
                        HStack(spacing: 4) {
                            if diffSummary.additions > 0 {
                                Text(verbatim: "+\(diffSummary.additions)")
                                    .foregroundStyle(AppTheme.diffAddedAccent)
                            }
                            if diffSummary.deletions > 0 {
                                Text(verbatim: "-\(diffSummary.deletions)")
                                    .foregroundStyle(AppTheme.diffRemovedAccent)
                            }
                        }
                        .font(SidebarStyle.captionFont)
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel(L10n.string("+\(diffSummary.additions) additions, -\(diffSummary.deletions) deletions"))
                    } else if isEphemeral {
                        Text("in memory")
                            .font(SidebarStyle.captionFont)
                            .foregroundStyle(.tertiary)
                    } else if state.hasActiveController(for: session) {
                        Text(verbatim: Format.relativeTime(session.updatedAt))
                            .font(SidebarStyle.captionFont)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
            }
            // The actions' room is reserved only while the actions are drawn, so
            // a quiet chat's title — and the pin beside it — reach the row's own
            // trailing edge. See `ProjectRow`.
            .sidebarRowHitArea(
                leading: SidebarStyle.rowContentLeading + CGFloat(depth) * BranchGuides.step,
                trailing: isHovering
                    ? actionWidth + SidebarStyle.rowTrailingActionInset
                    : SidebarStyle.rowContentTrailing
            )
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if isHovering {
                HStack(spacing: 0) {
                    Menu {
                        SessionRowMenu(state: state, session: session, isEphemeral: isEphemeral)
                    } label: {
                        // `Text(Image(…))`, not a bare `Image`: keeps the glyph
                        // crisply rendered across AppKit menu button snapshots.
                        Text(hugeIconImage("more-horizontal"))
                            .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                            .frame(
                                width: SidebarStyle.topBarButtonSize,
                                height: SidebarStyle.rowPillHeight
                            )
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(.primary)
                    .opacity(isMenuHovering ? 1 : SidebarStyle.actionIdleOpacity)
                    .onHover { isMenuHovering = $0 }
                    .pointerStyle(.link)
                    .help("Chat actions")
                    .accessibilityLabel("Chat actions for \(session.displayName)")

                    // The row's own action sits at the trailing edge, in the order a
                    // project row already uses — menu, then the action — so the two row
                    // types put their controls in the same two places. A chat with
                    // nothing on disk has nothing to delete, so the button is absent
                    // rather than disabled: the same condition the menu item uses.
                    if session.filePath != nil {
                        Button {
                            state.sessionPendingDeletion = session
                            state.run(.deleteSession)
                        } label: {
                            HugeIcon(name: "delete-01")
                                .font(.system(size: SidebarStyle.projectIconSize, weight: .regular))
                                .frame(
                                    width: SidebarStyle.topBarButtonSize,
                                    height: SidebarStyle.rowPillHeight
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .opacity(isTrashHovering ? 1 : SidebarStyle.actionIdleOpacity)
                        .onHover { isTrashHovering = $0 }
                        .pointerStyle(.link)
                        .help("Delete this chat")
                        .accessibilityLabel("Delete \(session.displayName)")
                    }
                }
                .padding(.trailing, SidebarStyle.rowTrailingActionInset)
            }
        }
        .sidebarRow(fill: (resolvedIsSelected || isHovering) ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { hover.set(rowToken, hovering: $0) }
        .onDisappear { hover.release(rowToken) }
        .onChange(of: isHovering) { _, now in
            if !now { isMenuHovering = false; isTrashHovering = false }
        }
        .contextMenu {
            SessionRowMenu(state: state, session: session, isEphemeral: isEphemeral)
        }
        .help(helpText)
        .sidebarRowOuterPadding()
        .background(alignment: .leading) {
            if depth > 0 { BranchGuides(guides: guides).allowsHitTesting(false) }
        }
    }

    /// The room the trailing controls take on the row while they are drawn: the
    /// menu, plus the trash button when this chat has a file to delete. One number
    /// the row and its controls both read, so the title cannot be pushed by a
    /// control the row did not reserve for.
    private var actionWidth: CGFloat {
        session.filePath == nil ? SidebarStyle.topBarButtonSize : SidebarStyle.topBarButtonSize * 2
    }

    private var helpText: String {
        let location = session.filePath?.abbreviatingHomeDirectory ?? session.cwd.abbreviatingHomeDirectory
        guard !isEphemeral else { return L10n.string("\(location) — in memory, not on disk yet") }
        let messages = session.messageCount > 0
            ? L10n.string("\(session.messageCount) message(s)")
            : L10n.string("no messages")
        let updated = Format.relativeTime(session.updatedAt)
        return L10n.string("\(location) — \(messages), updated \(updated)")
    }

}

// MARK: - Show more

/// The row that uncovers the rest of a long list: a project's chats, or the
/// projects under a heading.
///
/// It is a row, not a footer. The sidebar has one pitch and one column, and the
/// control that says "there is more of this list" belongs in the list, on the
/// names' own column, reading as the continuation of what is above it — a footer
/// would sit at the bottom of the whole sidebar, which is a different statement
/// about a different thing. It is dimmed because it is not a name, and it lights
/// the same pill every other row lights on hover, which is what says it can be
/// clicked.
struct ShowMoreRow: View {
    enum Noun {
        case projects
        case chats
    }

    /// How many rows are still hidden — what the tooltip counts out.
    var hiddenCount: Int
    /// What is hidden: chats or projects.
    var noun: Noun
    var action: () -> Void

    @Environment(SidebarHover.self) private var hover
    @State private var rowToken = UUID().uuidString
    private var isHovering: Bool { hover.box(for: rowToken).isHovering }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text("Show more…")
                    .font(SidebarStyle.rowFont)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            // The names' column, not the rows': this row continues the list above
            // it, so it has to start where those titles start.
            .sidebarRowHitArea(leading: SidebarStyle.rowContentLeading + SidebarStyle.titleIndent)
        }
        .buttonStyle(.plain)
        .sidebarRow(fill: isHovering ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { hover.set(rowToken, hovering: $0) }
        .onDisappear { hover.release(rowToken) }
        .help(noun == .projects
            ? LocalizedStringKey("Show all \(hiddenCount) more projects")
            : LocalizedStringKey("Show all \(hiddenCount) more chats"))
        .sidebarRowOuterPadding()
    }
}


// MARK: - Branches

/// A project's chats as a forest: a chat whose session header names a
/// `parentSession` that is also in the project hangs under that parent. Pi writes
/// that header when a chat is forked or cloned, so the sidebar needs nothing of
/// its own to know where a branch came from. A parent that is missing (deleted,
/// or in another folder) leaves its child at the top level.
struct SessionBranchTree {
    struct Entry: Identifiable {
        var session: SessionRef
        var depth: Int
        var guides: [Bool]
        var id: String { session.id }
    }

    let roots: [SessionRef]
    private let children: [String: [SessionRef]]

    init(sessions: [SessionRef]) {
        let byPath = Dictionary(sessions.compactMap { s in s.filePath.map { ($0, s.id) } },
                                uniquingKeysWith: { first, _ in first })
        var children: [String: [SessionRef]] = [:]
        var roots: [SessionRef] = []
        for session in sessions {
            if let parent = session.parentSession, parent != session.filePath, byPath[parent] != nil {
                children[parent, default: []].append(session)
            } else {
                roots.append(session)
            }
        }
        // Branches read in the order they were made, under their parent.
        self.children = children.mapValues { $0.sorted { $0.createdAt < $1.createdAt } }
        self.roots = roots
    }

    /// `root` followed by all of its branches, depth first.
    func rows(from root: SessionRef) -> [Entry] {
        var out: [Entry] = []
        var seen: Set<String> = []
        func visit(_ session: SessionRef, depth: Int, guides: [Bool]) {
            guard seen.insert(session.id).inserted else { return }
            out.append(Entry(session: session, depth: depth, guides: guides))
            let kids = session.filePath.flatMap { children[$0] } ?? []
            for (index, kid) in kids.enumerated() {
                visit(kid, depth: depth + 1, guides: guides + [index < kids.count - 1])
            }
        }
        visit(root, depth: 0, guides: [])
        return out
    }
}

/// The curved connector to the left of a branch: a line down from the parent, a
/// rounded elbow into the row, and — while later siblings follow — the line
/// carrying on below.
struct BranchGuides: View {
    /// Horizontal room one level of nesting takes.
    static let step: CGFloat = 16
    var guides: [Bool]

    var body: some View {
        Canvas { context, size in
            let ink = GraphicsContext.Shading.color(.primary.opacity(0.28))
            let style = StrokeStyle(lineWidth: 1, lineCap: .round)
            let mid = size.height / 2
            let radius: CGFloat = 6
            for (level, continues) in guides.enumerated() {
                // Entry `level` is the line one step right of the ancestor's title.
                let x = SidebarStyle.trafficLightColumn + SidebarStyle.titleIndent + 4 + CGFloat(level) * Self.step
                if level == guides.count - 1 {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: mid - radius))
                    path.addQuadCurve(to: CGPoint(x: x + radius, y: mid),
                                      control: CGPoint(x: x, y: mid))
                    path.addLine(to: CGPoint(x: x + Self.step - 4, y: mid))
                    context.stroke(path, with: ink, style: style)
                    if continues {
                        var rest = Path()
                        rest.move(to: CGPoint(x: x, y: mid - radius))
                        rest.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(rest, with: ink, style: style)
                    }
                } else if continues {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: ink, style: style)
                }
            }
        }
    }
}

/// Clears the sidebar highlight while the list scrolls (macOS 15+; earlier systems
/// rely on the list-level exit and on the next row's entry replacing it).
private struct ClearHoverOnScroll: ViewModifier {
    var hover: SidebarHover

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase != .idle { hover.clear() }
            }
        } else {
            content
        }
    }
}

#if DEBUG
#Preview("Sidebar · 简体中文") {
    PreviewHost(state: PreviewFixtures.makeAppState(language: .simplifiedChinese)) { state in
        SidebarView(state: state, onOpenPalette: {}, onOpenSettings: {})
    }
    .frame(width: 280, height: 680)
}

#Preview("Sidebar · English") {
    PreviewHost(state: PreviewFixtures.makeAppState(language: .english)) { state in
        SidebarView(state: state, onOpenPalette: {}, onOpenSettings: {})
    }
    .frame(width: 280, height: 680)
}
#endif
