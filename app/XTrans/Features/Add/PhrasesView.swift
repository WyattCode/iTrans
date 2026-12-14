import SwiftData
import UIKit
import SwiftUI

/// PH · 常用短语：我常说的话，点一下就翻译并朗读给对方，同时写进对话。
/// 只列出用"我现在说的语言"写的短语。
struct PhrasesView: View {
    let session: ConversationSession
    /// 弹层自己铺了底图：这一页不再画（弹层升高的那一下，页面上的底图跟不上，会露灰底）
    var sheetPainted = false
    let onSent: () -> Void

    @State private var query = ""
    @State private var adding = false
    @State private var category: PhraseCategory = .all

    var body: some View {
        // Duo 的屏里推进来的页面没有系统返回：自己画页头（返回 + 标题 + 添加）
        PaneAware { duo in
            if duo {
                PaneDetailPage(title: "常用短语", trailing: AnyView(addButton)) {
                    PhrasesList(session: session, query: query, category: category, onSent: onSent)
                        .safeAreaInset(edge: .top, spacing: 0) { categoryBar }
                        .searchable(text: $query, prompt: "搜索短语")
                }
            } else {
                standardBody
            }
        }
        .phrasePrompt(language: session.me, category: category, adding: $adding) { query = "" }
    }

    /// 分类胶囊条：全部 / 置顶 / 问路 / 点餐 / 住宿 / 紧急 / 购物 / 未分类（长按短语可「移到分类」）
    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PhraseCategory.allCases) { item in
                    Button { category = item } label: {
                        Label(item.title, systemImage: item.symbol)
                            .labelStyle(.titleOnly)
                            .font(.subheadline.weight(category == item ? .semibold : .regular))
                            .foregroundStyle(Theme.fg)
                            .padding(.horizontal, 14).frame(minHeight: 36)
                            .background(category == item ? Theme.control.opacity(0.4) : Theme.fg.opacity(0.08), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(category == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
        }
        // 横向滚动的内容会画到右边的系统竖栏下面（Duo 外屏）：原来「紧急」「购物」被时间和信号盖住
        .clipped()
    }

    private var addButton: some View {
        Button { adding = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg)
                .frame(width: 44, height: 44)
                .glass(in: Circle(), interactive: true)
        }
        .accessibilityLabel("添加短语")
    }

    private var standardBody: some View {
        PhrasesList(session: session, query: query, category: category, pinsEmptyToTop: sheetPainted, onSent: onSent)
            .contentMargins(.top, 0, for: .scrollContent)
            .safeAreaInset(edge: .top, spacing: 0) { categoryBar }
            .background { if !sheetPainted { PageBackground() } }
            .containerBackground(.clear, for: .navigation)      // 推进来的页面默认是系统实色底（浅色下是一块白板）；Duo 的屏里底是 DuoPanes 的极光
            .navigationTitle("常用短语")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索短语")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label("添加短语", systemImage: "plus") }
                }
            }
    }
}

/// 短语列表本体（不带标题栏 / 搜索），宽屏的工具面板里直接内嵌它。
struct PhrasesList: View {
    let session: ConversationSession
    var query = ""
    /// 只列这个分类（Duo 双栏）
    var category: PhraseCategory = .all
    /// 宽屏工具面板里内嵌时：没有短语就收成一行虚线提示（不是大块空状态），行高 52
    var embedded = false
    /// 弹层里：空状态从顶上往下排，不放在正中——弹层从半屏升到整屏时，正中的位置要等升完才更新，
    /// 图标先停在上面约 0.4 秒再跳到中间（模拟器逐帧看到）
    var pinsEmptyToTop = false
    let onSent: () -> Void

    @Environment(\.modelContext) private var context
    @Query(sort: \PhraseRecord.createdAt, order: .reverse) private var all: [PhraseRecord]
    @State private var revealed: RowReveal?
    @State private var deleting: UUID?
    @State private var scrollPosition = ScrollPosition(edge: .top)

