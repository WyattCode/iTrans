import SwiftData
import SwiftUI

/// 历史只存在本机。点开先看详情，只有明确选择「接着聊」才替换当前对话。
struct HistoryView: View {
    let session: ConversationSession
    let onOpen: (UUID) -> Void
    let onNew: () -> Void
    var onClose: (() -> Void)?
    var usesBackButton = false
    var railVertical = false
    var inOuterStack = false
    var inSheet = false

    @Query(sort: \ConversationRecord.updatedAt, order: .reverse) private var records: [ConversationRecord]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var filter: HistoryFilter = .all
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var deleting: Deletion?
    @State private var openedID: UUID?
    @State private var selection: UUID?
    @Environment(\.modelContext) private var context
    @State private var revision = 0
    @State private var batch: (request: Search, ids: Set<UUID>)?

    private struct Search: Equatable {
        let filter: HistoryFilter
        let query: String
        let count: Int
        let revision: Int
    }

    private var request: Search? {
        guard records.count >= 100, !query.isEmpty || (filter != .all && filter != .favorites) else { return nil }
        return Search(filter: filter, query: query, count: records.count, revision: revision)
    }

    private func matches(for request: Search?) -> [ConversationRecord] {
        guard let request else { return HistoryFilter.apply(records, filter: filter, query: query) }
        // 数据更新时先沿用当前条件的可见项，删除后不能再取旧的 SwiftData 对象。
        guard let batch, batch.request.filter == request.filter, batch.request.query == request.query else { return [] }
        return records.filter { batch.ids.contains($0.id) }
    }

    /// 确认框只持有快照，不能跨过删除动作再去读已经失效的 SwiftData 对象。
    private struct Deletion {
        let id: UUID
        let title: String
    }

