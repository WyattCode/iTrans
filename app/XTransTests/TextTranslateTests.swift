import XCTest
@testable import XTrans

/// 文本翻译页（设计稿 text-translate-options 方案 B）：读音行、翻译方向、不进当前对话、单独存历史。
@MainActor
final class TextTranslateTests: XCTestCase {
    private var synthesizer: FakeSynthesizer!
    private var engine: ScriptedEngine!
    private var history: FakeHistory!
    private var session: ConversationSession!

    override func setUp() async throws {
        synthesizer = FakeSynthesizer()
        engine = ScriptedEngine()
        history = FakeHistory()
        session = ConversationSession(recognizer: FakeRecognizer(), synthesizer: synthesizer, engine: engine, history: history)
        session.previewDelay = .milliseconds(5)
    }

    private func waitUntil(_ message: String = "", timeout: Duration = .seconds(2), _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("等待超时：\(message)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: 读音行

    func testChineseGetsPinyinWithToneMarksAndHalfWidthPunctuation() {
        XCTAssertEqual(Reading.line(for: "你好", languageID: "zh-Hans"), "Nǐ hǎo")
        let line = Reading.line(for: "这个座位有人吗？", languageID: "zh-Hans")
        XCTAssertEqual(line, "Zhè gè zuò wèi yǒu rén ma?")
    }

    /// 逐字转写不认多音字（「地铁」读成 de tiě、「多长」读成 duō zhǎng）——改成按词读之后这些要对
    func testPinyinReadsWordsNotSingleCharacters() {
        XCTAssertEqual(Reading.line(for: "请问最近的地铁站怎么走？", languageID: "zh-Hans"), "Qǐng wèn zuì jìn de dì tiě zhàn zěn me zǒu?")
        XCTAssertEqual(Reading.line(for: "大概要多长时间？", languageID: "zh-Hans"), "Dà gài yào duō cháng shí jiān?")
        XCTAssertEqual(Reading.line(for: "银行行长", languageID: "zh-Hans"), "Yín háng háng zhǎng")
        XCTAssertEqual(Reading.line(for: "音乐厅", languageID: "zh-Hans"), "Yīn yuè tīng")
        XCTAssertEqual(Reading.line(for: "女儿", languageID: "zh-Hans"), "Nǚ ér", "ü 不能显示成 v")
        XCTAssertEqual(Reading.line(for: "請問地鐵站怎麼走？", languageID: "zh-Hant"), "Qǐng wèn dì tiě zhàn zěn me zǒu?", "繁体和简体读法一样")
    }

    func testReadingKeepsPunctuationNumbersAndLatinWordsTidy() {
        XCTAssertEqual(Reading.line(for: "打扰一下，洗手间在哪里？谢谢！", languageID: "zh-Hans"), "Dǎ rǎo yī xià, xǐ shǒu jiān zài nǎ lǐ? Xiè xiè!")
        XCTAssertEqual(Reading.line(for: "现在是10:30，一共3.5公里。", languageID: "zh-Hans"), "Xiàn zài shì 10:30, yī gòng 3.5 gōng lǐ.")
        XCTAssertEqual(Reading.line(for: "Wi-Fi 密码是多少？", languageID: "zh-Hans"), "Wi-Fi mì mǎ shì duō shǎo?")
        XCTAssertEqual(Reading.line(for: "他说：“你好”", languageID: "zh-Hans"), "Tā shuō: \"nǐ hǎo\"")
    }

    func testJapaneseAndKoreanGetLatinReadings() throws {
        let ja = try XCTUnwrap(Reading.line(for: "こんにちは", languageID: "ja"))
        XCTAssertTrue(ja.lowercased().hasPrefix("kon"), "日文读音应是罗马字，得到：\(ja)")
        XCTAssertFalse(ja.unicodeScalars.contains { $0.value >= 0x3040 && $0.value <= 0x30FF }, "不应还有假名：\(ja)")
        let sentence = try XCTUnwrap(Reading.line(for: "東京駅まで歩いて10分です。", languageID: "ja"))
        XCTAssertTrue(sentence.hasSuffix("desu."), "句号换成半角、前面不留空格，得到：\(sentence)")
        let ko = try XCTUnwrap(Reading.line(for: "안녕하세요", languageID: "ko"))
        XCTAssertTrue(ko.lowercased().hasPrefix("an"), "韩文读音应是罗马字，得到：\(ko)")
    }

    func testNoReadingForLatinLanguagesEmptyOrVeryLongText() {
        XCTAssertNil(Reading.line(for: "Is this seat taken?", languageID: "en"))
        XCTAssertNil(Reading.line(for: "¿Dónde está el baño?", languageID: "es"))
        XCTAssertNil(Reading.line(for: "   ", languageID: "zh-Hans"))
        XCTAssertNil(Reading.line(for: "2026", languageID: "zh-Hans"), "只有数字：转不出读音，不显示")
        XCTAssertNil(Reading.line(for: "你好", languageID: nil))
        XCTAssertNil(Reading.line(for: String(repeating: "很长的一句话", count: 20), languageID: "zh-Hans"))
    }

    // MARK: 翻译方向

    func testDirectionFollowsTheLanguageTheTextIsWrittenIn() {
        let zh = LanguageOption.zhHans, en = LanguageOption.en
        var d = TextLookup.direction(of: "请问售票处在哪里？", me: zh, them: en)
        XCTAssertEqual([d.from.id, d.to.id], ["zh-Hans", "en"])
        d = TextLookup.direction(of: "Is this seat taken? I would like to sit here.", me: zh, them: en)
        XCTAssertEqual([d.from.id, d.to.id], ["en", "zh-Hans"], "粘贴来的对方语言：翻成我的语言")
        d = TextLookup.direction(of: "12345", me: zh, them: en)
        XCTAssertEqual([d.from.id, d.to.id], ["zh-Hans", "en"], "认不出语言时按「我 → 对方」")
    }

    // MARK: 不进当前对话，单独存历史

    func testLookupTranslatesWithoutTouchingTheConversation() async {
        let lookup = TextLookup(session: session)
        let id = lookup.add("  我想要一张去京都的单程票  ")
        XCTAssertNotNil(id)
        XCTAssertEqual(lookup.items.first?.state, .translating)
        await waitUntil("译完") { lookup.items.first?.state == .done }

        XCTAssertEqual(lookup.items.first?.sourceText, "我想要一张去京都的单程票")
        XCTAssertEqual(lookup.items.first?.translatedText, "T(我想要一张去京都的单程票)")
        XCTAssertEqual(lookup.items.first?.kind, .lookup)
        XCTAssertTrue(session.turns.isEmpty, "自己查的句子不能混进正在进行的对话")
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(synthesizer.spoken.isEmpty, "没要朗读就不朗读")
    }

    func testLookupIsSavedAsItsOwnHistoryEntry() async {
        let lookup = TextLookup(session: session)
        lookup.add("第一句")
        lookup.add("第二句")
        await waitUntil("两句都译完") { lookup.items.allSatisfy { $0.state == .done } }
        await waitUntil("两句都存了") { history.saved.count == 2 }

        let ids = Set(history.saved.map(\.info.id))
        XCTAssertEqual(ids.count, 1, "同一次进页面查的句子存在同一条历史里")
        XCTAssertNotEqual(ids.first, session.conversationID, "不能存进当前对话那一条")
        XCTAssertEqual(history.saved.first?.info.title, "第一句")
        XCTAssertTrue(history.saved.allSatisfy { $0.turn.kind == .lookup && $0.turn.translatedText != nil })
    }

    func testLookupIsNotSavedWhenHistoryIsOff() async {
        session.savesHistory = false
        let lookup = TextLookup(session: session)
        lookup.add("不要存")
        await waitUntil("译完") { lookup.items.first?.state == .done }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(history.saved.isEmpty)
    }

    func testSpeakOnSendReadsTheTranslationInTheTargetLanguage() async {
        let lookup = TextLookup(session: session)
        lookup.add("你好", speak: true)
        await waitUntil("朗读") { !synthesizer.spoken.isEmpty }
        XCTAssertEqual(synthesizer.spoken.first?.text, "T(你好)")
        XCTAssertEqual(synthesizer.spoken.first?.code, "en-US")
    }

    func testFailedLookupCanBeRetried() async {
        engine.shouldFail = true
        let lookup = TextLookup(session: session)
        let id = lookup.add("会失败")!
        await waitUntil("失败") { if case .failed = lookup.items.first?.state { return true } else { return false } }
        XCTAssertNil(lookup.items.first?.translatedText)

        engine.shouldFail = false
        lookup.retry(id)
        await waitUntil("重试成功") { lookup.items.first?.state == .done }
        XCTAssertEqual(lookup.items.first?.translatedText, "T(会失败)")
    }

    func testPastedLinesBecomeOneSentenceEachAndAreCapped() async {
        let lookup = TextLookup(session: session)
        XCTAssertEqual(lookup.addLines(["  ", "\t"]).added, 0)
        XCTAssertTrue(lookup.items.isEmpty)
        let two = lookup.addLines(["第一行", "", "  第二行 "])
        XCTAssertEqual(two.added, 2)
        XCTAssertEqual(two.omitted, 0)
        XCTAssertEqual(lookup.items.map(\.sourceText), ["第一行", "第二行"])

        let many = (0..<50).map { "行\($0)" }
        let big = TextLookup(session: session)
        let result = big.addLines(many)
        XCTAssertEqual(result.added, TextLookup.maxPastedLines)
        XCTAssertEqual(result.omitted, 50 - TextLookup.maxPastedLines, "超出上限的行数要报出来（页面上提示用户），不能悄悄丢掉")
        XCTAssertEqual(big.items.count, TextLookup.maxPastedLines)
        big.cancelAll()
    }

    func testEmptyTextIsRejected() {
        let lookup = TextLookup(session: session)
        XCTAssertNil(lookup.add("   \n "))
        XCTAssertTrue(lookup.items.isEmpty)
    }

    // MARK: 草稿

    func testTakeDraftReturnsTrimmedTextAndClearsDraftAndPreview() async {
        session.updateDraft("  你好  ")
        await waitUntil("预览出来") { if case .ready = session.preview { return true } else { return false } }
        XCTAssertEqual(session.takeDraft(), "你好")
        XCTAssertEqual(session.draft, "")
        XCTAssertEqual(session.preview, .idle)
        XCTAssertTrue(session.turns.isEmpty, "取走草稿不等于发进对话")
    }

    // MARK: 排队、草稿、关页面（二次复核补的）

    /// 粘贴一批：一次只翻一句（同时发几十个请求会互相打断），也不连着震几十下
    func testPastedLinesAreTranslatedOneAtATimeAndDoNotCountAsFinishedTurns() async {
        engine.delay = .milliseconds(15)
        let lookup = TextLookup(session: session)
        lookup.addLines(["第一行", "第二行", "第三行", "第四行", "第五行"])
        await waitUntil("五行都译完") { lookup.items.allSatisfy { $0.state == .done } }
        XCTAssertEqual(engine.maxInFlight, 1)
        XCTAssertEqual(lookup.items.map(\.translatedText), ["T(第一行)", "T(第二行)", "T(第三行)", "T(第四行)", "T(第五行)"])
        XCTAssertEqual(session.translatedCount, 0, "粘贴的一批不算「翻完一句」（震动、评分计数）")

        lookup.add("自己打的一句")
        await waitUntil("译完") { lookup.items.last?.state == .done }
        XCTAssertEqual(session.translatedCount, 1, "自己打的算")
    }

    /// 这一页和对话共用输入条：这里没发出去的字不能带回对话（对话流输入框里凭空多一句，一点就发给对方）
    func testUnsentTextOnTheTextPageDoesNotLeakIntoTheConversation() {
        let lookup = TextLookup(session: session)
        lookup.begin()
        session.updateDraft("Where is the toilet")
        lookup.end()
        XCTAssertEqual(session.draft, "")
        XCTAssertEqual(session.preview, .idle)
    }

    func testConversationDraftIsPutAsideAndRestoredAroundTheTextPage() {
        session.updateDraft("对话里打了一半")
        let lookup = TextLookup(session: session)
        lookup.begin()
        XCTAssertEqual(session.draft, "", "对话里的半句不能出现在文本翻译页的输入框里")
        session.updateDraft("查的字")
        lookup.end()
        XCTAssertEqual(session.draft, "对话里打了一半")
    }

    /// 没翻完就关页面：原话也要进历史（以前这几句哪儿都找不到），并且不再算数、不再朗读
    func testSentencesStillTranslatingWhenThePageClosesAreSavedWithoutTranslation() async {
        engine.delay = .milliseconds(200)
        let lookup = TextLookup(session: session)
        lookup.begin()
        lookup.add("正在翻", speak: true)
        lookup.add("还在排队")
        try? await Task.sleep(for: .milliseconds(20))
        lookup.end()
        XCTAssertEqual(history.saved.map(\.turn.sourceText), ["正在翻", "还在排队"])
        XCTAssertTrue(history.saved.allSatisfy { $0.turn.translatedText == nil && $0.turn.kind == .lookup })
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(history.saved.count, 2, "关了之后不再多存")
        XCTAssertEqual(session.translatedCount, 0)
        XCTAssertTrue(synthesizer.spoken.isEmpty)
        XCTAssertEqual(engine.calls.count, 1, "排队的那句不再发出去")
    }

    func testRetryWhileStillQueuedDoesNotTranslateTwice() async {
        engine.delay = .milliseconds(15)
        let lookup = TextLookup(session: session)
        let id = lookup.add("只翻一次")!
        lookup.retry(id)
        lookup.retry(id)
        await waitUntil("译完") { lookup.items.first?.state == .done }
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(engine.calls.count, 1)
    }

    // MARK: 预览方向

    func testPreviewFollowsTheLanguageOfTheTextWhileTheTextPageIsOpen() async {
        session.setPreviewDirection { text, me, them in TextLookup.direction(of: text, me: me, them: them) }
        session.updateDraft("Is this seat taken? I would like to sit here.")
        await waitUntil("外文预览") { if case .ready = session.preview { return true } else { return false } }
        XCTAssertEqual(engine.calls.last?.from, "en", "打的是对方语言：预览要翻成我的语言，和发出去后的正式译文一个方向")
        XCTAssertEqual(engine.calls.last?.to, "zh-Hans")

        session.updateDraft("请问售票处在哪里？")
        await waitUntil("中文预览") { engine.calls.last?.text == "请问售票处在哪里？" }
        XCTAssertEqual(engine.calls.last?.from, "zh-Hans")
        XCTAssertEqual(engine.calls.last?.to, "en")
    }

    func testPreviewGoesBackToMeToThemAfterLeavingTheTextPage() async {
        session.setPreviewDirection { text, me, them in TextLookup.direction(of: text, me: me, them: them) }
        session.updateDraft("Is this seat taken? I would like to sit here.")
        await waitUntil("外文预览") { engine.calls.last?.from == "en" }

        session.setPreviewDirection(nil)          // 离开页面：手里的草稿按对话的规则重算
        await waitUntil("重算") { engine.calls.last?.from == "zh-Hans" }
        XCTAssertEqual(engine.calls.last?.to, "en", "对话里打字的一定是我：固定「我 → 对方」")
        XCTAssertEqual(engine.calls.last?.text, "Is this seat taken? I would like to sit here.")
    }

    // MARK: 轮次类型

    func testLookupKindSurvivesTheHistoryRoundTrip() {
        XCTAssertEqual(TurnKind(rawValue: "lookup"), .lookup)
        XCTAssertNotNil(TurnKind.lookup.label)
    }
}

extension TextTranslateTests {
    func testDeletingLookupAfterClosingCancelsRunningAndQueuedCards() async throws {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        lookup.add("已完成")
        await waitUntil { history.saved.count == 1 }
        let firstID = try XCTUnwrap(history.saved.first?.info.id)
        let current = session.conversationID
        engine.delay = .milliseconds(160)
        lookup.add("运行中")
        lookup.add("排队中")
        await waitUntil { engine.inFlight == 1 }
        lookup.end(keepTranslating: true)
        session.deleteConversation(firstID)
        await waitUntil { engine.inFlight == 0 }
        XCTAssertTrue(lookup.items.isEmpty)
        XCTAssertEqual(history.saved.count, 1)
        XCTAssertEqual(history.deletedConversations, [firstID])
        XCTAssertEqual(session.conversationID, current)
        engine.delay = nil
        lookup.begin(cards: true)
        lookup.add("重新开始")
        await waitUntil { history.saved.count == 2 }
        XCTAssertNotEqual(history.saved.last?.info.id, firstID)
        XCTAssertEqual(history.saved.last?.info.title, "重新开始")
        XCTAssertEqual(engine.calls.map(\.text), ["已完成", "运行中", "重新开始"])
        lookup.end()
    }

    func testClearAllCannotRecreateHistoryFromBackgroundLookup() async {
        let lookup = TextLookup(session: session)
        lookup.begin(cards: true)
        engine.delay = .milliseconds(200)
        lookup.add("别存回来")
        await waitUntil { engine.inFlight == 1 }
        lookup.end(keepTranslating: true)
        session.clearAllHistory()
        await waitUntil { engine.inFlight == 0 }
        XCTAssertEqual(history.deleteAllCount, 1)
        XCTAssertTrue(history.saved.isEmpty)
        XCTAssertTrue(lookup.items.isEmpty)
    }

    func testDifferentHistoryEntryDoesNotCancelActiveLookup() async {
        let lookup = TextLookup(session: session)
        engine.delay = .milliseconds(50)
        lookup.add("保留")
        session.deleteConversation(UUID())
        await waitUntil { history.saved.count == 1 }
        XCTAssertEqual(lookup.items.first?.translatedText, "T(保留)")
    }

    func testPrivateLookupCannotLeakInSavedTitleOrRetry() async throws {
        let lookup = TextLookup(session: session)
        session.savesHistory = false
        engine.delay = .milliseconds(70)
        let id = try XCTUnwrap(lookup.add("隐私", pair: (.en, .zhHans)))
        await waitUntil { engine.inFlight == 1 }
        session.savesHistory = true
        lookup.add("可存", pair: (.zhHans, .en))
        await waitUntil { lookup.items.allSatisfy { $0.state == .done } }
        lookup.retry(id)
        await waitUntil { lookup.items.first?.state == .done }
        XCTAssertEqual(history.saved.map(\.turn.sourceText), ["可存"])
        XCTAssertEqual(history.saved.first?.info.title, "可存")
        XCTAssertEqual(history.saved.first?.info.me, .zhHans)
    }

    func testClosingFullScreenLookupStopsProgressAndMakesCardsRetryable() async throws {
        let lookup = TextLookup(session: session)
        engine.delay = .milliseconds(200)
        lookup.begin()
        let first = try XCTUnwrap(lookup.add("未完成"))
        lookup.add("已有预览", preview: "preview")
        lookup.end()
        if case .failed = lookup.items.first?.state {} else { XCTFail("已取消的卡片不能一直旋转") }
        XCTAssertEqual(lookup.items.last?.state, .done)
        lookup.begin()
        engine.delay = nil
        lookup.retry(first)
        await waitUntil { lookup.items.first?.state == .done }
        lookup.end()
    }
}
