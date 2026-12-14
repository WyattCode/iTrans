import SwiftData
import SwiftUI
import UIKit

/// 文本翻译的整页（面对面页「更多」里的整页，和「只听不说」同一类）。
/// - **Duo（外屏 / 内屏横放 / 内屏竖放）**：卡片叠放（设计稿 design/flow-text-interactive 方案 M，用户选的），内容是 `TranslateCards`，
///   和直板机弹层里是同一份；这里只画页头和右侧竖栏的 ✓ / 粘贴。
/// - **直板机横屏**：屏太矮放不下卡片，还是原来那版（design/text-translate-options 方案 B）：只有文字，最新一句大字、旧句缩小变淡，
///   输入用键盘上方输入条（`ComposerDock`）。
/// 这里查的句子不进正在进行的对话，单独存成一条历史（见 `TextLookup`）。
struct TextTranslateView: View {
    let session: ConversationSession
    /// 和直板机弹层共用同一份（根视图持有）：做过的卡收起再打开还在
    let lookup: TextLookup
    let packs: LanguagePackStore?
    let scheme: ColorScheme?
    let onBigDisplay: (BigDisplayRequest) -> Void
    let onClose: () -> Void

    @State private var typing = false
    /// 卡片版：卡里的输入框有焦点（半开时内容让到上半屏用）
    @State private var cardsFocused = false
    @State private var showingLanguages = false
    /// 点了某句旧的：它变成大字那一句（不点就是最新一句）
    @State private var focusedID: UUID?
    /// 最近一次出来的预览译文：新的还在翻时先留着它（变淡），不在「字 ⇄ 三个点」之间来回跳
    @State private var lastPreview = ""
    @State private var copiedID: UUID?
    @State private var savedIDs: Set<UUID> = []
    @State private var saveTick = 0
    @State private var message: LocalizedStringKey?
    @State private var flashTask: Task<Void, Never>?
    /// 窗口尺寸：转屏 / 折叠后页头和按钮的摆法要跟着换
    @State private var pageSize = CGSize.zero
    /// 内容被滚到顶端下面多少：大于 0 才在页头下面渐隐（和对话流页同一个做法）
    @State private var scrolledUnderTop: CGFloat = 0

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.activeFold) private var activeFold
    // 和「只听不说」同一套字号：最新一句 28 粗体，旧句 17
    @ScaledMetric(relativeTo: .title) private var bigSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var smallSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var sourceSize: CGFloat = 15

    /// Duo 内屏竖放：系统栏是横排的（被我们藏了），粘贴 / 完成画在右上角
    private var isDuoPortrait: Bool { DuoLayout.isDuoPortrait(DuoLayout.currentWindowSize) }

    /// Duo 上用卡片版；直板机横屏太矮，用文字版
    private var usesCards: Bool {
        _ = pageSize          // 转屏 / 折叠后重算
        let window = DuoLayout.currentWindowSize
        return DuoLayout.isDuoOuter(window) || DuoLayout.isDuoInner(window)
    }

    /// 横放时文字、输入栏和键盘上方那条一起挪到整屏正中（内容区被右侧竖栏占掉一截）
    private var centerShift: CGFloat { ComposerDock.screenCenterShift(folded: activeFold != nil) }

    private var draftText: String { session.previewDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 正在打字且已经有字：最下面多一句「预览」，它是当前的大字
    private var showsPreview: Bool { typing && !draftText.isEmpty }
    private var currentID: UUID? {
        if showsPreview { return nil }
        if let focusedID, lookup.items.contains(where: { $0.id == focusedID }) { return focusedID }
        return lookup.items.last?.id
    }

    var body: some View {
        SideBarHost { vertical in
            VStack(spacing: 0) {
              if typing, !usesCards, verticalSize == .compact {
                landscapePreview
              } else {
              // 页头 + 文字列避开折痕；输入条不放进来——它自己会让开竖着的折痕（`foldLeading`），放进来就让了两次、被挤出屏幕右边
              VStack(spacing: 0) {
                header(vertical: vertical)
                VStack(spacing: 0) {
                    if usesCards {
                        TranslateCards(session: session, lookup: lookup, packs: packs, compact: vertical,
                                       onBigDisplay: onBigDisplay, onFocus: { cardsFocused = $0 })
                            .padding(.horizontal, -6)          // 卡片自己有 16 的边：和页头的 20 对齐
                    } else {
                        transcript
                    }
                    if let message {
                        Text(message)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.sub)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)          // 居中：直板机上底部胶囊比文字列窄，靠左的话和胶囊左沿对不上
                            .padding(.horizontal, 10).padding(.bottom, 4)
                            .transition(.opacity)
                    }
                    if !typing, !usesCards {
                        bottomBar(showsPaste: !vertical && !isDuoPortrait)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .offset(x: centerShift)
              }
              .avoidingFold(keyboardUp: typing || cardsFocused)          // 半开打字：键盘占了下半屏，内容回到上半屏（不然整页被键盘盖住）
              }
                if typing {
                    ComposerDock(session: session,
                                 onPickLanguage: { showingLanguages = true },
                                 onClose: closeTyping,
                                 keepsOpen: showingLanguages,
                                 placeholder: String(localized: "输入要翻译的文字…"),
                                 onSend: { speaks in send(speaks: speaks) })
                        .opacity(showingLanguages ? 0 : 1)
                        .animation(.easeOut(duration: 0.12), value: showingLanguages)
                        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12)),
                                                removal: .opacity.animation(.easeOut(duration: 0.14))))
                }
            }
            .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.2), value: message != nil)
            .background { AuroraBackground() }
            .languagePicker(isPresented: $showingLanguages, session: session, packs: packs, scheme: scheme)
            .environment(\.lookupLanguages, lookup)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        } items: {
            CloseToolbarItem { close() }
            ToolbarItem(placement: .primaryAction) {
                Button(action: paste) { BarLabel("粘贴文本", symbol: BarSymbol.paste) }
            }
        }
        .onChange(of: usesCards ? .idle : session.preview) { _, now in
            if case .ready(let text) = now { lastPreview = text }
        }
        .onChange(of: showsPreview) { _, on in if !on { lastPreview = "" } }
        // 这一页打的也可能是对方语言：预览和正式译文用同一条方向规则（原来预览固定「我 → 对方」，打外文时预览是错的）
        // 卡片版自己管进出（`TranslateCards`）：收起后没翻完的接着翻，和直板机弹层一样
        .onAppear {
            guard !usesCards else { return }
            lookup.present(.composer)
            if !session.draft.isEmpty { typing = true }
        }
        .onDisappear {
            if !usesCards, lookup.surface == .composer { lookup.end() }
            session.stopSpeaking()
        }
    }

    // MARK: 页头

    /// 直板机：左上角 ‹（和对话流页同一个位置、同一个样子），下面标题；Duo 外屏 / 内屏横放：完成和粘贴在右侧系统竖栏里；
    /// Duo 内屏竖放：粘贴和 ✓ 在右上角（和这块屏上别的页同一个位置）
    private func header(vertical: Bool) -> some View {
        let phone = !vertical && !isDuoPortrait
        // Duo 内屏竖放：屏比 640 的文字列宽一点，标题左沿跟文字列对齐（不然标题比正文靠左 ~5pt）。pageSize 变了（转屏 / 折叠）会重算
        let leading: CGFloat = vertical ? 20 : max(20, (pageSize.width - 660) / 2 + 20)          // 文字列 = 640 + 左右各 10 的边距，文字再缩进 20
        return VStack(alignment: .leading, spacing: 0) {
            if phone {
                HStack {
                    Button(action: close) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.fg)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回对话")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
            }
            HStack(alignment: .center, spacing: 12) {
                // 外屏开辅助字号时把标题和语言放在同一行，为输入和译文各留出一整行。
                let titleLayout = vertical && dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                titleLayout {
                    Text("文本翻译")
                        .font(.system(phone ? .title3 : .headline).weight(.bold))
                        .foregroundStyle(Theme.fg)
                        .accessibilityAddTraits(.isHeader)
                        .layoutPriority(1)
                    Text(meta)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.mut)
                }
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Spacer(minLength: 0)
                if !vertical && isDuoPortrait {
                    circleButton(BarSymbol.paste, label: "粘贴文本", action: paste)
                    PanelDoneButton(action: close)
                }
            }
            .padding(.leading, leading).padding(.trailing, 20)
            .padding(.top, phone ? 6 : 14)
            .padding(.bottom, 10)
        }
    }

    private var meta: String {
        let (from, to) = usesCards ? (lookup.cardFrom, lookup.cardTo) : lookup.writingPair
        let pair = "\(from.nativeName) ⇄ \(to.nativeName)"
        return lookup.items.isEmpty ? pair : String(localized: "\(pair) · \(lookup.items.count) 句")
    }

    private func circleButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg)
                .frame(width: 44, height: 44)
                .glass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 内容

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if lookup.items.isEmpty && !showsPreview {
                        VStack(spacing: 6) {
                            Text("输入或粘贴文字")
                                .font(.system(.headline)).foregroundStyle(Theme.fg)
                            Text("译文会用大字显示在这里。")
                                .font(Theme.caption).foregroundStyle(Theme.sub)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                        .transition(.opacity)
                    }
                    ForEach(lookup.items) { turn in
                        row(turn, isCurrent: turn.id == currentID).id(turn.id)
                    }
                    if showsPreview { previewRow.id("preview") }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)          // 键盘升起、内容区变矮时，最新一句留在视野里
            .defaultScrollAnchor(.bottom, for: .initialOffset)          // 一进来就停在最新一句（句子多时原来停在最上面，最新一句的读音和动作行在屏幕外）
            // 上面那条只管「本来就贴着底」的情况：内容原来放得下（没滚动过）、键盘一升才放不下时它不动，
            // 最新一句的动作行就被输入条挡住（Duo 外屏走查时看到的）。可视区变矮就跟到底
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height.rounded() } action: { old, new in
                if new < old { proxy.scrollTo("end", anchor: .bottom) }
            }
            .dismissKeyboardInScrollArea()
            // 顶端在页头下面柔和渐隐：旧句滚上去时不被页头下沿一刀切开
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: min(18, scrolledUnderTop))
                    Rectangle().fill(.black)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y + $0.contentInsets.top) } action: { _, new in
                scrolledUnderTop = min(18, new)          // 只用到 18：再往上滚不必每一帧都重画整页
            }
            .onChange(of: lookup.items.count) { _, _ in
                focusedID = nil
                scrollToEnd(proxy, animated: true)
            }
            // 最新一句译文到了（或失败了）：这一行从三个点长成大字 + 读音 + 动作行，再跟一次到底——
            // 不然键盘开着时译文下半截和动作行被输入条挡住（半开走查时看到的）。正在看旧句（focusedID）时不动
            .onChange(of: lookup.items.last?.state) { _, _ in
                if focusedID == nil { scrollToEnd(proxy, animated: true) }
            }
            .onChange(of: typing) { _, _ in scrollToEnd(proxy, animated: false) }
            .onChange(of: showsPreview) { _, _ in scrollToEnd(proxy, animated: false) }
            .onChange(of: lastPreview) { _, _ in scrollToEnd(proxy, animated: false) }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        Task { @MainActor in
            await Task.yield()          // 等新的一行排进去
            if animated && !reduceMotion { withAnimation(.rise) { proxy.scrollTo("end", anchor: .bottom) } }
            else { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func row(_ turn: Turn, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(turn.sourceText)
                .font(.system(size: min(sourceSize, smallSize)))
                .foregroundStyle(isCurrent ? Theme.sub : Theme.mut)
                .fixedSize(horizontal: false, vertical: true)
            if let translated = turn.translatedText {
                Text(translated)
                    .font(.system(size: isCurrent ? bigSize : smallSize, weight: isCurrent ? .bold : .semibold))
                    .foregroundStyle(isCurrent ? Theme.fg : Theme.fg.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if isCurrent {
                    if let reading = Reading.line(for: translated, languageID: turn.toID) {
                        Text(reading)
                            .font(.system(size: min(sourceSize, smallSize)))
                            .foregroundStyle(Theme.mut)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 1)
                            .accessibilityLabel("读音：\(reading)")
                    }
                    actions(turn, translated: translated)
                }
            } else if case .failed = turn.state {
                Button { lookup.retry(turn.id) } label: {
                    Label("翻译失败，点按重试", systemImage: "arrow.clockwise")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.err)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ThinkingDots().padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)          // 单行的旧句只有 42pt 高，补到 44
        .contentShape(Rectangle())
        // 旧句点一下变成大字那一句（读音和动作跟过去）；当前句不挂点击，不挡文字选择
        // 正在打的那句预览占着大字时点了没反应，就不震也不记
        .onTapGesture { if !isCurrent, !showsPreview, turn.translatedText != nil { Haptics.selection(); focusedID = turn.id } }
        .animation(reduceMotion ? .reduced : .smooth(duration: 0.3), value: isCurrent)
        .accessibilityElement(children: isCurrent ? .contain : .combine)
        .accessibilityAddTraits(!isCurrent && turn.translatedText != nil ? .isButton : [])
    }

    /// 正在打的这一句：译文边打边出（预览），发出去才算一句
    /// 横屏键盘上方的高度有限。长译文独立滚动，返回和粘贴始终可点。
    private var landscapePreview: some View {
        HStack(spacing: 12) {
            circleButton("chevron.left", label: "返回对话", action: close)
            if showsPreview {
                ScrollView {
                    liveTranslation(size: min(24, bigSize))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center, for: .alignment)
                .accessibilityLabel("预览")
            } else {
                Text("文本翻译").font(.headline).foregroundStyle(Theme.fg)
                    .frame(maxWidth: .infinity)
            }
            circleButton(BarSymbol.paste, label: "粘贴文本", action: paste)
        }
        .frame(maxHeight: .infinity)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func liveTranslation(size: CGFloat) -> some View {
        if case .ready(let text) = session.preview {
            Text(text).font(.system(size: size, weight: .bold))
                .foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
        } else if session.preview == .failed {
            Text("预览翻译失败，仍然可以发送").font(Theme.caption).foregroundStyle(Theme.sub)
        } else if lastPreview.isEmpty {
            ThinkingDots().padding(.vertical, 6)
        } else {
            Text(lastPreview).font(.system(size: size, weight: .bold))
                .foregroundStyle(Theme.fg)
                .opacity(session.preview == .loading ? 0.6 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var previewRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            liveTranslation(size: bigSize)
            Text("预览")
                .font(Theme.label)
                .foregroundStyle(Theme.sub)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Theme.fg.opacity(0.12), in: Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// 最新一句下面的一排动作：朗读、大字展示、收藏为短语、复制。白色细线图标，点按区域 44pt
    private func actions(_ turn: Turn, translated: String) -> some View {
        let isSaved = savedIDs.contains(turn.id)
        let target = lookup.language(to: turn)
        let reading = session.isReading(translated, in: target)
        return HStack(spacing: 0) {
            action(reading ? "stop.fill" : "speaker.wave.2", label: reading ? "停止朗读" : "朗读译文") {
                session.toggleReading(translated, in: target)
            }
            // 大字展示、收藏只给「我 → 对方」的句子（和对话页一样）：大字是举给对方看的，短语是我以后要说的话。
            // 外文翻成我的语言那种，举给对方看的是我的语言、收藏进去的是外文（短语页按我的语言列，根本找不到）
            if turn.speaker == .me {
            action("arrow.up.left.and.arrow.down.right", label: "大字展示") {
                dismissKeyboard()
                onBigDisplay(BigDisplayRequest(text: turn.sourceText, translation: translated, fromID: turn.fromID, toID: turn.toID))
            }
            action(isSaved ? "star.fill" : "star", label: isSaved ? "已收藏为短语" : "收藏为短语") {
                if PhraseLibrary.add(text: turn.sourceText, translated: translated, language: lookup.language(from: turn), in: context) {
                    saveTick += 1
                    Haptics.success()
                } else {
                    flash("这句已经在短语里了")
                }
                savedIDs.insert(turn.id)
            }
            .symbolEffect(.bounce, value: reduceMotion ? 0 : saveTick)
            }
            action(copiedID == turn.id ? "checkmark" : BarSymbol.copy, label: "复制译文") {
                UIPasteboard.general.string = translated
                Haptics.light()
                copiedID = turn.id
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    if copiedID == turn.id { copiedID = nil }
                }
            }
        }
        .padding(.leading, -12)          // 第一个图标的图案和上面的文字左对齐（点按区域向左多出 12pt）
        .padding(.top, 2)
        .onAppear {
            if PhraseLibrary.contains(text: turn.sourceText, language: lookup.language(from: turn), in: context) { savedIDs.insert(turn.id) }
        }
    }

    private func action(_ symbol: String, label: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg.opacity(0.92))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 底部输入栏（键盘收起时）

    /// 一枚输入胶囊（和对话流底部那枚同一个样子，没有麦克风：这一页只打字）。点一下升起键盘和输入条。
    /// 直板机上左边多一个「粘贴」圆钮（Duo 上它在竖栏 / 右上角）
    private func bottomBar(showsPaste: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            if showsPaste {
                circleButton(BarSymbol.paste, label: "粘贴文本", action: paste)
                    .frame(height: 52)
            }
            Button(action: startTyping) {
                Text(session.draft.isEmpty ? String(localized: "输入要翻译的文字…") : session.draft)
                    .font(.body)
                    .foregroundStyle(session.draft.isEmpty ? Theme.mut : Theme.fg)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, 18)
                    .glass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("键盘输入")
        }
        // 直板机：和对话流底部那条一样收窄一点；Duo：和上面的文字列、键盘上方那条同宽（设计稿：三者对齐）
        .scaledWidth(showsPaste ? 0.84 : 1)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    // MARK: 动作

    private func startTyping() {
        session.prepareForTyping()
        focusedID = nil          // 开始打字 = 写新的一句：大字回到最新一句
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)) { typing = true }
    }

    private func closeTyping() {
        dismissKeyboard()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)) { typing = false }
    }

    /// 输入条的发送：这句不进对话，加进这一页。返回 false = 没收下（空的）
    private func send(speaks: Bool) -> Bool {
        let text = session.takeDraft()
        lastPreview = ""
        return lookup.add(text, speak: speaks) != nil
    }

    private func paste() {
        // 点下去才读剪贴板（系统这时才会问「允许粘贴」）
        let hasText = UIPasteboard.general.hasStrings          // 这一句不会触发系统提示
        let raw = UIPasteboard.general.string
        let result = lookup.addLines((raw ?? "").components(separatedBy: .newlines))
        if result.added == 0 {
            // 剪贴板里明明有字却什么都没读到：系统的「允许粘贴」被拒绝了——不能说「剪贴板是空的」
            flash(raw == nil && hasText ? "没有读到剪贴板。再点一次，在系统提示里选「允许粘贴」。" : "剪贴板是空的。先去别处复制一段文字，再回来。")
        } else {
            Haptics.light()
            if result.omitted > 0 { flash("另有 \(result.omitted) 行没有翻译（一次最多 \(TextLookup.maxPastedLines) 行）") }
        }
    }

    private func close() {
        dismissKeyboard()
        onClose()
    }

    private func flash(_ text: LocalizedStringKey) {
        message = text
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            message = nil
        }
    }
}
