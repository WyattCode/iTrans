import XCTest
@testable import XTrans

/// 直板机的卡片翻译页（设计稿 text-pullup-options 方案 H）：卡片自己的语言对、定稿、听写、收起再打开。
@MainActor
final class PullUpTranslateTests: XCTestCase {
    private var recognizer: FakeRecognizer!
    private var engine: ScriptedEngine!
    private var history: FakeHistory!
    private var session: ConversationSession!

    override func setUp() async throws {
        recognizer = FakeRecognizer()
        engine = ScriptedEngine()
        history = FakeHistory()
        session = ConversationSession(recognizer: recognizer, synthesizer: FakeSynthesizer(), engine: engine, history: history)
        session.previewDelay = .milliseconds(5)
    }

    private func waitUntil(_ message: String = "", _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("等待超时：\(message)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testFirstCardFillsKeyboardViewportAndStackedCardsStayCompact() {
        let first = TranslateCards.EditorLayout(viewport: 422, single: true, controls: 196, lineHeight: 33.5)
        XCTAssertEqual(first.height.lowerBound + first.top + first.bottom, 422)
        XCTAssertEqual(first.bottom, 12)
        XCTAssertEqual(first.inputLines, 3)
        let next = TranslateCards.EditorLayout(viewport: 422, single: false, controls: 196, lineHeight: 33.5)
        XCTAssertEqual(next.height.lowerBound, 0)
        XCTAssertEqual(next.bottom, first.bottom)
        // 有旧卡时：写字卡让出一张收起卡的位置，剩下的仍铺到键盘上方
        let stacked = TranslateCards.EditorLayout(viewport: 422, single: false, controls: 196, lineHeight: 33.5, reserved: 72)
        XCTAssertEqual(stacked.height.lowerBound + 72 + stacked.top + stacked.bottom, 422)
        let tall = TranslateCards.EditorLayout(viewport: 760, single: true, controls: 196, lineHeight: 33.5)
        XCTAssertEqual(tall.height.lowerBound, 736)          // 收键盘后铺到底
        let huge = TranslateCards.EditorLayout(viewport: 1100, single: true, controls: 196, lineHeight: 33.5)
        XCTAssertEqual(huge.height.lowerBound, 760)
        let two = TranslateCards.EditorLayout(viewport: 760, single: false, controls: 196, lineHeight: 33.5, reserved: 72, cards: 2)
        XCTAssertEqual(two.height.lowerBound + 2 * 72 + two.top + two.bottom, 760)
        XCTAssertEqual(tall.inputLines, 4)
        // 收键盘：卡片铺到底，里面的字仍按打字时的高度排
        let hidden = TranslateCards.EditorLayout(viewport: 760, single: true, controls: 196, lineHeight: 33.5, typing: 422)
        XCTAssertEqual(hidden.typedCard, first.height.lowerBound)
        let hiddenStacked = TranslateCards.EditorLayout(viewport: 760, single: false, controls: 196, lineHeight: 33.5,
                                                        reserved: 72, typing: 422)
        XCTAssertEqual(hiddenStacked.typedCard, stacked.height.lowerBound)
        XCTAssertLessThanOrEqual(first.typedCard, first.height.lowerBound)
    }

    func testShortViewportKeepsAnInputLineAndBothMicrophoneTargets() {
        for viewport: CGFloat in [0, 200, 268, 290] {
            let layout = TranslateCards.EditorLayout(viewport: viewport, single: true, controls: 176, lineHeight: 41)
            XCTAssertGreaterThanOrEqual(layout.height.lowerBound, 0)
            XCTAssertGreaterThanOrEqual(layout.height.upperBound, 176 + 2 * 44)
            XCTAssertEqual(layout.inputLines, 1)
        }
    }

    func testRotationKeepsOneLookupDraftAndLanguagePairWithoutSubmitting() async {
        session.updateDraft("对话里没发出去的字")
        let lookup = TextLookup(session: session)
        lookup.present(.cards)
        lookup.chooseCard(.with(id: "ja")!, top: false)
        session.updateDraft("请给我菜单")
        lookup.transfer(to: .composer)
        lookup.present(.composer)
        XCTAssertEqual(session.draft, "请给我菜单")
        XCTAssertEqual(lookup.cardTo.id, "ja")
        XCTAssertEqual(session.them.id, "en")
        lookup.transfer(to: .cards)
        lookup.present(.cards)
        XCTAssertEqual(session.draft, "请给我菜单")
        XCTAssertTrue(lookup.items.isEmpty)
        XCTAssertTrue(history.saved.isEmpty)
        lookup.commitCard(session.takeDraft())
        await waitUntil { self.history.saved.count == 1 }
        XCTAssertEqual(history.saved.last?.turn.toID, "ja")
        lookup.end(keepTranslating: true)
        XCTAssertNil(lookup.surface)
        XCTAssertEqual(session.draft, "对话里没发出去的字")
    }

    func testLandscapePasteUsesLookupLanguagesWithoutChangingConversation() async {
        let lookup = TextLookup(session: session)
        lookup.present(.composer)
        lookup.chooseCard(.with(id: "ja")!, top: false)
        _ = lookup.addLines(["请给我菜单", "谢谢"])
        await waitUntil { self.history.saved.count == 2 }
        XCTAssertEqual(lookup.items.map(\.toID), ["ja", "ja"])
        XCTAssertEqual(session.them.id, "en")
        session.updateDraft("保留这句话")
        lookup.end()
        XCTAssertTrue(session.draft.isEmpty)
        lookup.present(.cards)
        XCTAssertEqual(session.draft, "保留这句话")
        XCTAssertEqual(lookup.items.count, 2)
    }

    func testCardLanguagesAreIndependentOfTheConversation() {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        lookup.chooseCard(.with(id: "ja")!, top: false)
        XCTAssertEqual(lookup.cardTo.id, "ja")
        XCTAssertEqual(session.them.id, "en", "在卡片上换语言不改对话")
        lookup.swapCard()
        XCTAssertEqual([lookup.cardFrom.id, lookup.cardTo.id], ["ja", "zh-Hans"])
        lookup.chooseCard(lookup.cardTo, top: true)
        XCTAssertNotEqual(lookup.cardFrom, lookup.cardTo, "两边不能是同一种")
    }

    func testCommitUsesTheCardPairAndSavesOnlyToHistory() async {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        lookup.chooseCard(.with(id: "ja")!, top: false)
        lookup.commitCard("多少钱？")
        await waitUntil("译完") { lookup.items.last?.state == .done }
        XCTAssertEqual(lookup.items.map(\.toID), ["ja"])
        XCTAssertTrue(session.turns.isEmpty, "卡片上的句子不进对话")
        XCTAssertEqual(history.saved.map(\.turn.sourceText), ["多少钱？"])
        XCTAssertNil(lookup.commitCard("   "), "空白不出卡")
    }

    /// 键盘上的发送键在多行输入框里是「往文字里塞一个换行」：只多这一个换行才算，粘贴进来的多行不算
    func testReturnKeyIsExactlyOneInsertedNewline() {
        XCTAssertTrue(TextComposition.isReturnKey("你好\n", after: "你好"))
        XCTAssertTrue(TextComposition.isReturnKey("你\n好", after: "你好"), "光标在中间按的")
        XCTAssertTrue(TextComposition.isReturnKey("\n", after: ""))
        XCTAssertFalse(TextComposition.isReturnKey("你好吗", after: "你好"))
        XCTAssertFalse(TextComposition.isReturnKey("你好\n\n", after: "你好"))
        XCTAssertFalse(TextComposition.isReturnKey("第一行\n第二行", after: ""), "粘贴的多行")
        XCTAssertFalse(TextComposition.isReturnKey("你好", after: "你好"))
        XCTAssertTrue(TextComposition.isReturnKey("你好👩🏽‍💻\n吗", after: "你好👩🏽‍💻吗"))
        XCTAssertTrue(TextComposition.isReturnKey("第一行\n第二\n行", after: "第一行\n第二行"))
        XCTAssertFalse(TextComposition.isReturnKey("第一行\n第二行", after: "第一行\n第二"))
        XCTAssertFalse(TextComposition.isReturnKey("👋\r\n", after: "👋"))
    }

    /// 「下一个」：卡上已经显示的译文跟着新卡走，不先变回三个点；正式译文到了换上
    func testCommittedCardKeepsThePreviewUntilTheRealTranslationArrives() async {
        engine.delay = .milliseconds(80)
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        lookup.commitCard("多少钱？", preview: "预览的译文")
        XCTAssertEqual(lookup.items.last?.translatedText, "预览的译文")
        XCTAssertEqual(lookup.items.last?.state, .translating)
        await waitUntil("译完") { lookup.items.last?.state == .done }
        XCTAssertNotEqual(lookup.items.last?.translatedText, "预览的译文")
        lookup.commitCard("你好", preview: "  ")
        XCTAssertNil(lookup.items.last?.translatedText, "空白的预览不算译文")
    }

    /// 往下收起再拉上来：没定稿的字还在，对话那边的半句照样归还
    func testUnfinishedCardTextSurvivesClosingTheSheet() {
        session.updateDraft("对话里打了一半")
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        XCTAssertEqual(session.draft, "")
        session.updateDraft("卡片里打了一半")
        lookup.end(keepTranslating: true)
        XCTAssertEqual(session.draft, "对话里打了一半")
        lookup.begin(cards: true)
        XCTAssertEqual(session.draft, "卡片里打了一半")
    }

    func testClosingTheSheetKeepsTranslating() async {
        engine.delay = .milliseconds(80)
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        lookup.commitCard("还在翻")
        lookup.end(keepTranslating: true)
        await waitUntil("收起后照样译完") { lookup.items.last?.state == .done }
    }

    func testDictationFillsTextWithoutTouchingTheConversation() async {
        recognizer.script = [.partial("多少"), .final("多少钱")]
        var heard: [String] = []
        var ended = false
        session.dictate(.with(id: "zh-Hans")!, onText: { heard.append($0) }, onEnd: { ended = true })
        XCTAssertEqual(session.dictating?.id, "zh-Hans")
        await waitUntil("听完") { ended }
        XCTAssertFalse(heard.isEmpty)
        XCTAssertNil(session.dictating)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(engine.calls.isEmpty, "听写本身不翻译")
    }

    func testDictionaryWordsSplitChineseAndEnglish() {
        XCTAssertEqual(TranslateCards.words(in: "Excuse me, excuse me!"), ["Excuse", "me"])
        XCTAssertFalse(TranslateCards.words(in: "请问洗手间在哪里？").contains("？"))
        XCTAssertGreaterThan(TranslateCards.words(in: "请问洗手间在哪里？").count, 1)
        XCTAssertTrue(TranslateCards.words(in: "  ").isEmpty)
        XCTAssertTrue(TranslateCards.words(in: "hello", limit: 0).isEmpty)
        XCTAssertEqual(TranslateCards.words(in: "one two three", limit: 2), ["one", "two"])
    }

    func testDirectionTracksBothTextAndSelectedLanguages() {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        let text = "Where is the train station?"
        XCTAssertEqual(lookup.cardDirection(for: text).from, .en)
        XCTAssertEqual(lookup.cardDirection(for: text).to, .zhHans)
        lookup.chooseCard(.with(id: "ja")!, top: true)
        XCTAssertEqual(lookup.cardDirection(for: text).to.id, "ja")
        XCTAssertEqual(lookup.cardDirection(for: "123").from.id, "ja")
        lookup.swapCard()
        XCTAssertEqual(lookup.cardDirection(for: "123").from, .en)
        XCTAssertEqual(lookup.cardDirection(for: "").to.id, "ja")
        lookup.commitCard("123")
        XCTAssertEqual(lookup.items.last?.fromID, "en")
        XCTAssertEqual(lookup.items.last?.toID, "ja")
        lookup.end()
    }

    func testOldPreviewCannotBeUsedWhileComposingOrAfterChangingLanguages() async {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        session.updateDraft("你好")
        await waitUntil { session.currentCardTranslation != nil }
        session.updateDraft("你好", composing: true)
        XCTAssertNil(session.currentCardTranslation, "输入法开始组合时可能先回写同样的字")
        session.updateDraft("你好ma", composing: true)
        XCTAssertEqual(session.previewDraft, "你好")
        XCTAssertNil(session.currentCardTranslation)
        session.updateDraft("你好吗")
        XCTAssertNil(session.currentCardTranslation)
        await waitUntil { session.currentCardTranslation != nil }
        lookup.chooseCard(.with(id: "ja")!, top: false)
        XCTAssertNil(session.currentCardTranslation)
        await waitUntil { session.currentCardTranslation != nil }
        _ = session.takeDraft()
        XCTAssertNil(session.currentCardTranslation)
        lookup.end()
    }

    func testChangingTargetPreservesDetectedSourceAndDoesNotRestartIdenticalPreview() async {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        session.updateDraft("Where is the train station?")
        await waitUntil { session.currentCardTranslation != nil }
        XCTAssertEqual(lookup.writingPair.from, .en)
        lookup.chooseCard(.zhHans, top: false)
        XCTAssertNotNil(session.currentCardTranslation)
        lookup.chooseCard(.with(id: "ja")!, top: false)
        await waitUntil { session.currentCardTranslation != nil }
        XCTAssertEqual(engine.calls.map(\.from), ["en", "en"])
        XCTAssertEqual(engine.calls.map(\.to), ["zh-Hans", "ja"])
        XCTAssertEqual(lookup.writingPair.to.id, "ja")
        XCTAssertEqual(session.me, .zhHans)
        XCTAssertEqual(session.them, .en)
        lookup.end()
    }

    func testRewriteUsesNewPairAndReplacesOnlyTheCardDraft() async {
        session.updateDraft("对话里的半句")
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        session.updateDraft("另一句")
        lookup.rewriteCard("How much is it?", from: .en, to: .with(id: "ja")!)
        await waitUntil { session.currentCardTranslation != nil }
        XCTAssertEqual(engine.calls.map(\.text), ["How much is it?"])
        XCTAssertEqual(engine.calls.first?.from, "en")
        XCTAssertEqual(engine.calls.first?.to, "ja")
        XCTAssertEqual(session.currentCardTranslation, "T(How much is it?)")
        lookup.end()
        lookup.rewriteCard("过期的回调", from: .en, to: .zhHans)
        XCTAssertEqual(session.draft, "对话里的半句")
        XCTAssertTrue(lookup.items.isEmpty)
    }
}
