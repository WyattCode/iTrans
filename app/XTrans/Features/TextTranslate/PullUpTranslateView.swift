import NaturalLanguage
import SwiftData
import SwiftUI
import UIKit

/// 直板机竖屏的文本翻译弹层（设计稿 design/flow-text-interactive 方案 M，用户选的）。
/// 从面对面页「⋯」→ 文本翻译打开。装在 `PullUpSheet` 里（和「加入对话」同一种系统弹层），**只有整屏**。
/// 这一页只给自己看：没有半屏，也没有给对面看的那一行。
struct PullUpTranslateView: View {
    let session: ConversationSession
    let lookup: TextLookup
    let packs: LanguagePackStore?
    let onBigDisplay: (BigDisplayRequest) -> Void
    let onShowHistory: () -> Void
    let onClose: () -> Void

    var body: some View {
        TranslateCards(session: session, lookup: lookup, packs: packs, inSheet: true, onBigDisplay: onBigDisplay)
            .background { PageBackground() }
            .containerBackground(.clear, for: .navigation)
            .navigationTitle("文本翻译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismissKeyboard()
                        onShowHistory()
                    } label: { Image(systemName: BarSymbol.history) }
                    .accessibilityLabel("历史")
                }
                // ✕ 关掉这一页回面对面（和「加入对话」一样）。正在写的那句关掉时存成卡，不会丢
                CloseToolbarItem { onClose() }
            }
            .translationModalHost()          // 在卡片上选了没下载的语言：系统下载窗从这里弹出
    }
}

/// 卡片翻译的内容（方案 M「卡片叠放」）：做好的卡从上往下叠，最下面一张正在写。直板机弹层和 Duo 的整页共用。
/// 做好的卡平时收成「原文 + 译文」两行，点一下展开全部操作（整张叠着时，键盘一起来上一句只剩半张）。
///
/// 规矩（用户嫌上一版「一打字就卡、按钮乱飞」之后定的，别改回去）：
/// - 单卡把键盘上方的空间分给两种语言，已有记录时整叠紧凑排列，键盘升降不切换控件。
/// - **按钮的位置固定**：麦克风 ⇄ 清除、麦克风 ⇄ 朗读在同一个格子里原地换；底下一排动作一直在，没内容时变淡。
/// - 键盘回车 / 「下一句」：把这句推上去、下面换一张空卡，键盘留着（或跟着回来）接着打下一句。空卡上按回车只收键盘。
///   往下拉：只收键盘，这句留在卡里（还能改）。
///   关掉这一页时没推上去的那句存成卡。
///
/// 这里查的句子不进正在进行的对话，单独存成一条历史（见 `TextLookup`）。
struct TranslateCards: View {
    let session: ConversationSession
    let lookup: TextLookup
    let packs: LanguagePackStore?
    /// 矮的屏（Duo 外屏 / 内屏横放）：字小一号、留白收紧，键盘起来后正在写的卡还放得下
    var compact = false
    var inSheet = false
    let onBigDisplay: (BigDisplayRequest) -> Void
    /// 输入框拿到 / 丢掉焦点
    var onFocus: (Bool) -> Void = { _ in }

    @FocusState private var focused: Bool
    /// 打开这一页自动要过键盘了（只要一次：从历史页返回不再弹）
    @State private var openedWithKeyboard = false
    @State private var focusTask: Task<Void, Never>?
    @State private var onScreen = false
    @State private var userScrolling = false
    /// 翻到上面看旧卡、离开了底部
    @State private var scrolledAway = false
    /// 甩出去还在惯性滑动时打了字：滑动停下再滚回去（滑动途中发的滚动会被系统吞掉）
    @State private var typedWhileCoasting = false
    /// 点开看全部操作的那张旧卡，同一时间只开一张
    @State private var expandedCard: UUID?
    /// 键盘开着时这一块、这张写字卡的高度：收了键盘，卡里的字还按它们排
    @State private var typingViewport: CGFloat?
    @State private var typingCard: CGFloat?
    @State private var cardHeight: CGFloat = 0
    /// 连续输入时可以淡显上一句，切换语言后不再沿用。
    @State private var lastPreview: (text: String, from: LanguageOption, to: LanguageOption)?
    @State private var copiedKey: String?
    @State private var copyTask: Task<Void, Never>?
    @State private var savedKeys: Set<String> = []
    @State private var dictionary: DictionaryTerm?
    @State private var message: LocalizedStringKey?
    @State private var flashTask: Task<Void, Never>?
    /// 用下面那种语言听写时把卡片上下对调过：这句推上去后换回来
    @State private var swappedForMic = false
    /// 正在写的卡看不看得见：「下一句」的一瞬间先藏起来，新卡走上去之后再淡出来
    @State private var writingShown = true
    @State private var showWritingTask: Task<Void, Never>?
    /// 键盘正在升 / 降：这段时间整叠卡交给系统带着走，自己不滚（自己滚是一下子到位的，卡片会先瞬移、键盘后到）
    @State private var keyboardMoving = false
    @State private var keyboardMoveTask: Task<Void, Never>?

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 收起的旧卡里两行字的高度，跟着系统字号放大
    @ScaledMetric(relativeTo: .body) private var summaryLines: CGFloat = 42
    @ScaledMetric(relativeTo: .title) private var regularSize: CGFloat = 28
    @ScaledMetric(relativeTo: .title2) private var compactSize: CGFloat = 22
    @ScaledMetric(relativeTo: .title3) private var promptSize: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var readingHeight: CGFloat = 16

    /// 一张卡上的内容（做好的卡和正在写的这张共用同一套按钮）
    private struct Content {
        var key: String
        var source: String
        var translation: String?
        var from: LanguageOption
        var to: LanguageOption
    }