    private var phrases: [PhraseRecord] {
        let mine = all.filter { $0.langID == session.me.id && category.contains($0) }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = q.isEmpty ? mine : mine.filter {
            $0.text.localizedStandardContains(q) || ($0.translatedText?.localizedStandardContains(q) ?? false)
        }
        return PhraseLibrary.sorted(filtered)
    }

    var body: some View {
        let visible = phrases
        Group {
            if visible.isEmpty && embedded {
                Text("长按你说过的话 → 收藏为短语")
                    .font(.footnote)          // 随系统字号缩放（原来固定 15pt）
                    .foregroundStyle(Theme.mut)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.fg.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if visible.isEmpty {
                RowListPlaceholder(pinned: pinsEmptyToTop) {
                    ContentUnavailableView(
                        query.isEmpty && category == .all ? "还没有短语" : "没有找到",
                        systemImage: "book",
                        description: Text(query.isEmpty && category == .all
                            ? "点右上角的加号添加常用短语。"
                            : "换个分类或关键词试试。")
                    )
                }
            } else {
                list(visible)
            }
        }
        .onChange(of: query) { _, _ in resetPosition() }
        .onChange(of: category) { _, _ in resetPosition() }
        .alert("删除这条短语？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { id in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let phrase = all.first(where: { $0.id == id }) { PhraseLibrary.delete(phrase, in: context) }
            }
        } message: { id in
            if let phrase = all.first(where: { $0.id == id }) {
                Text("“\(String(phrase.text.prefix(80)))”将被删除，无法恢复。")
            }
        }
    }

    private func resetPosition() {
        revealed = nil
        scrollPosition.scrollTo(edge: .top)
    }

    private func list(_ visible: [PhraseRecord]) -> some View {
        List {
            ForEach(visible) { phrase in
                ActionRow(id: phrase.id, revealed: $revealed,
                          quickTitle: phrase.pinned ? "取消置顶" : "置顶",
                          quickIcon: phrase.pinned ? "pin.slash.fill" : "pin.fill",
                          onQuick: { PhraseLibrary.togglePinned(phrase, in: context) },
                          onDelete: { dismissKeyboard(); deleting = phrase.id },
                          onOpen: { sendPhrase(phrase, in: session, onSent: onSent) }) {
                    row(phrase)
                } actions: {
                    Menu("移到分类") {
                        ForEach(PhraseCategory.assignable + [.other]) { item in
                            Button {
                                revealed = nil
                                phrase.category = item == .other ? nil : item.rawValue
                                try? context.save()
                            } label: {
                                Label(item.title, systemImage: item.contains(phrase) ? "checkmark" : item.symbol)
                            }
                        }
                    }
                }
            }
        }
        .listRowSpacing(8)
        .softenRowListEnd()
        .scrollPosition($scrollPosition)
        .onScrollPhaseChange { _, phase in
            if phase == .interacting, revealed != nil { revealed = nil }
        }
        .dismissKeyboardInScrollArea()
        .scrollContentBackground(.hidden)
        .duoListInset()
        .environment(\.defaultMinListRowHeight, embedded ? 52 : 44)
        .modifier(EmbeddedListMargins(embedded: embedded))
    }

    private func row(_ phrase: PhraseRecord) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if phrase.pinned {
                        Image(systemName: "pin.fill").font(.footnote).foregroundStyle(Theme.meText).accessibilityLabel("置顶")
                    }
                    Text(phrase.text)
                        .font(.system(.body).weight(.semibold))
                        .foregroundStyle(Theme.fg)
                }
                if let translated = phrase.translatedText {
                    Text(translated).font(Theme.caption).foregroundStyle(Theme.sub)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "speaker.wave.2")
                .foregroundStyle(Theme.sub)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
        .accessibilityHint("点按后翻译并朗读给对方")
    }
}


