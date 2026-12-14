import Foundation
import NaturalLanguage
import Observation

/// 文本翻译页的内容：自己打字 / 粘贴进来查的句子。不进正在进行的对话，单独存成一条历史（轮次类型 `lookup`）。
/// 翻译走会话的同一个引擎，朗读也借会话的朗读器。
@MainActor
@Observable
final class TextLookup {
    private(set) var items: [Turn] = []
    /// 卡片页里「下一张卡」的语言：上面是原文，下面是译文。和对话的语言对分开——在卡片上换语言不改对话
    private(set) var cardFrom: LanguageOption
    private(set) var cardTo: LanguageOption
    /// 上次对齐时对话的语言对：对话那边换过语言，卡片跟着换
    @ObservationIgnored private var seenPair: [String]

    @ObservationIgnored private let session: ConversationSession
    @ObservationIgnored private var conversationID = UUID()
    @ObservationIgnored private var createdAt = Date()
    private struct Job { let id: UUID; let speak: Bool; let counts: Bool }
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var running: Job?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// 直板手机转屏时，弹层和横屏编辑器可能在同一帧交接。只有仍拥有草稿的页面能结束这次查句。
    enum Surface { case cards, composer }
    @ObservationIgnored private(set) var surface: Surface?
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var usesCardPair = false
    /// 进页面时对话里没发出去的半句（出去时放回）
    @ObservationIgnored private var stashedDraft = ""
    /// 卡片页收起时框里没定稿的字：下次拉上来还在
    @ObservationIgnored private var cardDraft = ""
    /// 预览、语言标签和定稿会接连问同一句的方向。只留最近一次，并把语言对纳入判断。
    @ObservationIgnored private var lastDirection: (text: String, from: LanguageOption, to: LanguageOption, reversed: Bool)?

    /// 一次粘贴最多拆成这么多行（再多多半是整篇文章，一行行翻译既慢又刷屏）
    static let maxPastedLines = 30

    /// `demo`：调试启动（`-XTransScreen text -XTransDemo …`）时先放几句翻好的，截图对照设计稿用。
    /// `-XTransDemo long`：一组更全的（长句、日文读音、失败、翻译中），走查各种状态用
    init(session: ConversationSession, demo: Bool = false) {
        self.session = session
        cardFrom = session.me
        cardTo = session.them
        seenPair = [session.me.id, session.them.id]
        #if DEBUG || PERF_HOOKS
        guard demo else { return }
        func done(_ speaker: Speaker, _ source: String, _ translated: String, _ from: String, _ to: String) -> Turn {
            Turn(speaker: speaker, sourceText: source, translatedText: translated, state: .done,
                 engineName: session.engineName, latency: 0.4, kind: .lookup, fromID: from, toID: to)
        }
        let args = ProcessInfo.processInfo.arguments
        let scene = args.firstIndex(of: "-XTransDemo").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        if scene == "long" {
            items = [
                done(.me, "请问最近的地铁站怎么走？", "Excuse me, how do I get to the nearest subway station?", "zh-Hans", "en"),
                done(.them, "Is this seat taken?", "这个座位有人吗？", "en", "zh-Hans"),
                done(.me, "多少钱？", "いくらですか？", "zh-Hans", "ja"),
                Turn(speaker: .me, sourceText: "谢谢！", state: .failed("demo"), kind: .lookup, fromID: "zh-Hans", toID: "en"),
                Turn(speaker: .them, sourceText: "Where is the restroom?", state: .translating, kind: .lookup, fromID: "en", toID: "zh-Hans"),
                done(.me, "打扰一下，我想办理入住。我用陈这个名字订了三晚的房间。请问早餐几点开始？另外，可以延迟退房吗？我的航班在晚上六点起飞。非常感谢。",
                     "Excuse me, I'd like to check in. I booked a room for three nights under the name Chen. What time does breakfast start? Also, could I have a late checkout? My flight leaves at six in the evening. Thank you very much.", "zh-Hans", "en"),
                done(.them, "Excuse me, how do I get to the nearest subway station? I'm going to the airport. Do I need to transfer, and how long does it take?",
                     "请问最近的地铁站怎么走？我想去机场，需要换乘吗？大概要多长时间？", "en", "zh-Hans"),
            ]
        } else {
            // 跟着示例脚本走：商店截图用 `-XTransShot` 换语言时这几句一起换
            let script = DemoScript.current
            items = [
                done(.them, script.directions.theirs, script.directions.mine, script.them.id, script.me.id),
                done(.me, script.ticket.mine, script.ticket.theirs, script.me.id, script.them.id),
            ]
        }
        #endif
    }

    // MARK: 进 / 出页面

    /// 横屏输入条和竖屏卡片共用独立语言对，转屏时不重启预览。
    func present(_ surface: Surface) {
        self.surface = surface
        begin(cards: true)
    }

    func transfer(to next: Surface) {
        guard isOpen, surface != nil else { return }
        surface = next
    }