    private var textSize: CGFloat { compact ? compactSize : regularSize }
    private var draft: String { session.draft }
    private var dictating: Bool { session.dictating != nil }
    // 矮屏的一行至少要和 44pt 的麦克风同高。放大辅助字号时，完整结果卡仍按系统字号显示。
    private var editorSize: CGFloat { compact ? min(34, textSize) : textSize }
    private var promptFont: Font { .system(size: compact ? min(30, promptSize * 0.86) : promptSize) }
    private var cardInsets: EdgeInsets {
        EdgeInsets(top: compact ? 6 : 12, leading: 18, bottom: compact ? 6 : 10, trailing: 12)
    }
    private var languageHeight: CGFloat { compact ? 28 : 32 }
    /// 矮屏上 ✕（语言那行右端）和下面的朗读键会挨在一起：隔开一点
    private var clearGap: CGFloat { compact ? 8 : 0 }
    private var dividerInset: CGFloat { compact ? 0 : 4 }
    private var swapAnimation: Animation { reduceMotion ? .easeInOut(duration: 0.12) : .smooth(duration: 0.18) }
    private var swapTransition: AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity) }

    // MARK: 版面

    var body: some View {
        VStack(spacing: 8) {
            noticeLine
            cards
            if let message {
                Text(message).font(Theme.caption).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.2), value: message != nil)
        .sheet(item: $dictionary) { DictionaryView(term: $0.term).ignoresSafeArea() }
        .onAppear {
            lookup.present(.cards)
            onScreen = true
            focusOnOpen()
        }
        .onDisappear {
            onScreen = false
            if dictating { session.cancelAll() }
            if lookup.surface == .cards {
                commitDraft()          // 真正关闭时才定稿，转成横屏则继续编辑
                lookup.end(keepTranslating: true)
            }
            focusTask?.cancel()
            expandedCard = nil
            copyTask?.cancel()
            showWritingTask?.cancel()
            keyboardMoveTask?.cancel()
            flashTask?.cancel()
            writingShown = true
            copiedKey = nil
            keyboardMoving = false
            message = nil
            session.stopSpeaking()
        }
        .onChange(of: dictating) { _, active in
            // 语音权限被拒绝或没听到声音时没有定稿回调，下面的麦克风也要恢复原来的方向。
            if !active, draft.isEmpty { restoreSwap() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardWillMove() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardWillMove() }
        .onChange(of: focused) { _, now in
            onFocus(now)
            // 焦点一变键盘就要动：不等系统的通知，先记上（通知比版面变化来得晚时，卡片会被自己那一下滚动先瞬移过去）
            if now != KeyboardVisibility.shared.isVisible { keyboardWillMove() }
            guard now else { return }
            if dictating { session.cancelAll() }          // 听写到一半改用打字：听到的字留在框里接着改
            session.dismissNotice()
        }
    }

    @ViewBuilder
    private var noticeLine: some View {
        if let notice = session.notice {
            HStack(spacing: 8) {
                switch notice {
                case .noSpeech: Text(Strings.noSpeech(session.me, own: true))
                case .microphoneDenied, .speechDenied:
                    Text("麦克风或语音识别没有权限")
                    Button("打开设置") { PermissionCenter.openSystemSettings() }.fontWeight(.semibold)
                case .recognizerUnavailable(let reason): Text(reason)
                }
            }
            .font(Theme.caption)
            .foregroundStyle(Theme.sub)
            .padding(.horizontal, 20)
        }
    }

    /// 输入框始终在懒加载区外，翻旧卡时不销毁输入框和拼音组合状态。
    private var cards: some View {
        GeometryReader { viewport in
            cardList(height: viewport.size.height)
        }
    }

    /// 只按安全区内的实际高度排版，不预测键盘高度。两侧各给麦克风留出至少 44pt。
    struct EditorLayout {
        let top: CGFloat
        let bottom: CGFloat = 12
        let height: ClosedRange<CGFloat>
        let inputLines: Int
        /// 打字时写字卡大致多高（还没弹过键盘时，字按它排）
        let typedCard: CGFloat

        /// `typing`：键盘开着时的可视高度
        /// `reserved`：一张收起的旧卡（两行）连间距的高度；`cards`：有几张旧卡
        init(viewport: CGFloat, single: Bool, controls: CGFloat, lineHeight: CGFloat, reserved: CGFloat? = nil, cards: Int = 1,
             typing: CGFloat? = nil) {
            top = single ? 12 : 6
            let available = max(0, viewport - top - bottom)
            let maximum = max(controls + 2 * 44, available)
            let lowest = Self.lowest(available, single: single, reserved: reserved, cards: cards)
            height = lowest...maximum
            // 还没弹过键盘（实体键盘、一直没点输入框）时，按直板机打字时的大致高度排
            let typed = max(0, min(viewport, typing ?? 420) - top - bottom)
            typedCard = max(controls + 2 * 44, Self.lowest(typed, single: single, reserved: reserved, cards: cards))
            // 按完整行滚动，避免语言标签下方露出上一行的半截字。
            // 行数也按打字时算：收键盘时原文不多露一行、下面的东西不被推走
            let lines = typing == nil ? maximum : min(maximum, max(controls + 2 * 44, typed))
            let room = (lines - controls) / 2
            inputLines = Int(min(4, max(1, (room + 0.5) / lineHeight)))
        }

        /// 写字卡铺到键盘上方 / 收键盘后铺到底（很高的屏幕到 760 为止）。有旧卡时把它们的位置让出来；
        /// 旧卡多了写字卡也不再缩得比一张旧卡时的基本高度（480）小，上面的滚动看
        private static func lowest(_ available: CGFloat, single: Bool, reserved: CGFloat?, cards: Int) -> CGFloat {
            let full = min(760, available)
            guard !single else { return full }
            guard let reserved else { return 0 }
            return max(0, min(480, available) - reserved, full - CGFloat(cards) * reserved)
        }
    }

    private func cardList(height: CGFloat) -> some View {
        let single = lookup.items.isEmpty
        let spacing: CGFloat = compact ? 10 : 14
        let labels = 2 * languageHeight + (compact ? min(22, readingHeight) : readingHeight) + 2
        let controls = cardInsets.top + cardInsets.bottom + labels + clearGap + 40 + 2 * dividerInset + 44
        let lineHeight = UIFont.systemFont(ofSize: editorSize, weight: .bold).lineHeight
        // 收起的旧卡：上下内边距 + 两行字（不矮于朗读钮的 44）
        let layout = EditorLayout(viewport: height, single: single, controls: controls, lineHeight: lineHeight,
                                  reserved: cardInsets.top + cardInsets.bottom + max(44, summaryLines) + spacing,
                                  cards: lookup.items.count, typing: typingViewport)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: spacing) {
                    if !single {
                        LazyVStack(spacing: spacing) {
                            ForEach(lookup.items) { turn in
                                // 新卡直接上移，避免与下面淡入的输入卡重叠。
                                turnCard(turn)
                                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                            }
                        }
                        .transition(.identity)
                    }
                    DraftCard(session: session, shown: writingShown, onType: {
                        // 翻上去看旧卡时键盘还开着，接着打字：滚回正在写的这张，不然整张在键盘后面，打什么看不见
                        guard focused, scrolledAway, !keyboardMoving else { return }
                        if userScrolling { typedWhileCoasting = true }
                        else { revealWriting(proxy, height: height, bottom: layout.bottom) }
                    }) { empty in
                        writingCard(layout: layout, empty: empty)
                    }
                    // 清空卡片和隐藏都不带动画，避免占位字与刚定稿的译文重叠。新卡出现时才淡入。
                    .transaction(value: lookup.items.count) { $0.animation = nil }
                    .opacity(writingShown ? 1 : 0)
                    .animation(writingShown ? .easeOut(duration: reduceMotion ? 0.12 : 0.2) : nil, value: writingShown)
                    .padding(.bottom, layout.bottom)
                    .id("writing")
                }
                .padding(.horizontal, 16)
                .padding(.top, layout.top)
                // 上面的卡还会长高（刚推上去的那张译文、读音陆续出来）：正在写的卡留在原地，长出来的往上顶
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight in
                    if contentHeight > height + 0.5, focused, !userScrolling { proxy.scrollTo("writing", anchor: .bottom) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // 卡片滚上去到这一块的顶边就收住：不然会从标题栏后面透出来，和左右两个按钮叠在一起。
            // 渐隐放长到 28pt：原来 6pt，被顶上去的卡像被一刀切掉，顶上还露一小截「⇅」（真机录屏）
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: single ? 10 : 28)
                    Color.black
                }
                .padding(.bottom, -120)
            }
            // 键盘后面那一截（contentInsets.bottom）不算看得见
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height + $0.contentInsets.bottom - $0.visibleRect.maxY > 8 } action: { _, away in
                scrolledAway = away
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // 平时底边不动（上面的卡长高往上顶）。展开着旧卡时改成顶边不动：写字卡现在铺到底，
            // 底边不动的话旧卡会先朝上冲出屏幕再滚回来（录屏里看到）
            .defaultScrollAnchor(expandedCard == nil ? .bottom : .top, for: .sizeChanges)
            .dismissKeyboardInScrollArea()
            // 打着字时这一块变了大小（Duo 打开 / 合上 / 转向）：正在写的卡跟着回到键盘上面，不然它落在键盘后面
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                guard focused, !userScrolling else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard onScreen, focused, !userScrolling else { return }
                    // 键盘正在上来（卡片原来没占满、不用滚的时候系统不会带着它走）：用和键盘差不多的节奏滚过去，
                    // 卡片是被键盘「推」上去的。不带动画的话卡片先瞬移到位、键盘后到（真机录屏 + 模拟器都复现了）
                    if keyboardMoving, !reduceMotion {
                        withAnimation(.smooth(duration: 0.38)) { proxy.scrollTo("writing", anchor: .bottom) }
                    } else {
                        proxy.scrollTo("writing", anchor: .bottom)
                    }
                }
            }
            // 键盘停稳之后对一次位置（系统只保证输入框露出来，「下一句」那一排可能还差一点）：带动画，不瞬移
            .onChange(of: height) { _, now in noteTyping(viewport: now) }
            .onChange(of: keyboardMoving) { _, moving in
                if !moving { noteTyping(viewport: height) }
                guard !moving, focused, !userScrolling else { return }
                withAnimation(reduceMotion ? .reduced : .easeOut(duration: 0.2)) { proxy.scrollTo("writing", anchor: .bottom) }
            }
            // 手指正拖着（往下拉收键盘、翻之前的卡）时不抢着滚回去：抢了键盘会卡在半路
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                // 手指又按上来了：以手为准，刚才记的那一笔作废
                if phase == .tracking || phase == .interacting { typedWhileCoasting = false }
                guard phase == .idle, typedWhileCoasting else { return }
                typedWhileCoasting = false
                if focused, scrolledAway, !keyboardMoving { revealWriting(proxy, height: height, bottom: layout.bottom) }
            }
            // 展开一张旧卡：键盘收掉、版面排稳之后，把它整张露出来
            .onChange(of: expandedCard) { _, id in
                guard let id else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(360))
                    guard onScreen, expandedCard == id, !userScrolling else { return }
                    withAnimation(reduceMotion ? .reduced : .easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                }
            }
            .onChange(of: lookup.items.count) { _, _ in
                expandedCard = nil
                Task { @MainActor in
                    await Task.yield()
                    guard onScreen, !userScrolling else { return }
                    // 不带滚动动画：新卡还在排版，带动画会滚到旧位置就停，「下一句」那一排落到键盘后面
                    proxy.scrollTo("writing", anchor: .bottom)
                    // 第一张卡：之前整叠还放得下、不用滚，这一下滚的时候新高度还没排好，滚了个空——
                    // 正在写的卡下半截和「下一句」落在键盘后面（走查看到）。排好之后再对一次
                    try? await Task.sleep(for: .milliseconds(80))
                    if onScreen, !userScrolling { proxy.scrollTo("writing", anchor: .bottom) }
                }
            }
            // 翻着上面的旧卡时点了输入框：回到正在写的这张
            .onChange(of: focused) { _, now in
                guard now else { return }
                // 回来打字：展开着的旧卡收回去，把地方让给正在写的这张
                withAnimation(reduceMotion ? .reduced : .smooth(duration: 0.3)) { expandedCard = nil }
                Task { @MainActor in
                    await Task.yield()
                    // 键盘已经在了（翻着旧卡点回输入框）才自己滚；键盘正要上来时跟着键盘走
                    guard onScreen, focused, !userScrolling, KeyboardVisibility.shared.isVisible, !keyboardMoving else { return }
                    withAnimation(reduceMotion ? .reduced : .easeOut(duration: 0.2)) { proxy.scrollTo("writing", anchor: .bottom) }
                }
            }
        }
    }

    /// 滚到正在写的卡。卡比可视区还高时露出上半截（输入框在那儿）
    private func revealWriting(_ proxy: ScrollViewProxy, height: CGFloat, bottom: CGFloat) {
        let fits = cardHeight + bottom <= height + 0.5
        withAnimation(reduceMotion ? .reduced : .easeOut(duration: 0.2)) {
            proxy.scrollTo("writing", anchor: fits ? .bottom : .top)
        }
    }

    private func noteTyping(viewport: CGFloat? = nil) {
        guard focused, !keyboardMoving, KeyboardVisibility.shared.isVisible else { return }
        if let viewport { typingViewport = viewport }
        if cardHeight > 0 { typingCard = cardHeight }
    }

    // MARK: 正在写的卡

    /// 里面的东西最多占 `cap` 高（打字时的高度）；本身放不下（比如语音说了一长段）时照样往下长
    private struct TypedHeight: Layout {
        let cap: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let offered = proposal.height else { return subviews[0].sizeThatFits(proposal) }
            let natural = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
            return subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: min(offered, max(cap, natural))))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    /// 只在这张卡里观察草稿，避免每打一个字就让上面的旧卡重新排版。
    private struct DraftCard<Card: View>: View {
        let session: ConversationSession
        let shown: Bool
        /// 草稿变了（打了字 / 删了字）。监听放在这里面：外面读草稿的话，整列旧卡跟着每个字重排
        let onType: () -> Void
        @ViewBuilder let card: (Bool) -> Card
        @State private var settledEmpty = true

        var body: some View {
            let blank = session.draft.isEmpty
            card(blank && (!shown || settledEmpty))
                .onChange(of: session.draft) { _, _ in onType() }
                .task(id: blank) {
                    guard blank else { settledEmpty = false; return }
                    // 微信键盘选候选字时会短暂清空输入框，避免占位字和麦克风闪回。
                    // 刚打开或点了「下一句」直接显示空卡，选字上屏或退出时系统会取消等待。
                    if shown, !settledEmpty { try? await Task.sleep(for: .milliseconds(90)) }
                    if !Task.isCancelled { settledEmpty = true }
                }
        }
    }

    private func writingCard(layout: EditorLayout, empty: Bool) -> some View {
        let pair = lookup.writingPair
        // 框里只有还没选字的拼音：没有东西在翻，不显示「正在翻译」的三个点
        let composingOnly = !empty && session.previewDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let live = !empty && !composingOnly
        let canCommit = live && !session.composingDraft
        // 旧译文只用来淡显过渡，不能拿它朗读、收藏或反向重写新的一句。
        let current = live ? session.currentCardTranslation : nil
        let previous = lastPreview.flatMap {
            $0.from == pair.from && $0.to == pair.to ? $0.text : nil
        }
        let translation = current ?? (live && (session.preview == .loading || session.composingDraft) ? previous : nil)
        let content = Content(key: "writing", source: session.previewDraft, translation: current, from: pair.from, to: pair.to)
        let hearingTop = dictating && session.dictating?.id == pair.from.id
        let hearingBottom = dictating && !hearingTop
        return card(height: layout.height) {
            // 收键盘多出来的高度落在「下一句」上面：字和分隔线跟打字时一个位置
            TypedHeight(cap: (typingCard ?? layout.typedCard) - (cardInsets.top + cardInsets.bottom + 44)) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        languageMenu(pair.from, top: true, of: nil)
                        Spacer(minLength: 8)
                        // 和旧卡的收起箭头同一个位置
                        if !empty, !hearingTop { clearButton.transition(.opacity) }
                    }
                    .animation(swapAnimation, value: empty)
                    HStack(spacing: 4) {
                        TextField(text: draftBinding,
                                  prompt: Text(Strings.enterText(pair.from, own: true)).font(promptFont).foregroundStyle(empty ? Theme.mut : .clear),
                                  axis: .vertical) { Text(Strings.enterText(pair.from, own: true)) }
                            .font(.system(size: editorSize, weight: .bold))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1...layout.inputLines)
                            .focused($focused)
                            .submitLabel(.next)
                            .onSubmit { returnPressed() }
                            .refocusOnActive($focused)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .refocusOnTap($focused)
                        // 同一个格子：麦克风（空）⇄ 朗读原文（有字；拼音还没选字时是淡的）⇄ 停止（正在听）
                        ZStack {
                            if hearingTop { stopButton.transition(swapTransition) }
                            else if empty { micButton(top: true, language: pair.from).transition(swapTransition) }
                            else {
                                playButton(session.previewDraft, language: pair.from, translated: false)
                                    .opacity(canCommit ? 1 : 0.62)
                                    .disabled(!canCommit)
                                    .transition(swapTransition)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .animation(swapAnimation, value: hearingTop ? 2 : (empty ? 0 : 1))
                    }
                    .frame(minHeight: 44, maxHeight: .infinity, alignment: .leading)
                    .padding(.top, clearGap)
                    // 有字的时候光对调语言没用：方向是跟着字的语言走的，调完又被认回去，按钮像坏的（走查时点了两次都没反应）。
                    // 所以和做好的卡一样：把译文放到上面，反过来翻
                    swapDivider {
                        if let current { rewrite(current, from: pair.to, to: pair.from) }
                        else { lookup.swapCard() }
                    }
                    .disabled(!empty && current == nil)
                    languageMenu(pair.to, top: false, of: nil)
                    HStack(spacing: 4) {
                        ZStack(alignment: .topLeading) {
                            if empty {
                                // 点下面这半 = 用下面那种语言打字：上下对调再要键盘
                                Button {
                                    lookup.swapCard()
                                    focused = true
                                } label: {
                                    Text(Strings.enterText(pair.to, own: true))
                                        .font(promptFont)
                                        .foregroundStyle(Theme.mut)
                                        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                // 走的时候直接走：淡出的话会和接着出来的「…」/ 译文叠在一起
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                            } else if composingOnly {
                                Color.clear.frame(maxWidth: .infinity, minHeight: 44)
                            } else if let translation {
                                translationText(translation, stale: current == nil, limited: true)
                                    .allowsHitTesting(current != nil)
                                    .accessibilityHidden(current == nil)
                                    .transition(.opacity)
                            } else if session.preview == .failed {
                                Text("预览没翻出来，点「下一句」再试").font(Theme.caption).foregroundStyle(Theme.sub)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            } else {
                                ThinkingDots().frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                        .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.18), value: empty)
                        // 同一个格子：麦克风（空）⇄ 朗读（有字；译文没出来时是淡的）
                        ZStack {
                            if hearingBottom { stopButton.transition(swapTransition) }
                            else if empty { micButton(top: false, language: pair.to).transition(swapTransition) }
                            else {
                                playButton(current ?? "", language: pair.to, translated: true)
                                    .opacity(current == nil ? 0.62 : 1)
                                    .disabled(current == nil)
                                    .transition(swapTransition)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .animation(swapAnimation, value: hearingBottom ? 2 : (empty ? 0 : 1))
                    }
                    .frame(minHeight: 44, maxHeight: .infinity, alignment: .leading)
                    // 读音这一行一直占着位置：有没有读音，卡片都一样高
                    let reading = translation.flatMap { Reading.line(for: $0, languageID: pair.to.id) }
                    Text(reading ?? " ")
                        .font(Theme.caption)
                        .dynamicTypeSize(...(compact ? DynamicTypeSize.xxxLarge : .accessibility5))
                        .foregroundStyle(Theme.mut)
                        .lineLimit(1)
                        .padding(.top, 2)
                        .accessibilityLabel(reading.map { "读音：\($0)" } ?? "")
                        .accessibilityHidden(reading == nil)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            // 这一排一直在：没内容时变淡、点不动，不是消失再出现
            actionRow(content, nextEnabled: canCommit)
                .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.2), value: canCommit)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            cardHeight = $0
            noteTyping()
        }
        .onChange(of: session.preview) { _, now in
            if copiedKey == "writing" { copiedKey = nil }
            if case .ready(let text) = now {
                lastPreview = (text, pair.from, pair.to)
            } else if now != .loading { lastPreview = nil }
        }
    }

    private var draftBinding: Binding<String> {
        Binding(get: { session.draft }, set: { text in
            let composing = TextComposition.isComposing
            // 多行输入框上回车可能直接插一个换行（不走 onSubmit）：一样算回车
            switch TextComposition.returnKey(text, after: session.draft) {
            case .pressed: returnPressed(); return
            case .echo: return
            case .none: break
            }
            // 收键盘时输入框会把同样的字再写一遍：不重翻（不然译文要白白变淡一下）
            if composing == session.composingDraft, text == session.draft { return }
            session.updateDraft(text, composing: composing)
        })
    }

    // MARK: 做好的卡

    /// 一张旧卡：收起和展开是同一张卡换里面的内容，高度跟着动、超出的部分裁掉。
    /// 做成两张卡互换的话，过渡里新旧两层字和下面的写字卡会叠在一起。
    private func turnCard(_ turn: Turn) -> some View {
        let expanded = expandedCard == turn.id
        // 旧内容立刻撤掉，新内容晚一点淡入：两层字不会同时看得见
        let swap = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)),
                                            removal: .opacity.animation(.linear(duration: 0.01)))
        return card(done: true) {
            if expanded {
                VStack(alignment: .leading, spacing: 0) { resultContent(turn) }.transition(swap)
            } else {
                summaryContent(turn).transition(swap)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { if !expanded { expand(turn.id) } }
        .accessibilityElement(children: .contain)
        .accessibilityHint(expanded ? Text(verbatim: "") : Text("点按展开全部操作"))
        .accessibilityAction { if !expanded { expand(turn.id) } }
    }

    private func summaryContent(_ turn: Turn) -> some View {
        let to = lookup.language(to: turn)
        let wrap = dynamicTypeSize.isAccessibilitySize
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(turn.sourceText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.sub)
                if let translated = turn.translatedText {
                    Text(translated)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.themText)
                } else if case .failed = turn.state {
                    Button { lookup.retry(turn.id) } label: {
                        Label("翻译失败，点按重试", systemImage: "arrow.clockwise")
                            .font(Theme.caption).foregroundStyle(Theme.err)
                            .contentShape(Rectangle().inset(by: -8))
                    }
                    .buttonStyle(.plain)
                } else {
                    ThinkingDots()
                }
            }
            .lineLimit(wrap ? nil : 1)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            // 能点开的记号（和展开后右上角的收起箭头对应）
            Image(systemName: "chevron.down")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.sub)
                .accessibilityHidden(true)
            if let translated = turn.translatedText {
                playButton(translated, language: to, translated: true)
            }
        }
    }

    private func expand(_ id: UUID) {
        focused = false
        Haptics.selection()
        withAnimation(reduceMotion ? .reduced : .smooth(duration: 0.3)) { expandedCard = id }
    }

    private var collapseButton: some View {
        Button {
            withAnimation(reduceMotion ? .reduced : .smooth(duration: 0.3)) { expandedCard = nil }
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.sub)
                .frame(width: 44, height: languageHeight)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起")
    }

    @ViewBuilder
    private func resultContent(_ turn: Turn) -> some View {
        let from = lookup.language(from: turn), to = lookup.language(to: turn)
        let content = Content(key: turn.id.uuidString, source: turn.sourceText, translation: turn.translatedText, from: from, to: to)
        HStack {
            languageMenu(from, top: true, of: content)
            Spacer(minLength: 8)
            collapseButton
        }
        HStack(alignment: .top, spacing: 4) {
            Text(turn.sourceText)
                .font(.system(size: textSize, weight: .bold))
                .foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            playButton(turn.sourceText, language: from, translated: false)
        }
        swapDivider { rewrite(content.translation ?? "", from: to, to: from) }
            .disabled(content.translation == nil)
        languageMenu(to, top: false, of: content)
        HStack(alignment: .top, spacing: 4) {
            if let translated = turn.translatedText {
                translationText(translated, stale: false, limited: false)
                playButton(translated, language: to, translated: true)
            } else if case .failed = turn.state {
                Button { lookup.retry(turn.id) } label: {
                    Label("翻译失败，点按重试", systemImage: "arrow.clockwise")
                        .font(Theme.caption).foregroundStyle(Theme.err)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ThinkingDots().frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        // 读音这一行和正在写的卡一样一直占着位置：推上去的那一下卡片不变矮（原来会缩一截，下面的按钮跟着跳）
        let reading = turn.translatedText.flatMap { Reading.line(for: $0, languageID: to.id) }
        Text(reading ?? " ")
            .font(Theme.caption)
            .foregroundStyle(Theme.mut)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
            .accessibilityLabel(reading.map { "读音：\($0)" } ?? "")
            .accessibilityHidden(reading == nil)
        actionRow(content)
            .opacity(turn.translatedText == nil ? 0.42 : 1)
            .allowsHitTesting(turn.translatedText != nil)
    }

    // MARK: 卡片的零件

    /// 卡片和「加入对话」里的磁贴同一种底和边
    /// `done`：做好的卡底色淡一档，正在写的那张一眼认得出（白天模式下原来两种卡一样白）
    private func card<V: View>(done: Bool = false, height: ClosedRange<CGFloat>? = nil, @ViewBuilder _ content: () -> V) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) { content() }
            .padding(cardInsets)
            .frame(maxWidth: .infinity, minHeight: height?.lowerBound, maxHeight: height?.upperBound, alignment: .topLeading)
            .background(reduceTransparency ? AnyShapeStyle(Theme.fg.opacity(done ? 0.08 : 0.12)) : AnyShapeStyle(Theme.glassFill.opacity(done ? 0.6 : 1)), in: shape)
            .overlay(shape.strokeBorder(Theme.glassBorder, lineWidth: 0.5))
    }

    private func languageMenu(_ selected: LanguageOption, top: Bool, of content: Content?) -> some View {
        Menu {
            ForEach(LanguageOption.all) { language in
                Button { pickLanguage(language, replacing: selected, top: top, of: content) } label: {
                    if language == selected { Label(language.nativeName, systemImage: "checkmark") }
                    else if packs?.status(of: language) == .downloadable { Text("\(language.nativeName)（需下载）") }
                    else { Text(language.nativeName) }
                }
                .disabled(packs?.status(of: language) == .downloadable && packs?.isDownloading == true)
            }
        } label: {
            HStack(spacing: 4) {
                Text(selected.nativeName)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(.footnote).weight(.semibold))
            .foregroundStyle(Theme.sub)
            .frame(minHeight: languageHeight)
            .contentShape(Rectangle().inset(by: -6))
        }
        .menuOrder(.fixed)          // 菜单常常向上弹：不固定的话系统会把顺序倒过来
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel(top ? "原文语言：\(selected.nativeName)" : "译文语言：\(selected.nativeName)")
    }

    private func pickLanguage(_ language: LanguageOption, replacing selected: LanguageOption, top: Bool, of content: Content?) {
        if let packs, packs.status(of: language) == .downloadable {
            guard !packs.isDownloading else { Haptics.warning(); return }
            let original = lookup.writingPair
            let originalDraft = draft
            Task { @MainActor in
                await packs.download(language)
                guard onScreen else { return }
                guard packs.status(of: language) == .installed else {
                    flash("没有下载成功。可以稍后再试，或到系统设置里管理翻译语言。")
                    return
                }
                // 等待系统下载期间可能已经改过草稿、换过方向，不能用旧卡片盖掉新输入。
                guard draft == originalDraft, lookup.writingPair == original, !dictating, !session.composingDraft else { return }
                if language == selected, content == nil {
                    // 补装当前语言包后重试原稿，不打断还在选字的输入法。
                    if !session.composingDraft, !draft.isEmpty { session.updateDraft(draft) }
                } else {
                    apply(language, top: top, of: content)
                }
            }
        } else if language != selected {
            apply(language, top: top, of: content)
        }
    }

    /// `content`：在做好的卡上换语言 = 用新语言把这句重新写一张（原来那张留着）
    private func apply(_ language: LanguageOption, top: Bool, of content: Content?) {
        Haptics.selection()
        guard let content else { lookup.chooseCard(language, top: top); return }
        let pair = TextLookup.replacing(language, top: top, in: (content.from, content.to))
        rewrite(content.source, from: pair.from, to: pair.to)
    }

    /// 把一段字放回正在写的卡（做好的卡上点对调 / 换语言）：译文跟着预览出来，「下一句」推上去
    private func rewrite(_ text: String, from: LanguageOption, to: LanguageOption) {
        guard !text.isEmpty else { return }
        lastPreview = nil
        lookup.rewriteCard(text, from: from, to: to)
    }

    private func swapDivider(_ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(Theme.fg.opacity(0.14)).frame(height: 1)
            Button {
                Haptics.selection()
                action()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.fg)
                    .frame(width: 40, height: 40)
                    .glass(in: Circle(), interactive: true)
                    .contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("交换语言")
            Rectangle().fill(Theme.fg.opacity(0.14)).frame(height: 1)
        }
        .padding(.vertical, dividerInset)
        .padding(.trailing, 8)
    }

    /// `limited`：编辑时预览最多四行，放不下时缩小。定稿后显示完整译文。
    private func translationText(_ text: String, stale: Bool, limited: Bool) -> some View {
        Text(text)
            .font(.system(size: limited ? editorSize : textSize, weight: .bold))
            .foregroundStyle(Theme.themText)
            .opacity(stale ? 0.6 : 1)
            .lineLimit(limited ? 4 : nil)
            .minimumScaleFactor(limited ? 0.6 : 1)
            .fixedSize(horizontal: false, vertical: !limited)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func playButton(_ text: String, language: LanguageOption, translated: Bool) -> some View {
        let reading = session.isReading(text, in: language)
        return Button {
            session.toggleReading(text, in: language)
        } label: {
            Image(systemName: reading ? "stop.fill" : "play.fill")
                // 和同一个位置上的麦克风按钮同一种玻璃圆钮：原来是实心的黑圆 / 亮蓝圆，白天模式下在浅色卡片上很扎眼（本人反馈）
                .font(.system(size: 14))
                .foregroundStyle(Theme.fg)
                .frame(width: 40, height: 40)
                .glass(in: Circle(), tint: translated ? Theme.themFill.opacity(0.5) : Theme.control, interactive: true)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(reading ? "停止朗读" : translated ? "朗读译文" : "朗读原文")
    }

    private func micButton(top: Bool, language: LanguageOption) -> some View {
        Button { listen(top: top) } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg)
                .frame(width: 40, height: 40)
                .glass(in: Circle(), tint: top ? Theme.control : Theme.themFill.opacity(0.5), interactive: true)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("用\(language.nativeName)说")
    }

    private var stopButton: some View {
        Button { session.stopListening() } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .primaryGlass(in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("停止聆听")
    }

    private var clearButton: some View {
        Button {
            if dictating { session.cancelAll() }
            session.updateDraft("")
            lastPreview = nil
            restoreSwap()
        } label: {
            // 输入框里常见的灰色小 ⓧ，不带圆钮底：和页面右上角关页面的 ✕ 分得开
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.mut.opacity(0.6))
                .frame(width: 44, height: languageHeight)
                .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除")
    }

    // MARK: 一排动作

    private func actionRow(_ content: Content, nextEnabled: Bool? = nil) -> some View {
        // 「我的话 / 对方的话」：大字展示是举给对方看的，收藏的短语按我的语言列。两边都不是我的语言时按上下
        let theirsIsSource = content.to.id == session.me.id && content.from.id != session.me.id
        let mine = theirsIsSource ? content.translation : content.source
        let theirs = theirsIsSource ? content.source : content.translation
        let mineLanguage = theirsIsSource ? content.to : content.from
        let theirLanguage = theirsIsSource ? content.from : content.to
        let phraseKey = "\(mineLanguage.id)|\(mine ?? "")"
        let saved = savedKeys.contains(phraseKey)
        return HStack(spacing: 0) {
            Group {
                action("arrow.up.left.and.arrow.down.right", label: "大字展示") {
                    guard let mine, let theirs else { return }
                    focused = false
                    onBigDisplay(BigDisplayRequest(text: mine, translation: theirs, fromID: mineLanguage.id, toID: theirLanguage.id))
                }
                action(saved ? "star.fill" : "star", label: saved ? "已收藏为短语" : "收藏为短语") {
                    guard let mine, let theirs else { return }
                    if PhraseLibrary.add(text: mine, translated: theirs, language: mineLanguage, in: context) { Haptics.success() }
                    else { flash("这句已经在短语里了") }
                    savedKeys.insert(phraseKey)
                }
                DictionaryButton(text: content.translation, selection: $dictionary, icon: actionIcon("character.book.closed"))
                    .accessibilityLabel("词典")
                action(copiedKey == content.key ? "checkmark" : BarSymbol.copy, label: "复制译文") {
                    guard let translation = content.translation else { return }
                    UIPasteboard.general.string = translation
                    Haptics.light()
                    copiedKey = content.key
                    copyTask?.cancel()
                    copyTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        if !Task.isCancelled { copiedKey = nil }
                    }
                }
            }
            .opacity(nextEnabled != nil && content.translation == nil ? 0.66 : 1)
            .allowsHitTesting(content.translation != nil)
            .accessibilityHidden(content.translation == nil)
            Spacer(minLength: 8)
            if let nextEnabled {
                Button(action: nextCard) {
                    Text("下一句")
                        .font(.system(.subheadline).weight(.semibold))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                        .padding(.horizontal, 17)
                        .frame(minHeight: 44)
                        .glass(in: Capsule(), interactive: true)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .opacity(nextEnabled ? 1 : 0.66)
                .allowsHitTesting(nextEnabled)
                .accessibilityHidden(!nextEnabled)
            }
        }
        .padding(.leading, -12)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func action(_ symbol: String, label: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { actionIcon(symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func actionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18))
            .foregroundStyle(Theme.fg.opacity(0.92))
            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    /// 分词只依赖译文，和输入框分开刷新。旧卡不随每次按键重新分词。
    private struct DictionaryButton<Icon: View>: View {
        let text: String?
        @Binding var selection: DictionaryTerm?
        let icon: Icon

        var body: some View {
            let words = TranslateCards.words(in: text ?? "")
            if words.count > 1 {
                Menu {
                    ForEach(words, id: \.self) { word in
                        Button(word) { selection = DictionaryTerm(term: word) }
                    }
                } label: { icon }
                .menuOrder(.fixed)
            } else {
                Button {
                    if let word = words.first { selection = DictionaryTerm(term: word) }
                } label: { icon }
                .buttonStyle(.plain)
                .disabled(text != nil && words.isEmpty)
            }
        }
    }

    static func words(in text: String, limit: Int = 24) -> [String] {
        guard !text.isEmpty, limit > 0 else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var seen = Set<String>(), result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            if word.contains(where: \.isLetter), seen.insert(word.lowercased()).inserted { result.append(word) }
            return result.count < limit
        }
        return result
    }

    // MARK: 动作

    /// 打开文本翻译就是来打字的：键盘跟着页面一起上来，不用再点一下输入框。
    /// 试过等页面停稳（约 0.4 秒）再要键盘，本人反馈「慢半拍」——现在页面一出现就要
    private func focusOnOpen() {
        guard !openedWithKeyboard else { return }
        openedWithKeyboard = true
        #if DEBUG
        // 商店截图：不弹键盘，最后一句直接展开成结果卡
        if DemoScript.isShot { expandedCard = lookup.items.last?.id; return }
        #endif
        // 直板机弹层已经有输入框，和卡片同时要焦点，避免第一帧淡入后才加载键盘、把过渡卡住。
        if inSheet {
            if !dictating, dictionary == nil { focused = true }
            return
        }
        focusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            // 这一下里已经在听写 / 弹了词典 / 页面已经关掉：不抢
            guard !Task.isCancelled, onScreen, !dictating, dictionary == nil else { return }
            focused = true
        }
    }

    /// 卡里这句推上去，成一张做好的卡（「下一句」/ 听写结束 / 关掉这一页）
    private func commitDraft() {
        // 卡上显示着的译文正是这句的（不是上一句留下的旧译文）才带过去
        let preview = session.currentCardTranslation
        let text = session.takeDraft()
        lastPreview = nil
        if lookup.commitCard(text, preview: preview) != nil, onScreen { hideWritingCardBriefly() }
        restoreSwap()
    }

    /// 新卡一出来就在「正在写的卡」的位置上、原样往上走；这段时间下面那张空卡不露面，等它走开再淡出来
    private func hideWritingCardBriefly() {
        writingShown = false
        showWritingTask?.cancel()
        showWritingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 40 : 85))
            guard !Task.isCancelled else { return }
            writingShown = true
        }
    }

    private func keyboardWillMove() {
        keyboardMoving = true
        keyboardMoveTask?.cancel()
        keyboardMoveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { keyboardMoving = false }
        }
    }

    private func restoreSwap() {
        guard swappedForMic else { return }
        swappedForMic = false
        lookup.swapCard()
    }

    /// 「下一句」：这张推上去，下面换一张空卡，直接接着打——键盘收着的话把它叫回来
    ///（原来收着就还收着：每句要点「完成 → 下一个 → 输入框」三下，本人录屏里就是这么点的）
    private func nextCard() {
        guard !session.composingDraft else { return }
        if dictating { session.stopListening(); return }          // 正在听：等它收尾后自己推上去
        withAnimation(reduceMotion ? .reduced : .rise) { commitDraft() }
        guard !focused else { return }
        // 一次只动一样：新卡先出来站稳，键盘再上来带着整叠走。两样一起的话新卡是在半路上淡出来的，里面的字有几帧是乱的（逐帧看到）
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 300))
            guard !Task.isCancelled, onScreen, !dictating, dictionary == nil, draft.isEmpty else { return }
            focused = true
        }
    }

    /// 键盘回车 = 「下一句」。卡里没字时只收键盘
    private func returnPressed() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { focused = false; return }
        nextCard()
        // 走 onSubmit 时系统会让输入框失焦：马上要回来，键盘不落下去
        Task { @MainActor in focused = true }
    }

    private func listen(top: Bool) {
        focused = false
        lastPreview = nil
        session.updateDraft("")
        restoreSwap()
        if !top { lookup.swapCard(); swappedForMic = true }          // 用下面那种语言说：上下对调，这句推上去后换回来
        // 说完直接成一张卡，下面还是空卡：可以接着点麦克风说下一句
        session.dictate(lookup.cardFrom, onText: { session.updateDraft($0) },
                        onEnd: { withAnimation(reduceMotion ? .reduced : .rise) { commitDraft() } })
    }

    private func flash(_ text: LocalizedStringKey) {
        flashTask?.cancel()
        message = text
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { message = nil }
        }
    }
}

private struct DictionaryTerm: Identifiable {
    let id = UUID()
    let term: String
}

private struct DictionaryView: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { UIReferenceLibraryViewController(term: term) }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