/// 内嵌在加入面板里时：紧贴上面的「常用短语」标题（原来列表顶端空了一大块）、左右 20pt 和工具栏 / 分隔线对齐。
/// 非内嵌时一律不动内容边距——外面的浮条（页头）要靠它给列表让位，写 0 会把它盖掉（第一行被页头压住）
private struct EmbeddedListMargins: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content
                .contentMargins(.top, 4, for: .scrollContent)
                .contentMargins(.horizontal, 20, for: .scrollContent)
        } else {
            content
        }
    }
}

/// 「加入对话」里的短语预览和完整列表使用同一套添加、发送逻辑。
private struct PhrasePrompt: ViewModifier {
    let language: LanguageOption
    let category: PhraseCategory
    @Binding var adding: Bool
    let onAdded: () -> Void
    @Environment(\.modelContext) private var context
    @State private var newText = ""
    @State private var duplicate = false

    func body(content: Content) -> some View {
        content
            .paneTextPrompt("添加短语", prompt: "用\(language.nativeName)写一句常说的话", actionTitle: "添加",
                            isPresented: $adding, text: $newText) {
                guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                if PhraseLibrary.add(text: newText, translated: nil, language: language, category: category, in: context) {
                    onAdded()
                } else { duplicate = true }
            }
            .onChange(of: adding) { _, value in if !value { newText = "" } }
            .alert("这句已经在短语里了", isPresented: $duplicate) { Button("好") {} }
    }
}

extension View {
    func phrasePrompt(language: LanguageOption, category: PhraseCategory, adding: Binding<Bool>,
                      onAdded: @escaping () -> Void = {}) -> some View {
        modifier(PhrasePrompt(language: language, category: category, adding: adding, onAdded: onAdded))
    }
}

@MainActor
private func sendPhrase(_ phrase: PhraseRecord, in session: ConversationSession, onSent: () -> Void) {
    guard phrase.langID == session.me.id else { return }
    if session.sendText(phrase.text) { onSent() }
    else if session.isListening { session.stopListening() }
}

/// 辅助字号下单条短语可能接近一屏高。手指即使在同一条里按下和抬起，
/// 也必须被系统认作轻点才发送。拖动、长按和滚动都不触发朗读。
private struct QuickPhraseTapStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onTapGesture { configuration.trigger() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { configuration.trigger() }
    }
}

struct QuickPhrases: View {
    let session: ConversationSession
    let expanded: Bool
    /// 列数、间距、左右留白都跟着上面的功能卡片走，上下两块对齐成一套格子
    let layout: AddPanelLayout
    let onAdd: () -> Void
    let onSent: () -> Void
    @Query private var pinned: [PhraseRecord]
    @Query private var recent: [PhraseRecord]
    /// 刚点中、正在收面板的那一个：先亮一下再收，看得出发的是哪句
    @State private var sentID: PhraseRecord.ID?
    @ScaledMetric(relativeTo: .callout) private var regularHeight: CGFloat = 58
    @ScaledMetric(relativeTo: .callout) private var shortHeight: CGFloat = 48
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 整屏时直接摆出来的上限，再多进「全部」（格子不是惰性排版的）
    private static let expandedLimit = 30

    init(session: ConversationSession, expanded: Bool, layout: AddPanelLayout,
         onAdd: @escaping () -> Void, onSent: @escaping () -> Void) {
        self.session = session
        self.expanded = expanded
        self.layout = layout
        self.onAdd = onAdd
        self.onSent = onSent
        _pinned = Query(PhraseLibrary.quickQuery(languageID: session.me.id, pinned: true, expanded: expanded))
        _recent = Query(PhraseLibrary.quickQuery(languageID: session.me.id, pinned: false, expanded: expanded))
    }

