import SwiftUI
import UIKit

/// 直板机竖屏从面对面页拉出来的两种页
enum PullUpPage: Equatable {
    /// 对话记录（设计稿 stream-phone-options-2 方案 F）。`full` = 一出来就拉满：历史里「接着聊」进来的
    case record(full: Bool)
    /// 卡片翻译页（设计稿 flow-text-interactive 方案 M）：只有整屏，只给自己看
    case translate
}

/// 直板机竖屏的两种「往上拉」页。**和「加入对话」是同一种弹层**：系统 sheet + 系统拖动条 + 系统导航栏标题 +
/// 右上角 `DoneToolbarItem` 的 ✓ + `PageBackground` 底图。弹出动画、玻璃材质、拖动收起都是系统的，这里不自己画。
///
/// 对话记录：半屏停在语言条下面，对面那半和语言条照常看得见、点得到（`presentationBackgroundInteraction`）。
/// 文本翻译：只有整屏（半屏时一打字系统就把弹层顶上去，版面跟着换，真机上又卡又乱——用户否掉了）。
struct PullUpSheet<History: View>: View {
    let page: PullUpPage
    let session: ConversationSession
    let lookup: TextLookup
    let packs: LanguagePackStore?
    let onAdd: () -> Void
    let onBigDisplay: (BigDisplayRequest) -> Void
    let onClose: () -> Void
    /// 卡片页左上角进历史：在这张弹层里推进去（和「加入对话」里进「常用短语」一样）
    @ViewBuilder let history: () -> History

    @State private var detent: PresentationDetent
    @State private var showingHistory = false
    /// 半屏时点了输入框：弹层是为了打字才升上去的——键盘一收就落回半屏
    @State private var liftedForTyping = false
    @State private var focusRequest = 0
    /// 对话记录刚打开 / 刚从文本翻译换过来：输入条一出现就要键盘，只要一次
    @State private var wantsKeyboard: Bool
    @State private var liftTask: Task<Void, Never>?
    @State private var lowerTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(page: PullUpPage, session: ConversationSession, lookup: TextLookup, packs: LanguagePackStore?,
         onAdd: @escaping () -> Void, onBigDisplay: @escaping (BigDisplayRequest) -> Void, onClose: @escaping () -> Void,
         @ViewBuilder history: @escaping () -> History) {
        self.page = page
        self.session = session
        self.lookup = lookup
        self.packs = packs
        self.onAdd = onAdd
        self.onBigDisplay = onBigDisplay
        self.onClose = onClose
        self.history = history
        // 对话记录打开就是整屏 + 键盘（本人要求「默认打开键盘」）；算作「为了打字升上去的」——键盘一收 / 发完一句就落回半屏
        _detent = State(initialValue: .large)
        _liftedForTyping = State(initialValue: page == .record(full: false))
        _wantsKeyboard = State(initialValue: page != .translate)
    }

    /// 半屏高度：弹层顶边停在语言条（整屏正中、高 56）下面
    private static var halfHeight: CGFloat {
        let bottom = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom ?? 34
        return max(320, DuoLayout.currentWindowSize.height / 2 - 36 - bottom)
    }
    private var isRecord: Bool { page != .translate }
    private var half: PresentationDetent { .height(Self.halfHeight) }

    var body: some View {
        ZStack {
            NavigationStack {
                Group {
                    if isRecord { record } else { translate }
                }
                // 历史页自己画页头（和整页进去时同一个）：弹层顶上有拖动条，往下让 20pt，返回键和本页的系统按钮同一条线
                .navigationDestination(isPresented: $showingHistory) { history().safeAreaPadding(.top, 20) }
            }
            .id(isRecord)          // 两页换着来时导航栈从头开始
            .transition(.opacity)
        }
        // 弹层开着时从「⋯」换另一页：淡过去，不是一下子换掉
        .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.22), value: isRecord)
        .sheetDetents(isRecord ? [half, .large] : [.large], selection: $detent)
        .modifier(SheetAurora(on: true))
        .presentationBackgroundInteraction(isRecord ? .enabled(upThrough: half) : .disabled)
        .onChange(of: page) { _, now in
            showingHistory = false
            detent = .large
            liftTask?.cancel(); lowerTask?.cancel()
            liftedForTyping = now == .record(full: false)
            wantsKeyboard = now != .translate
        }
        .onChange(of: showingHistory) { _, on in if on { detent = .large } }
    }

    private var translate: some View {
        PullUpTranslateView(session: session, lookup: lookup, packs: packs,
                            onBigDisplay: onBigDisplay,
                            onShowHistory: { showingHistory = true },
                            onClose: onClose)
    }

    /// 半屏点输入框：一次只动一样——弹层先升到整屏，停稳了键盘再上来。
    /// 原来两样一起（系统自己把弹层顶上去）：输入条冲到半空再落回来，卡片闪没一下
    private func liftForTyping() {
        lowerTask?.cancel()
        liftedForTyping = true
        detent = .large
        liftTask?.cancel()
        liftTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 80 : 240))
            guard !Task.isCancelled else { return }
            focusRequest += 1
        }
    }

    /// 回来也是一次一样：键盘先下去，弹层再落回半屏
    private func fieldFocusChanged(_ on: Bool) {
        lowerTask?.cancel()
        guard !on, liftedForTyping else { return }
        lowerTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 80 : 300))
            guard !Task.isCancelled else { return }
            liftedForTyping = false
            if isRecord, !showingHistory { detent = half }
        }
    }

    private var record: some View {
        StreamView(session: session, onBack: onClose, onOpenHistory: {}, onAdd: onAdd, onBigDisplay: onBigDisplay,
                   toolbarHandledByParent: true,
                   inSheet: true,
                   onFieldFocus: fieldFocusChanged,
                   // 半屏时打字：弹层升到整屏、盖住对面那半。发完就收键盘，弹层落回半屏，对面马上看到这句
                   closesKeyboardAfterSend: liftedForTyping,
                   beforeTyping: detent == .large ? nil : { liftForTyping() },
                   focusRequest: focusRequest,
                   // 对话记录一打开，键盘跟着弹层一起上来，不用再点一下输入框
                   focusOnAppear: {
                       guard wantsKeyboard else { return false }
                       wantsKeyboard = false
                       return true
                   })
            .containerBackground(.clear, for: .navigation)
            .navigationTitle("对话记录")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(SheetSubtitle(text: Text(verbatim: "\(session.me.nativeName) ⇄ \(session.them.nativeName) · \(String(localized: "\(session.turns.count) 条"))")))
            .toolbar {
                if !session.turns.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: session.transcript()) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("分享对话")
                    }
                }
                DoneToolbarItem {
                    dismissKeyboard()
                    onClose()
                }
            }
    }
}

private struct SheetSubtitle: ViewModifier {
    let text: Text
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.navigationSubtitle(text) } else { content }
    }
}
