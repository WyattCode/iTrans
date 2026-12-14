import SwiftUI

/// L1 · 语言选择：顶部分段切「我的语言 / 对方语言」，搜索，当前选中的排在最前，每种语言标出离线状态。
/// 选了还没下载的语言时弹出 E2：下载后再用，或取消（没有语言包就不能翻译这种语言）。
/// 系统表单弹层：直板是半屏弹层，Duo 内屏展平是屏幕正中的表单卡片，半开时系统自己让位。
/// 从哪一边点进语言选择的：点「对方语言」要直接停在「对方」那一页（原来一律停在「我」，直接选会改错一边）。
/// 弹层没有「哪一边」的参数（多处共用一个无参回调），入口在弹出前记在这里，弹层创建时读一次。
@MainActor
enum LanguagePickerEntry {
    static var startsOnThem = false
}

extension EnvironmentValues {
    /// 仅文本翻译的横屏编辑器设置此值，普通对话始终修改会话自己的语言。
    @Entry var lookupLanguages: TextLookup? = nil
}

struct LanguagePickerSheet: View {
    @Environment(\.lookupLanguages) private var lookup
    let session: ConversationSession
    var packs: LanguagePackStore?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var visible = false
    @State private var downloadFailed = false

    private enum Side: Hashable { case me, them }

    private struct Pending: Identifiable {
        let id = UUID()
        let language: LanguageOption
        let isMe: Bool
        /// 点下去时这一边正在用的语言：下载完成后如果这一边已经被改成别的，就不再自动套用
        let previous: LanguageOption
        let other: LanguageOption
    }

    @State private var pending: Pending?
    @State private var side: Side = LanguagePickerEntry.startsOnThem ? .them : .me
    @State private var query = ""
    @State private var searchPresented = false

    private var sourceLanguage: LanguageOption { lookup?.writingPair.from ?? session.me }
    private var targetLanguage: LanguageOption { lookup?.writingPair.to ?? session.them }
    private var selection: LanguageOption { side == .me ? sourceLanguage : targetLanguage }
    private var other: LanguageOption { side == .me ? targetLanguage : sourceLanguage }

    var body: some View {
        NavigationStack {
            let request = pending
            let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let results = LanguageOption.search(query, current: selection, locale: AppLanguageState.shared.locale)
            List {
                if !searching {
                    Section("当前") { row(selection) }
                        .listRowBackground(CardRowBackground())
                }
                Section(searching ? "搜索结果" : "全部语言") {
                    ForEach(results) { row($0) }
                    if results.isEmpty { Text("没有找到").foregroundStyle(Theme.mut) }
                }
                .listRowBackground(CardRowBackground())
            }
            .scrollContentBackground(.hidden)
            .background { AuroraBackground() }
            .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索语言")
            .task { await packs?.refresh() }
            .onDisappear { visible = false }
            .alert("没有下载成功。可以稍后再试，或到系统设置里管理翻译语言。", isPresented: $downloadFailed) {
                Button("好") {}
            }
            .onAppear { visible = true; side = LanguagePickerEntry.startsOnThem ? .them : .me }          // 屏内浮层形态下视图可能被复用：每次出现都按入口对一次
            .navigationTitle("语言")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 分段放在页头居中（代替标题），不再在搜索框和列表之间留一大块空
                ToolbarItem(placement: .principal) {
                    Picker("语言", selection: $side) {
                        Text(lookup == nil ? "我说" : "原文").tag(Side.me)
                        Text(lookup == nil ? "对方说" : "译文").tag(Side.them)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
                DoneToolbarItem { dismiss() }
            }
            .paneConfirmation(request.map { "\($0.language.nativeName) 还没有下载" } ?? "语言",
                              message: request.map { "没有语言包就不能翻译\($0.language.nativeName)。下载后可以离线使用，下载由系统完成。" } ?? "语言",
                              actionTitle: "下载并使用",
                              isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), role: nil) {
                guard let item = request else { return }
                Task {
                    await packs?.download(item.language)
                    let current = item.isMe ? sourceLanguage : targetLanguage
                    guard visible else { return }
                    if packs?.status(of: item.language) != .installed {
                        downloadFailed = packs?.lastError != nil
                    } else if current == item.previous, (item.isMe ? targetLanguage : sourceLanguage) == item.other {
                        choose(item.language, isMe: item.isMe)
                    }
                }
            }
        }
        .translationModalHost()          // 在语言选择里点「下载并使用」：系统「下载语言」窗口从这个弹层里弹出
    }

    private func row(_ lang: LanguageOption) -> some View {
        Button { select(lang, isMe: side == .me) } label: {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(lang.nativeName).foregroundStyle(Theme.fg)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                HStack(spacing: 8) {
                    statusTag(for: lang)
                    if lang == selection {
                        Image(systemName: "checkmark").foregroundStyle(Theme.fg)
                    } else if lang == other {
                        if lookup == nil {
                            Text(side == .me ? "对方已选" : "我已选").font(.footnote).foregroundStyle(Theme.mut)
                        } else {
                            Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.sub)
                                .accessibilityLabel("交换语言")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(packs?.status(of: lang) == .downloadable && packs?.isDownloading == true)
        .accessibilityAddTraits(lang == selection ? .isSelected : [])
    }

    @ViewBuilder
    private func statusTag(for language: LanguageOption) -> some View {
        if let packs {
            switch packs.status(of: language) {
            case .installed:
                Text("离线可用").font(Theme.label).foregroundStyle(Theme.ok)
            case .downloadable:
                if packs.downloading.contains(language.id) {
                    ProgressView().controlSize(.small).accessibilityLabel("正在下载")
                } else {
                    Text("可下载").font(Theme.label).foregroundStyle(packs.isDownloading ? Theme.mut.opacity(0.5) : Theme.mut)
                }
            case .unsupported:
                Text("离线不可用").font(Theme.label).foregroundStyle(Theme.mut)
            case .unknown:
                EmptyView()
            }
        }
    }

    private func select(_ language: LanguageOption, isMe: Bool) {
        if let packs, packs.status(of: language) == .downloadable {
            // 已经有一种在下载：不再弹第二个确认（同时下载会让系统下载窗反复收起再弹）
            guard !packs.isDownloading else { Haptics.warning(); return }
            pending = Pending(language: language, isMe: isMe, previous: isMe ? sourceLanguage : targetLanguage, other: isMe ? targetLanguage : sourceLanguage)
        } else {
            choose(language, isMe: isMe)
        }
    }

    private func choose(_ language: LanguageOption, isMe: Bool) {
        // 搜索会占用顶部切换条。选定后恢复两边的切换和完成按钮，避免多退一层。
        searchPresented = false
        query = ""
        guard language != (isMe ? sourceLanguage : targetLanguage) else { return }
        Haptics.selection()
        if let lookup { lookup.chooseCard(language, top: isMe) }
        else { session.choose(language, for: isMe ? .me : .them) }
    }
}