    var body: some View {
        let _ = BodyCount.hit("HistoryView")
        // 筛选一次，列表、选中项和右栏共用结果。滑动、高亮和滚动只更新下面的子视图。
        let search = request
        let matches = matches(for: search)
        Group {
            if inOuterStack {
                column(matches, split: false)
            } else {
                NavigationStack {
                    GeometryReader { geo in
                        if !inSheet && geo.size.width >= 700 && !records.isEmpty {
                            splitView(matches, width: geo.size.width)
                        } else {
                            column(matches, split: false)
                        }
                    }
                }
            }
        }
        .environment(\.inRailPane, railVertical && !inSheet)
        .sheetDetents([.large])
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)) { _ in
            if search != nil { revision &+= 1 }
        }
        .task(id: search) {
            guard let search else { batch = nil; return }
            guard batch?.request != search,
                  let ids = try? await search.filter.matchingIDs(records, query: search.query),
                  !Task.isCancelled else { return }
            batch = (search, ids)
        }
    }

    /// iPad 左栏始终选中一条可见记录；切换筛选、删除最后一条后不残留上一条的详情。
    private func splitView(_ matches: [ConversationRecord], width: CGFloat) -> some View {
        let current = matches.first { $0.id == selection } ?? matches.first
        return HStack(spacing: 0) {
            column(matches, split: true)
                .frame(width: min(410, max(332, width * 0.41)))
            Divider()
            VStack(spacing: 0) {
                HStack {
                    if let current {
                        Text(HistorySummary.isLookup(current.turns) ? "文本翻译" : "对话记录")
                            .font(.headline)
                            .foregroundStyle(Theme.fg)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer()
                    PanelDoneButton { close() }
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 64)
                if let current {
                    detail(current)
                        .id(current.id)
                        .transition(.opacity)
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background { PageBackground().ignoresSafeArea() }
        .toolbarVisibility(.hidden, for: .navigationBar)
    }

    private func column(_ matches: [ConversationRecord], split: Bool) -> some View {
        let systemBar = !split && (railVertical || inSheet || !usesBackButton)
        return VStack(spacing: 0) {
            if split {
                HStack {
                    Text("历史")
                        .font(.largeTitle.bold())
                        .foregroundStyle(Theme.fg)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    newButton
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 64)
            } else if !systemBar {
                PhonePageHeader(title: "历史", onBack: close) { newButton }
            }
            if !records.isEmpty && !(searchFocused && verticalSizeClass == .compact) {
                HistoryFilterTabs(selection: $filter)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            if records.isEmpty {
                RowListPlaceholder { emptyHistory }
            } else {
                results(matches, split: split)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HistorySearchBar(query: $query, focused: $searchFocused)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if !split { PageBackground().ignoresSafeArea() } }
        .navigationTitle("历史")
        .toolbarTitleDisplayMode(.inline)
        .toolbarVisibility(systemBar ? .automatic : .hidden, for: .navigationBar)
        .containerBackground(.clear, for: .navigation)
        .toolbar {
            if systemBar {
                if !inOuterStack { DoneToolbarItem { close() } }
                ToolbarItem(placement: inOuterStack ? .topBarTrailing : .topBarLeading) {
                    Button(action: newConversation) { BarLabel("新对话", symbol: "square.and.pencil") }
                }
            }
        }
        .navigationDestination(item: $openedID) { id in
            if let record = records.first(where: { $0.id == id }) {
                detail(record)
                    .background { PageBackground().ignoresSafeArea() }
                    .containerBackground(.clear, for: .navigation)
                    .navigationTitle(HistorySummary.isLookup(record.turns) ? Text("文本翻译") : Text("对话记录"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarVisibility(.visible, for: .navigationBar)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { id in
            TextField("标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("重命名") { session.renameConversation(id, to: renameText) }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("删除这条记录？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if item.id == selection { selection = nil }
                session.deleteConversation(item.id)
            }
        } message: { item in
            Text("“\(item.title)”将被删除，无法恢复。")
        }
        .onChange(of: records.isEmpty) { _, empty in
            if empty { query = ""; filter = .all; searchFocused = false }
        }
    }

    private func detail(_ record: ConversationRecord) -> some View {
        HistoryDetailView(record: record, session: session) {
            dismissKeyboard()
            onOpen(record.id)
        }
    }

    private func close() {
        dismissKeyboard()
        if let onClose { onClose() } else { dismiss() }
    }

    private func newConversation() { dismissKeyboard(); onNew() }

    private var newButton: some View {
        Button(action: newConversation) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg)
                .frame(width: 44, height: 44)
                .glass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新对话")
    }

    private var emptyHistory: some View {
        ContentUnavailableView(
            "还没有历史记录", systemImage: "clock",
            description: Text(session.savesHistory ? "对话和文本翻译记录只保存在这台设备上。" : "历史记录已关闭，可在设置中开启。")
        )
    }

    @ViewBuilder
    private func results(_ matches: [ConversationRecord], split: Bool) -> some View {
        if matches.isEmpty {
            RowListPlaceholder {
                if let request, batch?.request != request {
                    ProgressView().accessibilityLabel("搜索历史记录")
                } else if query.isEmpty {
                    ContentUnavailableView {
                        Label("没有符合筛选的记录", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        Button("查看全部") { filter = .all }
                            .frame(minHeight: 44)
                            .foregroundStyle(Theme.fg)
                    }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        } else {
            let calendar = Calendar.current
            HistoryList(groups: Dictionary(grouping: matches) { calendar.startOfDay(for: $0.updatedAt) },
                        selected: split ? matches.first(where: { $0.id == selection })?.id ?? matches.first?.id : nil,
                        filter: filter, query: query,
                        open: { id in
                            dismissKeyboard()
                            if split {
                                withAnimation(reduceMotion ? .reduced : .easeOut(duration: 0.18)) { selection = id }
                            } else { openedID = id }
                        },
                        favorite: { session.setFavorite(!$0.isFavorite, for: $0.id) },
                        rename: { record in
                            dismissKeyboard()
                            renameText = record.title
                            renaming = record.id
                        },
                        delete: { record in
                            dismissKeyboard()
                            deleting = Deletion(id: record.id, title: String(record.title.prefix(80)))
                        })
        }
    }
}

private struct HistoryList: View {
    let groups: [Date: [ConversationRecord]]
    let selected: UUID?
    let filter: HistoryFilter
    let query: String
    let open: (UUID) -> Void
    let favorite: (ConversationRecord) -> Void
    let rename: (ConversationRecord) -> Void
    let delete: (ConversationRecord) -> Void
    @State private var revealed: RowReveal?
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        List {
            ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                Section {
                    ForEach(groups[day] ?? []) { record in
                        ActionRow(id: record.id, revealed: $revealed, selected: selected == record.id,
                                  quickTitle: record.isFavorite ? "取消收藏" : "收藏",
                                  quickIcon: record.isFavorite ? "star.slash.fill" : "star.fill",
                                  onQuick: { favorite(record) }, onDelete: { delete(record) },
                                  onOpen: { open(record.id) }) {
                            HistoryLabel(record: record)
                        } actions: {
                            Button { revealed = nil; rename(record) } label: { Label("重命名", systemImage: "pencil") }
                            ShareLink(item: record.exportText) { Label("分享", systemImage: "square.and.arrow.up") }
                        }
                    }
                } header: {
                    Text(dayLabel(day)).foregroundStyle(Theme.sub)
                }
            }
        }
        .listRowSpacing(8)
        .softenRowListEnd()
        .scrollContentBackground(.hidden)
        .dismissKeyboardInScrollArea()
        .duoListInset()
        .scrollPosition($position)
        .onChange(of: filter) { _, _ in resetPosition() }
        .onChange(of: query) { _, _ in resetPosition() }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting, revealed != nil { revealed = nil }
        }
    }

    private func resetPosition() {
        revealed = nil
        position.scrollTo(edge: .top)
    }

    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "今天") }
        if calendar.isDateInYesterday(day) { return String(localized: "昨天") }
        return day.appFormatted(date: .abbreviated, time: .omitted)
    }
}

private struct HistoryLabel: View {
    let record: ConversationRecord
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let summary = HistorySummary(record)
        let time = record.updatedAt.appFormatted(date: .omitted, time: .shortened)
        let type = Text(summary.isLookup ? "文本翻译" : summary.hasImages ? "图片文字" : "对话")
            .font(Theme.label)
            .foregroundStyle(summary.isLookup ? Theme.themText : Theme.fg)
        let language = Text(verbatim: summary.languages)
        let metadata = Text("\(time) · \(summary.count) 条")
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if record.isFavorite {
                    Image(systemName: "star.fill").font(.footnote).foregroundStyle(Theme.meText)
                        .accessibilityLabel("已收藏")
                }
                Text(record.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .multilineTextAlignment(.leading)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    type
                    language
                    metadata
                }.fixedSize()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 9) { type; language }
                    metadata
                }.fixedSize()
                VStack(alignment: .leading, spacing: 3) { type; language; metadata }
                    .multilineTextAlignment(.leading)
            }
            .font(Theme.caption)
            .foregroundStyle(Theme.sub)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 输入中只更新搜索框；短时间连打只触发最后一次逐条全文检索。
private struct HistorySearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    @State private var text: String

    init(query: Binding<String>, focused: FocusState<Bool>.Binding) {
        _query = query
        self.focused = focused
        _text = State(initialValue: query.wrappedValue)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(Theme.sub).accessibilityHidden(true)
            TextField("搜索历史记录", text: $text)
                .foregroundStyle(Theme.fg)
                .submitLabel(.search)
                .focused(focused)
                .onSubmit { apply(); focused.wrappedValue = false }
                .accessibilityIdentifier("history.search")
            if !text.isEmpty {
                Button { text = ""; query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.sub)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .glass(in: Capsule())
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .contentShape(Capsule())
        .refocusOnTap(focused)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .task(id: text) {
            if !text.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            apply()
        }
    }

    private func apply() { query = text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// 正常字号用分段控件。窄屏、长译文或辅助字号放不下时换成有当前值的系统筛选菜单。
private struct HistoryFilterTabs: View {
    @Binding var selection: HistoryFilter
    @Namespace private var plate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func label(_ item: HistoryFilter, short: Bool) -> LocalizedStringKey {
        switch item {
        case .all: "全部"
        case .favorites: "已收藏"
        case .conversations: "对话"
        case .lookups: short ? "文本" : "文本翻译"
        case .withImages: short ? "图片" : "图片文字"
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(HistoryFilter.allCases) { item in
                    let selected = selection == item
                    Button {
                        guard !selected else { return }
                        Haptics.selection()
                        withAnimation(reduceMotion ? .reduced : .smooth(duration: 0.22)) { selection = item }
                    } label: {
                        Text(label(item, short: true))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Theme.fg : Theme.sub)
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(minWidth: 44, minHeight: 38)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .background {
                                if selected {
                                    if reduceMotion {
                                        Capsule().fill(Theme.fg.opacity(0.16))
                                    } else {
                                        Capsule().fill(Theme.fg.opacity(0.16)).matchedGeometryEffect(id: "plate", in: plate)
                                    }
                                }
                            }
                            .verticalHitOutset(3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(label(item, short: false)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .glass(in: Capsule())
            Menu {
                Picker("筛选", selection: $selection) {
                    ForEach(HistoryFilter.allCases) { item in
                        Text(label(item, short: false)).tag(item)
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(label(selection, short: false))
                    Spacer()
                    Image(systemName: "chevron.down")
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .foregroundStyle(Theme.fg)
                .glass(in: Capsule())
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityLabel("筛选")
            .accessibilityValue(Text(label(selection, short: false)))
        }
    }
}
