import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct LibrarySidebar: View {
    private struct RecordingHighlights {
        let selectedID: UUID?
        let keyboardFocusedID: UUID?
    }

    private struct RecordingRowID: Hashable {
        let meetingID: UUID
        let sectionID: String?
        let date: Date

        init(_ meeting: Meeting, sectionID: String?) {
            meetingID = meeting.id
            self.sectionID = sectionID
            date = meeting.date
        }
    }

    private struct RecordingListItem: Identifiable {
        let meeting: Meeting
        let sectionID: String?

        var id: RecordingRowID { RecordingRowID(meeting, sectionID: sectionID) }
    }

#if PISA_TESTS
    @MainActor static var interfaceTestBodyObserver: (() -> Void)?
#endif
    @EnvironmentObject var state: AppState
    @Environment(\.appTextScale) private var textScale
    @Environment(\.showsControlKeyboardFocus) private var showsControlKeyboardFocus
    let dateReference: Date
    var width: CGFloat = 270
    @State private var folderEditor = false
    @State private var editingFolder: MeetingFolder?
    @State private var folderName = ""
    @State private var deletingFolder: MeetingFolder?
    @State private var confirmEmptyTrash = false
    @State private var folderDrag: FolderDrag?
    @GestureState private var folderDragActive = false
    @State private var folderScrollPosition = ScrollPosition()
    @State private var folderContentHeight: CGFloat = 0
    @State private var folderScrollMetrics = FolderScrollMetrics()
    @State private var collapsedSections: Set<String> = []
    private static let folderViewport = "folder-sidebar"
    @FocusState private var recordingsFocused: Bool
    @State private var suppressesRecordingsKeyboardFocus = false
    @State private var librarySearchFocused = false
    var body: some View {
#if PISA_TESTS
        let _ = Self.interfaceTestBodyObserver?()
#endif
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            ScrollView { VStack(spacing: PisaDesign.Spacing.hairline) {
                scope(L("Все записи"), icon: "tray", selected: !state.showingTrash && state.folderFilter == nil && !state.unfiledOnly) { state.openFolder() }
                    .measuredForInterfaceTest(.sidebarAllRecordings)
                scope(L("Без папки"), icon: "doc", selected: state.unfiledOnly && !state.showingTrash, destination: .folder(nil)) {
                    state.openFolder(unfiled: true)
                }
                .measuredForInterfaceTest(.sidebarUnfiled)
                if !state.folders.isEmpty { folderRows }
                scope(L("Новая папка…"), icon: "folder.badge.plus", selected: false) { editingFolder = nil; folderName = ""; folderEditor = true }
                    .disabled(state.demo)
            }.textStyle(PisaDesign.Typography.footnote).padding(.horizontal, PisaDesign.Spacing.content).frame(width: width, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    if height > 0, abs(folderContentHeight - height) > 0.5 { folderContentHeight = height }
                }
            }
            .frame(height: folderListHeight)
            .coordinateSpace(name: Self.folderViewport)
            .scrollPosition($folderScrollPosition)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
                folderScrollMetrics.geometry = geometry
            }
            .scrollEdgeFade(.sidebarTint)
            .task(id: folderScrollDirection) { await scrollDuringFolderDrag() }
            .measuredForInterfaceTest(.sidebarFolders)
            .padding(.top, PisaDesign.Spacing.inline)

            SearchField(title: L("Название, фраза, участник"), text: $state.search, compact: true, isFocused: $librarySearchFocused)
                .measuredForInterfaceTest(.librarySearch)
                .padding(.horizontal, PisaDesign.Spacing.content)
                .padding(.top, PisaDesign.Spacing.related)

            if !state.isScopedFolderSearch, state.showingTrash || !state.search.isEmpty {
                sectionHeader(state.search.isEmpty ? L("КОРЗИНА") : L("НАЙДЕНО"),
                              count: state.searchInProgress ? nil : state.filtered.count)
                    .measuredForInterfaceTest(.sidebarSectionHeading)
                    .padding(.horizontal, PisaDesign.Spacing.content)
                    .padding(.top, PisaDesign.Spacing.related)
                    .padding(.bottom, PisaDesign.Spacing.inline)
            }

            if state.showingTrash, let progress = state.trashPurgeProgress {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    ProgressView(value: Double(progress.completedMeetings), total: Double(max(progress.totalMeetings, 1)))
                        .tint(Color.moss)
                        .measuredForInterfaceTest(.sidebarTrashPurgeProgress)
                    screenText(Lfmt("Очищаем корзину… %lld\u{00a0}из\u{00a0}%lld", Int64(progress.completedMeetings), Int64(progress.totalMeetings)))
                        .textStyle(PisaDesign.Typography.footnote)
                        .foregroundStyle(Color.mutedInk)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .measuredForInterfaceTest(.sidebarTrashPurgeStatus)
                }
                .padding(.horizontal, PisaDesign.Spacing.content)
                .padding(.bottom, PisaDesign.Spacing.inline)
            }

            recordingsList
                .padding(.top, state.isScopedFolderSearch ? PisaDesign.Spacing.related : PisaDesign.Spacing.none)

            trashScopeButton
                .textStyle(PisaDesign.Typography.footnote)
                .popupContextMenu { [NativeActionMenuItem(L("Очистить корзину"), enabled: state.canEmptyTrash) { confirmEmptyTrash = true }] }
                .measuredForInterfaceTest(.sidebarTrash)
                .padding(.horizontal, PisaDesign.Spacing.content)
                .padding(.top, PisaDesign.Spacing.hairline)
                .padding(.bottom, PisaDesign.Spacing.inline)
        }
        .onChange(of: state.search) { _, search in
            if !search.isEmpty { collapsedSections.removeAll() }
        }
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .background(Color.sidebarTint)
        .onChange(of: state.focusLibrarySearchTrigger) { _, _ in
            guard NSApp.keyWindow?.attachedSheet == nil else { return }
            librarySearchFocused = true
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        }
        .sheet(isPresented: $confirmEmptyTrash) {
            ConfirmationSheet(
                title: L("Очистить корзину?"),
                message: L("Все записи и их аудио будут удалены навсегда"),
                actionTitle: L("Очистить корзину"),
                role: .destructive
            ) { state.startEmptyTrash() }
        }
        .sheet(isPresented: $folderEditor) {
            FolderEditor(folder: editingFolder) { name, symbol in state.saveFolder(name, id: editingFolder?.id, symbol: symbol) }
        }
        .sheet(item: $deletingFolder) { folder in
            ConfirmationSheet(
                title: L("Удалить папку?"),
                message: L("Записи останутся в разделе «Без папки»"),
                actionTitle: L("Удалить папку"),
                role: .destructive
            ) { state.removeFolder(folder) }
        }
    }

    private var folderListHeight: CGFloat {
        let maxRows = 6
        let maxRowHeight = ceil(max(PisaDesign.Metrics.navigationRowHeight, PisaDesign.Typography.footnote.size * textScale * 1.35))
            + 2 * PisaDesign.Spacing.inline + PisaDesign.Spacing.hairline
        let maxHeight = CGFloat(maxRows) * maxRowHeight
        if folderContentHeight > 0 {
            return min(maxHeight, folderContentHeight)
        }
        let estimatedRowHeight = ceil(max(PisaDesign.Metrics.navigationRowHeight, PisaDesign.Typography.footnote.size * textScale))
            + 2 * PisaDesign.Spacing.inline
        let count = min(maxRows, state.folders.count + 3)
        return CGFloat(count) * estimatedRowHeight
            + CGFloat(max(0, count - 1)) * PisaDesign.Spacing.hairline
    }

    private struct RecordingsFilterKey: Equatable {
        let folderFilter: UUID?
        let unfiledOnly: Bool
        let showingTrash: Bool
    }

    private var recordingsFilterKey: RecordingsFilterKey {
        RecordingsFilterKey(
            folderFilter: state.folderFilter,
            unfiledOnly: state.unfiledOnly,
            showingTrash: state.showingTrash
        )
    }

    private var keyboardFocusedMeetingID: UUID? {
        guard recordingsFocused,
              showsControlKeyboardFocus,
              !suppressesRecordingsKeyboardFocus,
              !state.searchInProgress else { return nil }
        let rows = keyboardNavigableMeetings
        if let selection = state.selection, rows.contains(where: { $0.id == selection }) {
            return selection
        }
        return rows.first?.id
    }

    private var recordingsList: some View {
        // All sections and rows use the same selection and focus snapshot.
        let highlights = RecordingHighlights(selectedID: state.selection, keyboardFocusedID: keyboardFocusedMeetingID)
        return ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if state.searchInProgress {
                        EmptyView()
                    } else if state.showingTrash {
                        flatMeetings(state.filtered, highlights: highlights)
                    } else if state.isScopedFolderSearch {
                        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                            if !state.filtered.isEmpty || state.otherFolderMatches.isEmpty {
                                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                                    sectionHeader(scopedFolderHeading, count: state.filtered.count)
                                        .measuredForInterfaceTest(.sidebarSectionHeading)
                                    if !state.filtered.isEmpty {
                                        groupedMeetings(state.filtered, highlights: highlights)
                                    }
                                }
                            }
                            if !state.otherFolderMatches.isEmpty {
                                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                                    let heading = sectionHeader(L("В ДРУГИХ ПАПКАХ"), count: state.otherFolderMatches.count)
                                        .measuredForInterfaceTest(.sidebarOtherFoldersHeading)
                                    if state.filtered.isEmpty {
                                        heading.measuredForInterfaceTest(.sidebarSectionHeading)
                                    } else {
                                        heading
                                    }
                                    groupedMeetings(state.otherFolderMatches, highlights: highlights)
                                }
                            }
                        }
                    } else {
                        groupedMeetings(state.filtered, highlights: highlights)
                    }
                }
                .padding(.horizontal, PisaDesign.Spacing.content)
                .frame(width: width, alignment: .leading)
                .background(
                    SidebarScrollResetter(
                        filterKey: recordingsFilterKey,
                        revealToken: state.revealMeetingToken
                    )
                    .allowsHitTesting(false)
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollEdgeFade(.sidebarTint, topElement: .sidebarTopFade, bottomElement: .sidebarBottomFade)
            .measuredForInterfaceTest(.sidebarRecordingsScroll)
            .focusable().focusEffectDisabled().focused($recordingsFocused)
            .onChange(of: recordingsFocused) { _, focused in
                if !focused { suppressesRecordingsKeyboardFocus = false }
            }
            .onMoveCommand { direction in
                let rows = keyboardNavigableMeetings
                guard !state.searchInProgress, !rows.isEmpty, direction == .up || direction == .down else { return }
                let selectedIndex = rows.firstIndex { $0.id == state.selection }
                let next: Int
                if let selectedIndex {
                    next = min(rows.count - 1, max(0, selectedIndex + (direction == .down ? 1 : -1)))
                } else {
                    next = direction == .down ? 0 : rows.count - 1
                }
                let meeting = rows[next]
                state.selectLibraryResult(meeting.id)
                proxy.scrollTo(RecordingRowID(meeting, sectionID: dateSection(for: meeting)?.id))
            }
            .overlay {
                if state.searchInProgress {
                    ProgressView().controlSize(.small)
                } else if state.visibleMeetings.isEmpty && !(state.showingTrash && state.trashPurgeProgress != nil) {
                    screenText(state.showingTrash ? L("Корзина пуста") : L("Записи не найдены"))
                        .textStyle(PisaDesign.Typography.footnote).foregroundStyle(Color.mutedInk)
                }
            }
            .onChange(of: state.revealMeetingToken, initial: true) { _, _ in
                guard let id = state.revealMeetingID,
                      let meeting = state.meetings.first(where: { $0.id == id }) else { return }
                let section = dateSection(for: meeting)
                if let section {
                    collapsedSections.remove(section.id)
                }
                let rowID = RecordingRowID(meeting, sectionID: section?.id)
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(rowID, anchor: .center)
                    }
                }
            }
        }
    }

    private var keyboardNavigableMeetings: [Meeting] {
        guard !collapsedSections.isEmpty, !state.showingTrash else { return state.visibleMeetings }
        return state.visibleMeetings.filter { meeting in
            let section = dateSection(for: meeting)
            return section.map { !collapsedSections.contains($0.id) } ?? true
        }
    }

    private func dateSection(for meeting: Meeting) -> SidebarDateSection? {
        guard !state.showingTrash else { return nil }
        return SidebarDateGrouping.sections(for: [meeting], now: dateReference, calendar: .current).first
    }

    @ViewBuilder
    private func groupedMeetings(_ meetings: [Meeting], highlights: RecordingHighlights) -> some View {
        let sections = SidebarDateGrouping.sections(for: meetings, now: dateReference, calendar: .current)
        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.compact, pinnedViews: [.sectionHeaders]) {
            ForEach(sections) { section in
                Section {
                    if !collapsedSections.contains(section.id) {
                        // Keep the lazy row's identity tied to the date and section it displays.
                        let rows = section.meetings.lazy.map { RecordingListItem(meeting: $0, sectionID: section.id) }
                        ForEach(rows) { row in
                            recordingRow(row.meeting, dateSection: section, highlights: highlights)
                                .id(row.id)
                        }
                    }
                } header: {
                    dateSectionHeader(section)
                        .id(section.id)
                        .measuredForInterfaceTest(.sidebarDateSectionHeading(section.id))
                }
            }
        }
    }

    @ViewBuilder
    private func dateSectionHeader(_ section: SidebarDateSection) -> some View {
        let isCollapsed = collapsedSections.contains(section.id)
        let label = HStack(spacing: PisaDesign.Spacing.inline) {
            if section.isCollapsible {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(PisaDesign.Typography.Icon.small)
                    .frame(width: PisaDesign.Spacing.related, alignment: .leading)
            }
            Eyebrow(section.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: PisaDesign.Spacing.none)
            if isCollapsed {
                screenText("\(section.meetings.count)")
                    .textStyle(PisaDesign.Typography.overline)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .foregroundStyle(Color.mutedInk)
        .padding(.horizontal, PisaDesign.Spacing.none)
        .padding(.top, PisaDesign.Spacing.related)
        .padding(.bottom, PisaDesign.Spacing.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sidebarTint)
        .contentShape(Rectangle())

        if section.isCollapsible {
            Button {
                if isCollapsed { collapsedSections.remove(section.id) }
                else { collapsedSections.insert(section.id) }
            } label: {
                label
            }
            .accessibilityLabel(section.title)
            .accessibilityValue(typographicText(isCollapsed
                ? collapsedSectionAccessibilityValue(count: section.meetings.count)
                : L("Развёрнуто")))
            .shapeAwarePlainButton()
            .measuredForInterfaceTest(.sidebarDateSectionToggle(section.id))
        } else {
            label
        }
    }

    private func collapsedSectionAccessibilityValue(count: Int) -> String {
        if PisaL10n.currentLanguage == .english {
            return count == 1
                ? Lfmt("Свёрнуто, %lld запись", Int64(count))
                : Lfmt("Свёрнуто, %lld записей", Int64(count))
        }
        switch (abs(count) % 100, abs(count) % 10) {
        case (11...14, _):
            return Lfmt("Свёрнуто, %lld записей", Int64(count))
        case (_, 1):
            return Lfmt("Свёрнуто, %lld запись", Int64(count))
        case (_, 2...4):
            return Lfmt("Свёрнуто, %lld записи", Int64(count))
        default:
            return Lfmt("Свёрнуто, %lld записей", Int64(count))
        }
    }

    private func flatMeetings(_ meetings: [Meeting], highlights: RecordingHighlights) -> some View {
        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
            let rows = meetings.lazy.map { RecordingListItem(meeting: $0, sectionID: nil) }
            ForEach(rows) { row in
                recordingRow(row.meeting, highlights: highlights)
                    .id(row.id)
            }
        }
    }

    private struct SidebarScrollResetter<Key: Equatable>: NSViewRepresentable {
        let filterKey: Key
        let revealToken: UUID

        func makeNSView(context: Context) -> NSView {
            NSView(frame: .zero)
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            let coordinator = context.coordinator
            defer {
                coordinator.lastFilterKey = filterKey
                coordinator.lastRevealToken = revealToken
            }
            guard let previousKey = coordinator.lastFilterKey, previousKey != filterKey else { return }
            guard coordinator.lastRevealToken == revealToken else { return }
            coordinator.resetGeneration &+= 1
            let generation = coordinator.resetGeneration
            DispatchQueue.main.async { [weak nsView] in
                guard coordinator.resetGeneration == generation,
                      let settledY = Self.scrollToTop(nsView) else { return }
                // Re-verify once after LazyVStack materializes newly visible top rows and pinned headers,
                // without overriding a larger manual scroll that started afterward.
                DispatchQueue.main.async { [weak nsView] in
                    guard coordinator.resetGeneration == generation else { return }
                    _ = Self.scrollToTop(nsView, onlyIfNear: settledY)
                }
            }
        }

        private static func scrollToTop(_ nsView: NSView?, onlyIfNear expectedY: CGFloat? = nil) -> CGFloat? {
            guard let scrollView = nsView?.enclosingScrollView,
                  let document = scrollView.documentView else { return nil }
            scrollView.layoutSubtreeIfNeeded()
            let clip = scrollView.contentView
            func computeTopY() -> CGFloat {
                document.isFlipped
                    ? document.frame.minY - scrollView.contentInsets.top
                    : max(document.frame.minY, document.frame.maxY - clip.bounds.height + scrollView.contentInsets.top)
            }
            var topY = computeTopY()
            if let expectedY {
                guard abs(clip.bounds.minY - expectedY) <= 80, abs(clip.bounds.minY - topY) > 0.5 else {
                    return clip.bounds.minY
                }
            }
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: topY))
            scrollView.reflectScrolledClipView(clip)
            scrollView.layoutSubtreeIfNeeded()
            topY = computeTopY()
            if abs(clip.bounds.minY - topY) > 0.5 {
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: topY))
                scrollView.reflectScrolledClipView(clip)
            }
            return clip.bounds.minY
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        final class Coordinator {
            var lastFilterKey: Key?
            var lastRevealToken: UUID?
            var resetGeneration = 0
        }
    }

    private final class FolderScrollMetrics {
        var geometry: ScrollGeometry?
        var rowFrames: [UUID: CGRect] = [:]
    }

    private func sectionHeader(_ title: String, count: Int?) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            Eyebrow(title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: PisaDesign.Spacing.none)
            if let count { screenText("\(count)").fixedSize() }
        }
        .textStyle(PisaDesign.Typography.overline)
        .foregroundStyle(Color.mutedInk)
    }

    private var scopedFolderHeading: String {
        if state.unfiledOnly { return L("БЕЗ ПАПКИ") }
        if let name = state.folders.first(where: { $0.id == state.folderFilter })?.name {
            return Lfmt("В «%@»", name.uppercased(with: PisaL10n.currentLocale))
        }
        return L("В ПАПКЕ")
    }

    @ViewBuilder
    private func recordingRow(_ meeting: Meeting, dateSection: SidebarDateSection? = nil,
                              highlights: RecordingHighlights) -> some View {
        let canMove = state.canMove(meeting)
        let canTrash = meeting.deletedAt == nil && state.canTrash(meeting)
        if !state.demo && (canMove || canTrash) {
            recordingCard(meeting, dateSection: dateSection, highlights: highlights).onDrag {
                let provider = NSItemProvider()
                let id = Data(meeting.id.uuidString.utf8)
                let types = [
                    canMove ? RecordingDropDestination.folder(nil).contentType : nil,
                    canTrash ? RecordingDropDestination.trash.contentType : nil
                ].compactMap { $0 }
                for type in types {
                    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
                        completion(id, nil)
                        return nil
                    }
                }
                return provider
            }
        } else {
            recordingCard(meeting, dateSection: dateSection, highlights: highlights)
        }
    }

    private func recordingCard(_ meeting: Meeting, dateSection: SidebarDateSection? = nil,
                               highlights: RecordingHighlights) -> some View {
        let isAutomatic = meeting.hasAutomaticTitle
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            if isAutomatic {
                if let dateSection, dateSection.id == "today" || dateSection.id == "yesterday" {
                    screenText(typographicText(meeting.headingTitle + " · " +
                        SidebarDateGrouping.rowDateLabel(for: meeting, in: dateSection, now: dateReference,
                                                         calendar: .current)))
                        .textStyle(PisaDesign.Typography.caption)
                        .lineLimit(2)
                } else {
                    recordingDate(meeting.date, prefix: meeting.headingTitle + " · ")
                        .textStyle(PisaDesign.Typography.caption)
                }
            } else {
                screenText(meeting.title).textStyle(PisaDesign.Typography.captionMedium)
                    .lineLimit(2).truncationMode(.tail).screenHelp(meeting.title)
            }
            recordingMetadata(meeting, showsDate: !isAutomatic, dateSection: dateSection)
                .textStyle(PisaDesign.Typography.micro).foregroundStyle(Color.mutedInk).lineLimit(1)
            if !state.search.isEmpty, let snippet = state.searchSnippets[meeting.id] {
                screenText(snippet.text, highlighting: state.search)
                    .textStyle(PisaDesign.Typography.micro)
                    .foregroundStyle(Color.mutedInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .measuredForInterfaceTest(.sidebarSearchSnippet(meeting.id))
            }
        }
        .padding(.vertical, PisaDesign.Spacing.related).padding(.horizontal, PisaDesign.Spacing.related)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSelection(highlights.selectedID == meeting.id)
        .overlay {
            if highlights.keyboardFocusedID == meeting.id {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.selectionRadius)
                    .fill(Color.moss.opacity(0.12))
                    .allowsHitTesting(false)
            }
        }
        .measuredForInterfaceTest(.sidebarRecording(meeting.id))
        .contentShape(Rectangle()).onTapGesture {
            suppressesRecordingsKeyboardFocus = true
            recordingsFocused = true
            state.selectLibraryResult(meeting.id)
        }.pointingHandCursor()
        .accessibilityAddTraits(highlights.selectedID == meeting.id ? .isSelected : [])
        .accessibilityAction { state.selectLibraryResult(meeting.id) }
        .popupContextMenu(onOpen: {
            if state.selection != meeting.id { state.selectLibraryResult(meeting.id) }
            suppressesRecordingsKeyboardFocus = true
            recordingsFocused = true
        }) {
            MeetingActionSet(state: state, meeting: meeting).contextMenuItems
        }
    }

    @ViewBuilder
    private func recordingMetadata(_ meeting: Meeting, showsDate: Bool, dateSection: SidebarDateSection?) -> some View {
        let folder = state.folders.first(where: { $0.id == meeting.folderID })
        let metadata = HStack(spacing: PisaDesign.Spacing.none) {
            recordingTiming(meeting, showsDate: showsDate, dateSection: dateSection).layoutPriority(1)
            if let folder {
                recordingFolder(folder, meetingID: meeting.id)
            }
            Spacer(minLength: PisaDesign.Spacing.none)
        }
        .measuredForInterfaceTest(.sidebarRecordingMetadata(meeting.id))
        if let status = transcriptionLabel(for: meeting) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                metadata
                screenText(status).textStyle(PisaDesign.Typography.microMedium)
                    .monospacedDigit().fixedSize()
                    .measuredForInterfaceTest(.sidebarTranscriptionStatus(meeting.id, status))
            }
        } else {
            metadata
        }
    }

    private func recordingTiming(_ meeting: Meeting, showsDate: Bool,
                                 dateSection: SidebarDateSection? = nil) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            if showsDate {
                if let dateSection {
                    screenText(SidebarDateGrouping.rowDateLabel(for: meeting, in: dateSection, now: dateReference,
                                                                calendar: .current))
                        .layoutPriority(1)
                } else {
                    recordingDate(meeting.date).layoutPriority(1)
                }
                screenText("·").fixedSize()
            }
            if state.recordingMeetingID == meeting.id, let started = state.recordingStarted {
                ViewThatFits(in: .horizontal) {
                    recordingStatus(started, meetingID: meeting.id, showsLabel: true)
                    recordingStatus(started, meetingID: meeting.id, showsLabel: false)
                }
            } else {
                screenText(sidebarDuration(meeting.duration)).monospacedDigit().fixedSize()
            }
        }
    }

    private func transcriptionLabel(for meeting: Meeting) -> String? {
        guard meeting.deletedAt == nil else { return nil }
        if state.isQueued(meeting.id) { return L("В очереди") }
        if state.recordingMeetingID == meeting.id, state.livePaused {
            return L("Расшифровка на паузе")
        }
        if meeting.status == .recorded, !meeting.audioFiles.isEmpty,
           state.recordingMeetingID != meeting.id, state.savingMeetingID != meeting.id {
            return L("Ещё не расшифрована")
        }
        // Existing entries persist the interruption message, including stops before the first checkpoint.
        if meeting.status == .failed,
           meeting.error == TranscriptionStatus.stoppedMessage || meeting.error == TranscriptionStatus.interruptedMessage {
            return L("Остановлена")
        }
        guard meeting.status == .processing, state.processingID == meeting.id else { return nil }
        if state.recordingMeetingID == meeting.id {
            return L("Расшифровка")
        }
        let usesSavedAudioProgress = !state.liveStatus.isEmpty
        let fraction = usesSavedAudioProgress
            ? state.liveAudioProgress(for: meeting)
            : state.phase.isEmpty ? nil : state.progress
        guard let fraction, fraction.isFinite else { return L("Расшифровка") }
        let percent = (min(max(fraction, 0), 1) * 100).rounded(usesSavedAudioProgress ? .down : .toNearestOrEven)
        return Lfmt("Расшифровка · %lld%%", Int64(percent))
    }

    private func recordingDate(_ date: Date, prefix: String = "", prefersCompact: Bool = false) -> some View {
        let full = prefix + meetingDateLabel(date, now: dateReference)
        let compact = prefix + meetingDateLabel(date, now: dateReference, compact: true)
        return ViewThatFits(in: .horizontal) {
            if !prefersCompact {
                screenText(full).fixedSize(horizontal: true, vertical: false)
            }
            screenText(compact).truncationMode(.tail)
        }
        .lineLimit(1)
        .screenHelp(full)
    }

    private func recordingStatus(_ started: Date, meetingID: UUID, showsLabel: Bool) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            Circle().fill(Color.recordingRed).frame(width: 6, height: 6)
                .accessibilityLabel(screenText(L("Идёт запись"))).accessibilityHidden(showsLabel)
            if showsLabel {
                screenText(L("Идёт запись")).foregroundStyle(Color.recordingRed)
            }
            RecordingElapsed(started: started, fixedWidth: false)
                .measuredForInterfaceTest(.sidebarRecordingElapsed(meetingID))
        }
        .fixedSize()
    }

    private func recordingFolder(_ folder: MeetingFolder, meetingID: UUID) -> some View {
        let icon = FolderIcon.image(folder.iconName, size: PisaDesign.Typography.micro.size * textScale)
            .imageScale(.small)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText("·")
                icon
                screenText(folder.name)
            }.padding(.leading, PisaDesign.Spacing.inline)
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText("·")
                icon.accessibilityLabel(screenText(folder.name))
            }.padding(.leading, PisaDesign.Spacing.inline).fixedSize()
        }.screenHelp(folder.name).measuredForInterfaceTest(.sidebarRecordingFolder(meetingID))
    }

    private struct FolderDrag {
        let id: UUID
        let grabOffsetY: CGFloat
        var location: CGPoint
        var isCancelled = false
    }

    private var folderRows: some View {
        VStack(spacing: PisaDesign.Spacing.hairline) {
            ForEach(state.folders) { folder in
                scope(folder.name, icon: folder.iconName, selected: state.folderFilter == folder.id && !state.showingTrash,
                      destination: .folder(folder.id)) {
                    state.openFolder(folder.id)
                }
                .measuredForInterfaceTest(.sidebarFolder(folder.id))
                .popupContextMenu {
                    [NativeActionMenuItem(L("Изменить папку…")) { editingFolder = folder; folderName = folder.name; folderEditor = true },
                     NativeActionMenuItem(L("Удалить папку")) { deletingFolder = folder }]
                }
                .opacity(activeFolderDrag?.id == folder.id ? 0.45 : 1)
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .named(Self.folderViewport))
                } action: { frame in
                    folderScrollMetrics.rowFrames[folder.id] = frame
                }
                .onDisappear { folderScrollMetrics.rowFrames[folder.id] = nil }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(folderDragGesture)
        .onChange(of: folderDragActive) { _, active in
            if !active { folderDrag = nil }
        }
        .onExitCommand {
            folderDrag?.isCancelled = true
        }
        .overlay(alignment: .top) {
            if let drag = activeFolderDrag, isInFolderViewport(drag.location),
               let first = state.folders.first, let origin = folderScrollMetrics.rowFrames[first.id]?.minY {
                ZStack(alignment: .top) {
                    folderDragPreview(drag, origin: origin)
                }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var activeFolderDrag: FolderDrag? {
        guard let folderDrag, !folderDrag.isCancelled else { return nil }
        return folderDrag
    }

    private var folderDragGesture: some Gesture {
        DragGesture(minimumDistance: PisaDesign.Spacing.compact, coordinateSpace: .named(Self.folderViewport))
            .updating($folderDragActive) { _, active, _ in active = true }
            .onChanged { value in
                if folderDrag != nil {
                    folderDrag?.location = value.location
                } else if !state.demo, state.folders.count > 1,
                          let folder = state.folders.first(where: { folderScrollMetrics.rowFrames[$0.id]?.contains(value.startLocation) == true }),
                          let frame = folderScrollMetrics.rowFrames[folder.id] {
                    folderDrag = FolderDrag(id: folder.id, grabOffsetY: value.startLocation.y - frame.minY, location: value.location)
                }
            }
            .onEnded { value in
                defer { folderDrag = nil }
                guard let drag = activeFolderDrag, let insertion = folderInsertion(at: value.location) else { return }
                state.reorderFolder(drag.id, relativeTo: insertion.id, after: insertion.after)
            }
    }

    @ViewBuilder
    private func folderDragPreview(_ drag: FolderDrag, origin: CGFloat) -> some View {
        if let folder = state.folders.first(where: { $0.id == drag.id }) {
            navigationLabel(folder.name, icon: folder.iconName)
                .padding(PisaDesign.Spacing.inline)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius))
                .shadow(color: .black.opacity(0.15), radius: PisaDesign.Spacing.compact, y: PisaDesign.Spacing.hairline)
                .opacity(0.88)
                .padding(.horizontal, PisaDesign.Spacing.compact)
                .offset(y: drag.location.y - drag.grabOffsetY - origin)
        }
        if let insertion = folderInsertion(at: drag.location) {
            Capsule().fill(Color.moss)
                .frame(height: PisaDesign.Spacing.hairline)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .offset(y: insertion.lineY - origin - PisaDesign.Spacing.hairline / 2)
        }
    }

    private func folderInsertion(at point: CGPoint) -> (id: UUID, after: Bool, lineY: CGFloat)? {
        let halfGap = PisaDesign.Spacing.hairline / 2
        guard isInFolderViewport(point),
              let first = state.folders.first, let start = folderScrollMetrics.rowFrames[first.id],
              let last = state.folders.last, let end = folderScrollMetrics.rowFrames[last.id],
              point.x >= start.minX, point.x <= start.maxX,
              point.y >= start.minY - halfGap, point.y <= end.maxY + halfGap else { return nil }
        for folder in state.folders {
            guard let frame = folderScrollMetrics.rowFrames[folder.id] else { return nil }
            if point.y < frame.midY { return (folder.id, false, frame.minY - halfGap) }
        }
        return (last.id, true, end.maxY + halfGap)
    }

    private func isInFolderViewport(_ point: CGPoint) -> Bool {
        guard let geometry = folderScrollMetrics.geometry else { return false }
        return CGRect(origin: .zero, size: geometry.containerSize).contains(point)
    }

    private var folderScrollDirection: Int {
        guard let point = activeFolderDrag?.location, let geometry = folderScrollMetrics.geometry,
              isInFolderViewport(point) else { return 0 }
        let edge = PisaDesign.Spacing.content
        if point.y < edge { return -1 }
        if point.y > geometry.containerSize.height - edge { return 1 }
        return 0
    }

    private func scrollDuringFolderDrag() async {
        let direction = folderScrollDirection
        guard direction != 0 else { return }
        while !Task.isCancelled, let geometry = folderScrollMetrics.geometry {
            let offset = geometry.contentOffset.y
            let limit = max(0, geometry.contentSize.height - geometry.containerSize.height)
            let next = min(limit, max(0, offset + CGFloat(direction) * PisaDesign.Spacing.inline))
            guard abs(next - offset) >= 1 else { return }
            folderScrollPosition.scrollTo(y: next)
            try? await Task.sleep(for: .milliseconds(35))
        }
    }

    private func navigationLabel(_ name: String, icon: String, labelElement: InterfaceLayoutElement? = nil) -> some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            FolderIcon.image(icon, size: PisaDesign.Typography.footnote.size * textScale)
                .frame(width: 20, height: PisaDesign.Metrics.navigationRowHeight)
            if let labelElement {
                screenText(name).lineLimit(1).measuredForInterfaceTest(labelElement)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                screenText(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func scope(_ name: String, icon: String, selected: Bool, destination: RecordingDropDestination? = nil,
                       labelElement: InterfaceLayoutElement? = nil, action: @escaping () -> Void) -> some View {
        RecordingDropZone(destination: destination) { highlighted in
            Button(action: action) {
                navigationLabel(name, icon: icon, labelElement: labelElement)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(PisaDesign.Spacing.inline)
                    .plainSelection(selected && !highlighted, radius: PisaDesign.Metrics.navigationRadius)
                    .background {
                        if highlighted, let destination {
                            RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius)
                                .fill(destination.highlight)
                                .measuredForInterfaceTest(.sidebarDropHighlight(destination))
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
        }
    }

    private var trashScopeButton: some View {
        let progress = state.trashPurgeProgress
        return RecordingDropZone(destination: .trash) { highlighted in
            Button { state.openFolder(trash: true) } label: {
                HStack(spacing: PisaDesign.Spacing.related) {
                    if progress != nil {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 20, height: PisaDesign.Metrics.navigationRowHeight)
                    } else {
                        FolderIcon.image("trash", size: PisaDesign.Typography.footnote.size * textScale)
                            .frame(width: 20, height: PisaDesign.Metrics.navigationRowHeight)
                    }
                    screenText(progress == nil ? L("Корзина") : L("Очищаем…"))
                        .lineLimit(1)
                        .measuredForInterfaceTest(.sidebarTrashLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let progress {
                        screenText("\(progress.completedMeetings)/\(progress.totalMeetings)")
                            .foregroundStyle(Color.mutedInk)
                            .monospacedDigit()
                            .fixedSize()
                            .measuredForInterfaceTest(.sidebarTrashProgressCount)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PisaDesign.Spacing.inline)
                .plainSelection(state.showingTrash && !highlighted, radius: PisaDesign.Metrics.navigationRadius)
                .background {
                    if highlighted {
                        RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius)
                            .fill(RecordingDropDestination.trash.highlight)
                            .measuredForInterfaceTest(.sidebarDropHighlight(.trash))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
        }
    }
}

enum RecordingDropDestination: Hashable {
    case folder(UUID?)
    case trash

    // Dynamic types work without Launch Services declarations and stay private to Pisa's drags.
    private static let moveType = UTType(filenameExtension: "pisarecordingmove", conformingTo: .data)!
    private static let trashType = UTType(filenameExtension: "pisarecordingtrash", conformingTo: .data)!

    var contentType: UTType {
        switch self {
        case .folder: Self.moveType
        case .trash: Self.trashType
        }
    }

    var highlight: Color {
        switch self {
        case .folder: Color.moss.opacity(0.14)
        case .trash: Color.recordingRed.opacity(0.12)
        }
    }
}

private struct RecordingDropZone<Content: View>: View {
    @EnvironmentObject private var state: AppState
    @State private var isTargeted = false
#if PISA_TESTS
    @Environment(\.recordingDropDestinationForTest) private var testDestination
#endif
    let destination: RecordingDropDestination?
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if let destination, !state.demo {
            content(isHighlighted(destination))
                .onDrop(of: [destination.contentType], delegate: RecordingDropDelegate(
                    contentType: destination.contentType,
                    isTargeted: $isTargeted,
                    onDrop: { receiveDrop($0, at: destination) }
                ))
        } else {
            content(false)
        }
    }

    private func isHighlighted(_ destination: RecordingDropDestination) -> Bool {
#if PISA_TESTS
        if testDestination == destination { return true }
#endif
        return isTargeted
    }

    private func receiveDrop(_ provider: NSItemProvider, at destination: RecordingDropDestination) {
        provider.loadDataRepresentation(forTypeIdentifier: destination.contentType.identifier) { data, _ in
            guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            Task { @MainActor in
                guard let meeting = state.meetings.first(where: { $0.id == id }) else { return }
                switch destination {
                case .folder(let folderID):
                    guard state.canMove(meeting),
                          folderID == nil || state.folders.contains(where: { $0.id == folderID }) else { return }
                    state.move(meeting, to: folderID)
                case .trash:
                    guard meeting.deletedAt == nil, state.canTrash(meeting) else { return }
                    state.trash(meeting)
                }
            }
        }
    }
}

private struct RecordingDropDelegate: DropDelegate {
    let contentType: UTType
    @Binding var isTargeted: Bool
    let onDrop: (NSItemProvider) -> Void

    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropExited(info: DropInfo) { isTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let provider = info.itemProviders(for: [contentType]).first else { return false }
        onDrop(provider)
        return true
    }
}

@MainActor
struct MeetingActionSet {
    let state: AppState
    let meeting: Meeting

    @MainActor
    struct Item {
        let title: String
        var role: ButtonRole? = nil
        var enabled = true
        let perform: () -> Void

        var nativeItem: NSMenuItem {
            NativeActionMenuItem(title, enabled: enabled, perform: perform)
        }
    }

    var contextMenuItems: [NSMenuItem] {
        let canModify = state.canModify(meeting)
        if meeting.deletedAt != nil {
            let items = [restore.nativeItem, deletePermanently.nativeItem]
            items.forEach { $0.isEnabled = canModify }
            return items
        }
        let move = NSMenuItem(title: L("Переместить в папку"), action: nil, keyEquivalent: "")
        move.submenu = nativeActionMenu(items: folderMenuItems)
        move.isEnabled = state.canMove(meeting)
        let share = NSMenuItem(title: L("Поделиться"), action: nil, keyEquivalent: "")
        share.submenu = nativeActionMenu(items: shareMenuItems)
        share.isEnabled = canShare
        let transcribeItems: [NSMenuItem]
        if state.processingID == meeting.id && state.recordingMeetingID != meeting.id {
            transcribeItems = [NativeActionMenuItem(
                state.isStoppingProcessing ? L("Останавливаю…") : L("Остановить обработку"),
                enabled: !state.isStoppingProcessing
            ) {
                state.cancelProcessing(for: meeting.id)
            }]
        } else if state.isQueued(meeting.id) {
            transcribeItems = [NativeActionMenuItem(L("Убрать из очереди"), enabled: true) {
                state.cancelQueued(meeting.id)
            }]
        } else {
            let item = transcribe.nativeItem
            item.isEnabled = canModify && item.isEnabled
            let otherLanguage: MeetingLanguage = (meeting.language ?? state.preferences.meetingLanguage) == .russian ? .english : .russian
            let alternateTitle = otherLanguage == .english ? L("Расшифровать на английском") : L("Расшифровать на русском")
            let alternateItem = NativeActionMenuItem(
                alternateTitle,
                enabled: canModify && !state.modelSetup.busy && state.hasAudio(meeting)
            ) {
                if meeting.status == .ready {
                    state.reprocessLanguageOverride = otherLanguage
                    state.reprocessTarget = meeting
                } else {
                    state.setMeetingLanguage(otherLanguage, for: meeting.id)
                    state.enqueue(meeting.id)
                }
            }
            transcribeItems = [item, alternateItem]
        }
        return [
            rename.nativeItem, move,
            .separator(),
            share,
            .separator(),
        ] + transcribeItems + [
            .separator(),
            trash.nativeItem
        ]
    }

    var canShare: Bool { state.canExport(meeting) || state.canExportAudio(meeting) }

    var shareMenuItems: [NSMenuItem] { shareMenuItems(beforeExport: {}) }

    func shareMenuItems(beforeExport: @escaping () -> Void) -> [NSMenuItem] {
        [
            NativeActionMenuItem(L("Скопировать расшифровку"), enabled: state.canExport(meeting)) {
                beforeExport()
                _ = state.copyTranscript(meeting)
            },
            NativeActionMenuItem(L("Расшифровка в MD…"), enabled: state.canExport(meeting)) {
                beforeExport()
                state.exportTranscript(meeting)
            },
            NativeActionMenuItem(L("Расшифровка в PDF…"), enabled: state.canExport(meeting)) {
                beforeExport()
                state.exportTranscriptPDF(meeting)
            },
            NativeActionMenuItem(L("Аудио…"), enabled: state.canExportAudio(meeting)) {
                beforeExport()
                Task { await state.exportAudio(meeting) }
            }
        ]
    }

    var folderMenuItems: [NSMenuItem] { folderMenuItems(beforeNewFolder: {}) }

    func folderMenuItems(beforeNewFolder: @escaping () -> Void) -> [NSMenuItem] {
        func folderItem(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> NSMenuItem {
            NativeActionMenuItem(title, icon: FolderIcon.menuImage(icon), selected: selected, perform: action)
        }
        var items: [NSMenuItem] = [folderItem(L("Без папки"), icon: "doc", selected: meeting.folderID == nil) { state.move(meeting, to: nil) }]
        if !state.folders.isEmpty { items.append(.separator()) }
        items += state.folders.map { folder in
            folderItem(folder.name, icon: folder.iconName, selected: meeting.folderID == folder.id) { state.move(meeting, to: folder.id) }
        }
        if meeting.deletedAt == nil {
            items.append(.separator())
            items.append(folderItem(L("Новая папка…"), icon: "folder.badge.plus", selected: false) { beforeNewFolder(); state.newFolderMeeting = meeting })
        }
        return items
    }

    var rename: Item { Item(title: L("Переименовать…"), enabled: state.canRename(meeting)) { state.renameTarget = meeting } }
    var transcribe: Item {
        let isFinalized = meeting.status == .ready
        let title = isFinalized ? L("Расшифровать заново") : meeting.status == .failed ? L("Продолжить расшифровку") : L("Расшифровать")
        return Item(title: title, enabled: !state.modelSetup.busy && state.hasAudio(meeting)) {
            if isFinalized {
                state.reprocessLanguageOverride = nil
                state.reprocessTarget = meeting
            } else {
                state.enqueue(meeting.id)
            }
        }
    }
    var trash: Item { Item(title: L("В корзину"), role: .destructive, enabled: state.canTrash(meeting)) { state.trash(meeting) } }
    var restore: Item { Item(title: L("Восстановить")) { state.trash(meeting, restore: true) } }
    var deletePermanently: Item { Item(title: L("Удалить"), role: .destructive) { state.permanentDeleteTarget = meeting } }
}

struct NameEditor: View {
    let title: String
    let initial: String
    var save: (String) -> Void
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    @State private var focused = false
    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading(title, style: .dialog)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                FormTextField(title: L("Название"), text: $name, isFocused: $focused, onSubmit: submit)
                    .measuredForInterfaceTest(.renameField)
            }
            HStack(spacing: PisaDesign.Spacing.related) { screenButton(L("Отмена")) { dismiss() }.actionButton().keyboardShortcut(.cancelAction); Spacer(); screenButton(L("Сохранить")) { submit() }.actionButton(.primary).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction) }
        }.dialogContent().frame(width: 420).onAppear { name = initial; focused = true }
    }
    private func submit() { guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }; save(name); dismiss() }
}

enum FolderIcon {
    static let necktie = "pisa.necktie"
    static let gavel = "pisa.gavel"

    static func image(_ name: String, size: CGFloat) -> Image {
        if let artwork = drawings[name] {
            return Image(nsImage: template(artwork, size: size)).renderingMode(.template)
        }
        return Image(systemName: name)
    }

    static func menuImage(_ name: String) -> NSImage? {
        if let artwork = drawings[name] {
            return template(artwork, size: 15)
        }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let configured = symbol.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: AppTypography.menu.pointSize, weight: .regular)
        ) ?? symbol
        configured.isTemplate = true
        return configured
    }

    private static let drawings: [String: CGPath] = [
        necktie: {
            let path = CGMutablePath()
            trace([(-5, 14), (5, 14), (3, 7), (-3, 7)], in: path, closed: true)
            trace([(-3, 7), (-7, -9), (0, -15), (7, -9), (3, 7)], in: path)
            return path
        }(),
        gavel: {
            let path = CGMutablePath()
            let head = CGAffineTransform(rotationAngle: -.pi / 4)
                .concatenating(CGAffineTransform(translationX: -4, y: 6))
            trace([(-4, -9), (4, -9), (4, 9), (-4, 9)], in: path, closed: true, transform: head)
            trace([(-4, -5), (4, -5)], in: path, transform: head)
            trace([(-4, 5), (4, 5)], in: path, transform: head)
            trace([(4, -1.8), (19, -1.8), (19, 1.8), (4, 1.8)], in: path, transform: head)
            trace([(-13, -14), (2, -14)], in: path)
            return path
        }()
    ]

    private static func trace(_ points: [(CGFloat, CGFloat)], in path: CGMutablePath,
                              closed: Bool = false, transform: CGAffineTransform = .identity) {
        path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) }, transform: transform)
        if closed { path.closeSubpath() }
    }

    // The 32-point drawings are shared by SwiftUI and the native folder menu.
    private static func template(_ path: CGPath, size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.scaleBy(x: rect.width / 32, y: rect.height / 32)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(2.05)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct FolderEditor: View {
    let folder: MeetingFolder?
    var save: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    @State private var name = ""
    @State private var symbol = "folder"
    @State private var nameFocused = false
    private var icons: [(String, String)] {
        [
            ("folder", L("Папка")), ("briefcase", L("Проекты")), ("person", L("Встречи один на один")), ("person.2", L("Команда")),
            ("person.3", L("Общие собрания")), ("bubble.left.and.bubble.right", L("Обсуждения")), ("phone", L("Звонки")), ("video", L("Видеовстречи")),
            ("doc.text", L("Документы")), ("graduationcap", L("Обучение")), ("lightbulb", L("Идеи")), ("calendar", L("Планирование")),
            ("checkmark.circle", L("Задачи")), ("flag", L("Цели")), ("star", L("Избранное")), ("airplane", L("Командировки")),
            ("building.2", L("Компания")), ("globe", L("Международные проекты")), ("map", L("География")), ("chart.bar", L("Аналитика")),
            ("chevron.left.forwardslash.chevron.right", L("Разработка")), ("shippingbox", L("Продукт")), ("megaphone", L("Маркетинг")), ("creditcard", L("Финансы")),
            ("cart", L("Продажи")), ("person.crop.rectangle", L("Найм")), ("headphones", L("Поддержка")), ("paintpalette", L("Дизайн")),
            ("exclamationmark.triangle", L("Риски")), ("lock.shield", L("Безопасность")), ("ladybug", L("Тестирование")), ("arrow.triangle.branch", L("Процессы")),
            (FolderIcon.necktie, L("Планёрки и встречи с руководством")), (FolderIcon.gavel, L("Обратная связь")),
            ("waveform.path.ecg", L("MBR и обзоры результатов")), ("safari", L("Стратегия")),
            ("heart", L("HR-встречи")), ("arrow.triangle.2.circlepath", L("Регулярные синки")),
            ("link", L("Партнёрства")), ("mappin.and.ellipse", L("Городские проекты и GR")),
            ("sparkles", L("AI и автоматизация")), ("flame", L("Интенсивы и приоритеты")),
            ("target", L("Челенджи и роадмап")), ("building.columns", L("РГ, советы и комитеты")),
            ("square.stack.3d.up", L("Платформа, данные и CDP")), ("chart.line.uptrend.xyaxis", L("Рост и метрики")),
            ("car", L("Авто и транспорт")), ("banknote", L("Бюджет и экономика"))
        ]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading(folder == nil ? L("Новая папка") : L("Изменить папку"), style: .dialog)
            HStack(spacing: PisaDesign.Spacing.related) {
                FolderIcon.image(symbol, size: 18)
                    .font(PisaDesign.Typography.Icon.medium).foregroundStyle(Color.ink).frame(width: 32, height: 32)
                FormTextField(title: L("Название папки"), text: $name, isFocused: $nameFocused, onSubmit: submit)
                    .measuredForInterfaceTest(.folderName)
            }
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            screenText(L("Иконка папки")).textStyle(PisaDesign.Typography.detailMedium).foregroundStyle(Color.mutedInk)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: PisaDesign.Spacing.inline), count: 8), spacing: PisaDesign.Spacing.inline) {
                ForEach(icons, id: \.0) { item in
                    Button { symbol = item.0 } label: {
                        FolderIcon.image(item.0, size: PisaDesign.Typography.detail.size * textScale)
                            .textStyle(PisaDesign.Typography.detail).symbolRenderingMode(.monochrome)
                            .frame(width: 32, height: 32)
                            .background(symbol == item.0 ? PisaDesign.Colors.selection : PisaDesign.Colors.secondary, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            .contentShape(Rectangle())
                    }.shapeAwarePlainButton().frame(width: 32, height: 32).foregroundStyle(Color.ink)
                        .screenHelp(item.1).accessibilityLabel(screenText(item.1))
                        .accessibilityAddTraits(symbol == item.0 ? .isSelected : [])
                        .measuredForInterfaceTest(.folderIcon(item.0))
                }
            }
            }
            HStack(spacing: PisaDesign.Spacing.related) {
                screenButton(L("Отмена")) { dismiss() }.actionButton().keyboardShortcut(.cancelAction)
                    .measuredForInterfaceTest(.folderCancel)
                Spacer()
                screenButton(folder == nil ? L("Создать папку") : L("Сохранить")) { submit() }
                    .actionButton(.primary).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .measuredForInterfaceTest(.folderSave)
            }
        }.dialogContent().frame(width: 384)
            .onAppear { name = folder?.name ?? ""; symbol = folder?.iconName ?? "folder"; nameFocused = true }
    }
    private func submit() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        save(name, symbol); dismiss()
    }
}