    /// 进页面先收起对话里没发出去的半句，退出时放回。
    func begin(cards: Bool = false) {
        guard !isOpen else { return }
        isOpen = true
        usesCardPair = cards
        stashedDraft = session.takeDraft()
        if cards { syncPair() }
        applyPreviewRule()
        if cards, !cardDraft.isEmpty { session.updateDraft(cardDraft) }
    }

    private func applyPreviewRule() {
        if usesCardPair {
            session.setPreviewDirection { [weak self] text, me, them in
                self?.cardDirection(for: text) ?? Self.direction(of: text, me: me, them: them)
            }
        } else {
            session.setPreviewDirection { text, me, them in Self.direction(of: text, me: me, them: them) }
        }
    }

    // MARK: 卡片的语言

    private func syncPair() {
        let now = [session.me.id, session.them.id]
        guard now != seenPair else { return }
        seenPair = now
        cardFrom = session.me
        cardTo = session.them
    }

    /// 这段字实际往哪边翻：默认按卡片上下两种语言；看得出打的是下面那种语言就反过来
    func cardDirection(for text: String) -> (from: LanguageOption, to: LanguageOption) {
        let from = cardFrom, to = cardTo
        guard !text.isEmpty else { return (from, to) }
        if let lastDirection, lastDirection.from == from, lastDirection.to == to, lastDirection.text == text {
            return lastDirection.reversed ? (to, from) : (from, to)
        }
        let pair = Self.direction(of: text, me: from, them: to)
        lastDirection = (text, from, to, pair.from == to)
        return pair
    }

    /// 切换语言时以正在显示的上下标签为准。粘贴了英文后，这一对可能和默认方向相反。
    var writingPair: (from: LanguageOption, to: LanguageOption) {
        guard isOpen, usesCardPair else { return (cardFrom, cardTo) }
        return cardDirection(for: session.previewDraft.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 上下对调（中间那个按钮）
    func swapCard() {
        (cardFrom, cardTo) = (cardTo, cardFrom)
        if isOpen { applyPreviewRule() }
    }

    /// 换一边的语言；选到另一边正在用的那种就两边对调（两边一样没法翻）
    func chooseCard(_ language: LanguageOption, top: Bool) {
        let pair = writingPair
        guard language != (top ? pair.from : pair.to) else { return }
        (cardFrom, cardTo) = Self.replacing(language, top: top, in: pair)
        if isOpen { applyPreviewRule() }
    }

    static func replacing(_ language: LanguageOption, top: Bool, in pair: (from: LanguageOption, to: LanguageOption))
    -> (from: LanguageOption, to: LanguageOption) {
        if top { return (language, language == pair.to ? pair.from : pair.to) }
        return (language == pair.from ? pair.to : pair.from, language)
    }

    /// 复用原句或对调译文，一次换好两种语言再启动预览，避免把旧草稿按中间方向又翻一遍。
    func rewriteCard(_ text: String, from: LanguageOption, to: LanguageOption) {
        guard isOpen, usesCardPair, !text.isEmpty, from != to else { return }
        cardFrom = from
        cardTo = to
        session.updateDraft(text)
    }

    /// 卡片页的「下一个」/ 打完收键盘：这段字定稿成一张卡。返回新卡的标识；空白返回 nil
    /// `preview`：正在写的卡上已经显示出来的译文。新卡先带着它，正式的译文到了再换上——
    /// 不然同一句字，推上去的一瞬间译文先变回三个点、再出来一次
    @discardableResult
    func commitCard(_ text: String, preview: String? = nil) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return add(trimmed, pair: cardDirection(for: trimmed), preview: preview)
    }

    /// 出页面：这一页没发出去的字不带回对话（不然对话流的输入框里凭空多出一句，一点就当成「我说的」发给对方）；
    /// 对话原来的半句放回去；还没翻完的不再等，但原话先存进历史。
    /// `keepTranslating`：卡片页往下拉收起只是盖住，再拉上来还在——没翻完的接着翻
    func end(keepTranslating: Bool = false) {
        guard isOpen else { return }
        isOpen = false
        surface = nil
        lastDirection = nil
        if !keepTranslating { cancelAll() }
        let left = session.takeDraft()
        cardDraft = keepTranslating || usesCardPair ? left : ""
        session.setPreviewDirection(nil)          // 回到对话：打字的一定是我
        if !stashedDraft.isEmpty { session.updateDraft(stashedDraft) }
        stashedDraft = ""
    }

    // MARK: 加句子

    /// 加一句并开始翻译。返回这一句的标识；空文本返回 nil。
    /// `counts`：算不算一次「翻完了」（成功的震动、请求评分的计数）。自己打的算；粘贴的一批不算（不然连震几十下）
    @discardableResult
    func add(_ text: String, speak: Bool = false, counts: Bool = true,
             pair: (from: LanguageOption, to: LanguageOption)? = nil, preview: String? = nil) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let (from, to) = pair ?? (isOpen && usesCardPair
            ? cardDirection(for: trimmed) : Self.direction(of: trimmed, me: session.me, them: session.them))
        let shown = preview?.trimmingCharacters(in: .whitespacesAndNewlines)
        let turn = Turn(speaker: from.id == session.me.id ? .me : .them, sourceText: trimmed,
                        translatedText: shown?.isEmpty == false ? shown : nil, state: .translating,
                        kind: .lookup, fromID: from.id, toID: to.id, allowsHistory: session.savesHistory)
        session.activeLookup = self
        items.append(turn)
        enqueue(Job(id: turn.id, speak: speak, counts: counts))
        return turn.id
    }