    /// 哪几个排在同一行
    static func rows(count: Int, columns: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: max(1, columns)).map { $0..<min($0 + max(1, columns), count) }
    }

    var body: some View {
        let all = PhraseLibrary.quickRows(pinned: pinned, recent: recent, expanded: expanded)
        let visible = Array(all.prefix(expanded ? Self.expandedLimit : PhraseLibrary.previewCount))
        let showAdd = all.count < PhraseLibrary.previewCount
        Group {
            if visible.isEmpty {
                VStack(spacing: layout.spacing) {
                    Text("还没有短语")
                        .font(.subheadline)
                        .foregroundStyle(Theme.sub)
                        .padding(.vertical, 4)
                    addCell
                }
            } else {
                Grid(horizontalSpacing: layout.spacing, verticalSpacing: layout.spacing) {
                    ForEach(Self.rows(count: visible.count + (showAdd ? 1 : 0), columns: layout.columns), id: \.lowerBound) { row in
                        GridRow {
                            ForEach(Array(row), id: \.self) { index in
                                if index < visible.count {
                                    phraseCell(visible[index])
                                        .id(visible[index].id)
                                        .transition(.opacity)
                                } else {
                                    addCell
                                }
                            }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? .reduced : .smooth(duration: 0.3), value: visible.map(\.id))
        // 换了语言或短语有增减，补翻还没有的那几句
        .task(id: [session.me.id, session.them.id] + visible.map(\.text)) {
            await session.loadPhrasePreviews(visible.map(\.text))
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    private func cellFrame<C: View>(alignment: Alignment, @ViewBuilder content: () -> C) -> some View {
        content()
            .padding(.horizontal, layout.contentInset)
            .padding(.vertical, layout.short ? 5 : 8)
            .frame(maxWidth: .infinity, minHeight: layout.short ? shortHeight : regularHeight,
                   maxHeight: .infinity, alignment: alignment)
    }

    /// 「添加短语」只描一圈虚线，不能比真正的短语还显眼
    private var addCell: some View {
        Button(action: onAdd) {
            cellFrame(alignment: .center) {
                Label("添加短语", systemImage: "plus")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.sub)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.85)
            }
            .overlay(shape.strokeBorder(Theme.sub.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    /// 现翻的优先；语言包没装好翻不了时，退回收藏时存下的那句
    private func translation(of phrase: PhraseRecord) -> String? {
        let text = session.phrasePreview(phrase.text) ?? phrase.translatedText
        return text?.isEmpty == false ? text : nil
    }

    private func phraseCell(_ phrase: PhraseRecord) -> some View {
        let active = sentID == phrase.id
        let translated = translation(of: phrase)
        return Button { send(phrase) } label: {
            cellFrame(alignment: .leading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(phrase.text)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.fg)
                    if let translated {
                        Text(translated)
                            .font(.footnote)
                            .foregroundStyle(Theme.sub)
                            .transition(.opacity)
                    }
                }
                // 半屏一行，格子一样高；拉高后有地方了，长句写全
                .lineLimit(expanded || dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .multilineTextAlignment(.leading)
                .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.2), value: translated)
            }
            .background { shape.fill(Theme.themFill.opacity(active ? 0.34 : 0)) }
            .glass(in: shape, interactive: true)
            .overlay(shape.strokeBorder(active ? Theme.themText : Theme.tileBorder, lineWidth: 0.65))
            .contentShape(shape)
        }
        .buttonStyle(QuickPhraseTapStyle())
        .accessibilityHint("点按后翻译并朗读给对方")
        // 格子里长句会截断：长按看全文，再决定发不发
        .contextMenu {
            Button { send(phrase) } label: { Label("发送", systemImage: "paperplane") }
            if let translated {
                Button { UIPasteboard.general.string = translated } label: { Label("复制译文", systemImage: BarSymbol.copy) }
            }
        } preview: {
            VStack(alignment: .leading, spacing: 8) {
                Text(phrase.text).font(.title3.weight(.semibold)).foregroundStyle(Theme.fg)
                if let translated { Text(translated).font(.body).foregroundStyle(Theme.sub) }
            }
            .padding(20)
            .frame(width: 300, alignment: .leading)
            .background(Theme.bg)
        }
    }

    private func send(_ phrase: PhraseRecord) {
        guard sentID == nil else { return }          // 收面板的那一下连点，只发一次
        sendPhrase(phrase, in: session) {
            sentID = phrase.id
            Haptics.light()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 60 : 170))
                onSent()
                sentID = nil
            }
        }
    }
}