    /// 粘贴进来的多行文字：每行一句，一句一句排队翻，不朗读。返回加了几句、超出上限没加的有几行。
    @discardableResult
    func addLines(_ lines: [String]) -> (added: Int, omitted: Int) {
        let clean = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let kept = clean.prefix(Self.maxPastedLines)
        for line in kept { add(line, counts: false) }
        return (kept.count, clean.count - kept.count)
    }

    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), queue.allSatisfy({ $0.id != id }), running?.id != id else { return }
        items[index].state = .translating
        enqueue(Job(id: id, speak: false, counts: true))
    }

    /// 详情重试成功后，已打开的同一组卡片也展示最新译文。
    func applyRetry(_ turn: Turn, in id: UUID) {
        guard id == conversationID else { return }
        update(turn.id) { $0 = turn }
    }

    /// 显式删除与平常关闭页面不同，不能把还在翻译的旧句重新存回历史。
    func discardHistory(_ id: UUID? = nil) {
        guard id == nil || id == conversationID else { return }
        cancelAll(saveUnfinished: false)
        items.removeAll()
        conversationID = UUID()
        createdAt = Date()
        session.activeLookup = nil
    }

    func cancelAll(saveUnfinished: Bool = true) {
        let unfinished = ([running].compactMap { $0 } + queue).map(\.id)
        queue.removeAll()
        worker?.cancel()
        worker = nil
        running = nil
        guard saveUnfinished else { return }
        for id in unfinished {
            // 横屏关闭后仍会复用同一组卡片，不能把已取消的任务一直画成翻译中。
            update(id) { $0.state = $0.translatedText == nil ? .failed(String(localized: "已取消")) : .done }
            if let turn = items.first(where: { $0.id == id }) { session.saveLookup(turn, in: info) }
        }
    }

    func language(from turn: Turn) -> LanguageOption { LanguageOption.with(id: turn.fromID) ?? session.me }
    func language(to turn: Turn) -> LanguageOption { LanguageOption.with(id: turn.toID) ?? session.them }

    /// 这句话往哪边翻：看得出是对方语言写的（比如粘贴来的外文）就翻成我的语言，其余都按「我 → 对方」。
    /// 只在两种语言里二选一；太短、认不出时按「我 → 对方」。
    static func direction(of text: String, me: LanguageOption, them: LanguageOption) -> (from: LanguageOption, to: LanguageOption) {
        guard me.id != them.id else { return (me, them) }
        let mine = NLLanguage(rawValue: me.id), theirs = NLLanguage(rawValue: them.id)
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [mine, theirs]
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 2)
        let theirScore = guesses[theirs] ?? 0, myScore = guesses[mine] ?? 0
        return theirScore > 0.6 && theirScore > myScore ? (them, me) : (me, them)
    }

    private var info: ConversationInfo {
        let first = items.first(where: \.allowsHistory)
        let title = first.map { String($0.sourceText.prefix(30)) } ?? String(localized: "文本翻译")
        let from = LanguageOption.with(id: first?.fromID) ?? session.me
        let to = LanguageOption.with(id: first?.toID) ?? session.them
        return ConversationInfo(id: conversationID, title: title, me: from, them: to, createdAt: createdAt)
    }

    // MARK: 排队翻译

    /// 一次只翻一句。粘贴 30 行如果同时发 30 个请求：系统翻译引擎同一时间只认一个语言对，来回切会互相打断。
    private func enqueue(_ job: Job) {
        queue.append(job)
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                self.running = job
                await self.translate(job)
                guard !Task.isCancelled else { return }
                self.running = nil
            }
            // 已取消的旧任务可能还没开始就被替换，不能清掉新任务的引用。
            if !Task.isCancelled { self?.worker = nil }
        }
    }

    private func translate(_ job: Job) async {
        let id = job.id
        guard let turn = items.first(where: { $0.id == id }) else { return }
        let started = ContinuousClock.now
        do {
            let result = try await session.translateLookup(turn, counts: job.counts)
            guard !Task.isCancelled else { return }
            let elapsed = started.duration(to: .now)
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            update(id) {
                $0.translatedText = result.text
                $0.engineName = result.engine
                $0.latency = seconds
                $0.state = .done
            }
            if job.speak { session.speak(result.text, in: language(to: turn)) }
        } catch {
            guard !Task.isCancelled else { return }
            // 卡上已经带着预览的译文：正式这一遍没翻成，那句预览照样是译文，不改成「失败」
            update(id) { $0.state = $0.translatedText == nil ? .failed(error.localizedDescription) : .done }
        }
        // 原话也存（没翻成的下次从历史里打开还能重试）
        if let saved = items.first(where: { $0.id == id }) { session.saveLookup(saved, in: info) }
    }

    private func update(_ id: UUID, _ change: (inout Turn) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
