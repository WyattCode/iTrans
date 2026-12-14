import SwiftData
import XCTest
@testable import XTrans

// MARK: - 重命名 / 收藏（状态机）

@MainActor
final class HistoryRenameTests: XCTestCase {
    private var history: FakeHistory!
    private var session: ConversationSession!

    override func setUp() async throws {
        history = FakeHistory()
        session = ConversationSession(recognizer: QueueRecognizer(), synthesizer: FakeSynthesizer(), engine: ScriptedEngine(), history: history)
    }

    private func send(_ text: String) async {
        session.sendText(text)
        let deadline = ContinuousClock.now + .seconds(2)
        while session.currentTurn?.state != .done, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testRenameCurrentConversationOverridesAutomaticTitle() async {
        await send("你好")
        XCTAssertEqual(session.title, "你好")
        session.renameConversation(session.conversationID, to: "  东京行程  ")
        XCTAssertEqual(session.title, "东京行程", "首尾空白要去掉")
        XCTAssertEqual(history.renamed.last?.title, "东京行程")
        XCTAssertEqual(history.renamed.last?.id, session.conversationID)
    }

    func testCustomTitleIsMarkedCustomWhenLaterTurnsAreSaved() async {
        await send("第一句")
        session.renameConversation(session.conversationID, to: "我的标题")
        await send("第二句")
        let last = history.saved.last
        XCTAssertEqual(last?.info.title, "我的标题", "后来的轮次保存时不能把标题改回第一句话")
        XCTAssertEqual(last?.info.titleIsCustom, true)
    }

    func testAutomaticTitleIsNotMarkedCustom() async {
        await send("第一句")
        XCTAssertEqual(history.saved.last?.info.titleIsCustom, false)
    }

    func testBlankRenameIsIgnored() async {
        await send("你好")
        session.renameConversation(session.conversationID, to: "   ")
        XCTAssertEqual(session.title, "你好")
        XCTAssertTrue(history.renamed.isEmpty)
    }

    func testRenamingAnotherConversationDoesNotChangeTheCurrentTitle() async {
        await send("你好")
        let other = UUID()
        session.renameConversation(other, to: "别的对话")
        XCTAssertEqual(session.title, "你好")
        XCTAssertEqual(history.renamed.last?.id, other)
    }

    func testNewConversationClearsCustomTitle() async {
        await send("你好")
        session.renameConversation(session.conversationID, to: "旧标题")
        session.newConversation()
        XCTAssertEqual(session.title, "新对话")
        await send("你好吗")
        XCTAssertEqual(session.title, "你好吗")
        XCTAssertEqual(history.saved.last?.info.titleIsCustom, false)
    }

    func testLoadRestoresACustomTitle() {
        let id = UUID()
        history.infos[id] = ConversationInfo(id: id, title: "自定义", me: .zhHans, them: .en,
                                             createdAt: Date(), titleIsCustom: true)
        history.storedTurns[id] = [Turn(speaker: .me, sourceText: "原话", translatedText: "x", state: .done)]
        session.load(id)
        XCTAssertEqual(session.title, "自定义", "载入后标题仍是用户改的，不是第一句话")
    }

    func testLoadOfAutomaticTitleKeepsDerivingFromFirstSentence() {
        let id = UUID()
        history.infos[id] = ConversationInfo(id: id, title: "原话", me: .zhHans, them: .en, createdAt: Date())
        history.storedTurns[id] = [Turn(speaker: .me, sourceText: "原话", translatedText: "x", state: .done)]
        session.load(id)
        XCTAssertNil(session.customTitle)
    }

    func testSetFavoriteDelegatesToStore() {
        let id = UUID()
        session.setFavorite(true, for: id)
        session.setFavorite(false, for: id)
        XCTAssertEqual(history.favorites.map(\.value), [true, false])
        XCTAssertEqual(history.favorites.first?.id, id)
    }

    func testStaticTranscriptDoesNotNeedALoadedConversation() {
        let turns = [
            Turn(speaker: .me, sourceText: "你好", translatedText: "Hello", state: .done),
            Turn(speaker: .them, sourceText: "Hi", translatedText: "嗨", state: .done),
        ]
        let text = ConversationSession.transcript(turns: turns, me: .zhHans, them: .en)
        XCTAssertTrue(text.contains("我（中文）：你好"))
        XCTAssertTrue(text.contains("→（English）Hello"))
        XCTAssertTrue(text.contains("对方（English）：Hi"))
        XCTAssertTrue(text.contains("→（中文）嗨"))
    }
}

// MARK: - SwiftData 存储里的重命名 / 收藏 / 筛选

@MainActor
final class HistoryStoreFeaturesTests: XCTestCase {
    private var container: ModelContainer!
    private var store: SwiftDataHistoryStore!

    override func setUp() async throws {
        container = try SwiftDataHistoryStore.makeContainer(inMemory: true)
        store = SwiftDataHistoryStore(container: container)
    }

    private func info(_ id: UUID = UUID(), title: String = "自动标题", custom: Bool = false) -> ConversationInfo {
        ConversationInfo(id: id, title: title, me: .zhHans, them: .en, createdAt: Date(timeIntervalSince1970: 100), titleIsCustom: custom)
    }

    private func turn(_ text: String, translated: String = "t", kind: TurnKind = .voice) -> Turn {
        Turn(speaker: .me, sourceText: text, translatedText: translated, state: .done, kind: kind)
    }

    private func records() -> [ConversationRecord] {
        (try? container.mainContext.fetch(FetchDescriptor<ConversationRecord>())) ?? []
    }

    func testRenameSetsTitleAndCustomFlag() {
        let i = info()
        store.save(turn("a"), in: i)
        store.rename(conversationID: i.id, to: "  新名字 ")
        XCTAssertEqual(store.info(of: i.id)?.title, "新名字")
        XCTAssertEqual(store.info(of: i.id)?.titleIsCustom, true)
    }

    func testAutomaticTitleCannotOverwriteACustomOne() {
        let i = info()
        store.save(turn("a"), in: i)
        store.rename(conversationID: i.id, to: "我改的")
        store.save(turn("b"), in: info(i.id, title: "又一个自动标题"))       // 自动标题 → 不能覆盖
        XCTAssertEqual(store.info(of: i.id)?.title, "我改的")
        store.save(turn("c"), in: info(i.id, title: "再次改名", custom: true)) // 用户的改名 → 可以覆盖
        XCTAssertEqual(store.info(of: i.id)?.title, "再次改名")
    }

    func testAutomaticTitleStillFollowsTheFirstSentenceUntilRenamed() {
        let i = info(title: "旧")
        store.save(turn("a"), in: i)
        store.save(turn("b"), in: info(i.id, title: "新"))
        XCTAssertEqual(store.info(of: i.id)?.title, "新")
        XCTAssertEqual(store.info(of: i.id)?.titleIsCustom, false)
    }

    func testBlankOrUnknownRenameIsIgnored() {
        let i = info()
        store.save(turn("a"), in: i)
        store.rename(conversationID: i.id, to: "   ")
        store.rename(conversationID: UUID(), to: "没有这场对话")
        XCTAssertEqual(store.info(of: i.id)?.title, "自动标题")
    }

    func testFavoriteTogglesAndUnknownIDIsIgnored() {
        let i = info()
        store.save(turn("a"), in: i)
        XCTAssertEqual(records().first?.isFavorite, false, "旧数据迁移后默认不收藏")
        store.setFavorite(true, conversationID: i.id)
        XCTAssertEqual(records().first?.isFavorite, true)
        store.setFavorite(false, conversationID: i.id)
        XCTAssertEqual(records().first?.isFavorite, false)
        store.setFavorite(true, conversationID: UUID())          // 不存在的 id：不崩、不影响别的
        XCTAssertEqual(records().first?.isFavorite, false)
    }

    func testFilterAllFavoritesAndImages() {
        let plain = info(title: "普通"), fav = info(title: "收藏的"), photo = info(title: "有图的")
        store.save(turn("hello"), in: plain)
        store.save(turn("world"), in: fav)
        store.setFavorite(true, conversationID: fav.id)
        store.save(turn("菜单", kind: .photo), in: photo)
        let all = records()

        XCTAssertEqual(Set(HistoryFilter.apply(all, filter: .all, query: "").map(\.title)), ["普通", "收藏的", "有图的"])
        XCTAssertEqual(HistoryFilter.apply(all, filter: .favorites, query: "").map(\.title), ["收藏的"])
        XCTAssertEqual(HistoryFilter.apply(all, filter: .withImages, query: "").map(\.title), ["有图的"])
    }

    func testSearchMatchesTitleSourceAndTranslationCaseInsensitively() {
        let a = info(title: "地铁"), b = info(title: "餐厅")
        store.save(turn("请问车站在哪", translated: "Where is the Station"), in: a)
        store.save(turn("来两碗拉面", translated: "Two bowls of ramen"), in: b)
        let all = records()
        XCTAssertEqual(HistoryFilter.apply(all, filter: .all, query: "地铁").map(\.title), ["地铁"], "按标题")
        XCTAssertEqual(HistoryFilter.apply(all, filter: .all, query: "拉面").map(\.title), ["餐厅"], "按原文")
        XCTAssertEqual(HistoryFilter.apply(all, filter: .all, query: "STATION").map(\.title), ["地铁"], "按译文，不分大小写")
        XCTAssertTrue(HistoryFilter.apply(all, filter: .all, query: "不存在").isEmpty)
        XCTAssertEqual(HistoryFilter.apply(all, filter: .all, query: "   ").count, 2, "空白关键词等于没有关键词")
    }

    func testFilterAndSearchCombine() {
        let a = info(title: "甲"), b = info(title: "乙")
        store.save(turn("苹果"), in: a)
        store.save(turn("苹果"), in: b)
        store.setFavorite(true, conversationID: b.id)
        XCTAssertEqual(HistoryFilter.apply(records(), filter: .favorites, query: "苹果").map(\.title), ["乙"])
    }

    func testOrderedTurnsAreChronologicalAndHasImagesIsAccurate() {
        let i = info()
        var late = turn("晚", kind: .photo); late.createdAt = Date(timeIntervalSince1970: 300)
        var early = turn("早"); early.createdAt = Date(timeIntervalSince1970: 100)
        store.save(late, in: i)
        store.save(early, in: i)
        let record = try! XCTUnwrap(records().first)
        XCTAssertEqual(record.orderedTurns.map(\.sourceText), ["早", "晚"])
        XCTAssertTrue(record.hasImages)
    }
}

extension HistoryStoreFeaturesTests {
    func testLookupFiltersSeparateTypedMessagesAndKeepLegacyMixedChats() throws {
        let chat = info(), lookup = info(), mixed = info()
        store.save(turn("相同标题", kind: .text), in: chat)
        store.save(turn("相同标题", translated: "café", kind: .lookup), in: lookup)
        store.save(turn("以前查过", kind: .lookup), in: mixed)
        store.save(turn("菜单", kind: .photo), in: mixed)
        store.setFavorite(true, conversationID: lookup.id)
        let rows = records()
        func ids(_ filter: HistoryFilter, _ text: String = "") -> Set<UUID> {
            Set(HistoryFilter.apply(rows, filter: filter, query: text).map(\.id))
        }
        XCTAssertEqual(ids(.all), [chat.id, lookup.id, mixed.id])
        XCTAssertEqual(ids(.lookups), [lookup.id])
        XCTAssertEqual(ids(.conversations), [chat.id, mixed.id])
        XCTAssertEqual(ids(.withImages), [mixed.id])
        XCTAssertEqual(ids(.favorites, " CAFE "), [lookup.id])
        XCTAssertTrue(ids(.lookups, "菜单").isEmpty)
        let summary = HistorySummary(try XCTUnwrap(rows.first { $0.id == mixed.id }))
        XCTAssertTrue(summary.hasImages)
        XCTAssertFalse(summary.isLookup)
        XCTAssertEqual(summary.count, 2)
    }

    func testLookupLanguagesUseOriginalDirectionThenDetectMoreThanOnePair() throws {
        let conversation = info()
        func lookup(_ from: String, _ to: String, time: TimeInterval) -> Turn {
            Turn(speaker: .me, sourceText: "示例", translatedText: "OK", state: .done,
                 createdAt: Date(timeIntervalSince1970: time), kind: .lookup, fromID: from, toID: to)
        }
        store.save(lookup("en", "fr", time: 200), in: conversation)
        store.save(lookup("fr", "en", time: 130), in: conversation)
        let row = try XCTUnwrap(records().first)
        XCTAssertEqual(HistorySummary(row).languages, "FR ⇄ EN")
        store.save(lookup("ja", "fr", time: 250), in: conversation)
        XCTAssertEqual(HistorySummary(row).languages, String(localized: "多种语言"))
    }

    func testRetryInHistoryDoesNotReplaceChatOrItsDraft() async throws {
        let engine = ScriptedEngine()
        let session = ConversationSession(recognizer: FakeRecognizer(), synthesizer: FakeSynthesizer(),
                                          engine: engine, history: store)
        let current = session.conversationID
        session.addIncoming(source: "Hello", translated: "你好", kind: .paste)
        session.updateDraft("正在编辑")
        let i = info(title: "个人标题", custom: true)
        let failed = Turn(speaker: .them, sourceText: "Bonjour", state: .failed("error"),
                          kind: .lookup, fromID: "fr", toID: "en")
        store.save(failed, in: i)
        session.load(i.id)
        XCTAssertEqual(session.conversationID, current)
        let text = try await session.retryHistoryLookup(failed, in: i.id)
        XCTAssertEqual(text, "T(Bonjour)")
        XCTAssertEqual(store.turns(in: i.id).first?.translatedText, text)
        XCTAssertEqual(store.info(of: i.id)?.title, "个人标题")
        XCTAssertEqual(session.conversationID, current)
        XCTAssertEqual(session.turns.map(\.sourceText), ["Hello"])
        XCTAssertEqual(session.draft, "正在编辑")
        let call = try XCTUnwrap(engine.calls.first { $0.text == "Bonjour" })
        XCTAssertEqual(call.from, "fr")
        XCTAssertEqual(call.to, "en")
        session.cancelAll()
    }

    func testDeletingRecordWhileRetryIsRunningCannotRestoreIt() async {
        let engine = ScriptedEngine()
        engine.delay = .milliseconds(120)
        let session = ConversationSession(recognizer: FakeRecognizer(), synthesizer: FakeSynthesizer(),
                                          engine: engine, history: store)
        let i = info()
        let failed = Turn(speaker: .me, sourceText: "重试", state: .failed("error"), kind: .lookup)
        store.save(failed, in: i)
        let retry = Task { try await session.retryHistoryLookup(failed, in: i.id) }
        let end = ContinuousClock.now + .seconds(1)
        while engine.calls.isEmpty && ContinuousClock.now < end { await Task.yield() }
        XCTAssertFalse(engine.calls.isEmpty)
        session.deleteConversation(i.id)
        do {
            _ = try await retry.value
            XCTFail("记录已删除，不能更新")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(store.info(of: i.id))
        XCTAssertTrue(store.turns(in: i.id).isEmpty)
    }

    func testPhotoFilterDoesNotTruncateLargeResultsOrIncludeOtherHistories() async throws {
        let context = container.mainContext
        for i in 0..<515 {
            let chat = ConversationRecord(id: UUID(), title: "记录 \(i)", createdAt: Date(), meID: "zh-Hans", themID: "en")
            context.insert(chat)
            let turn = TurnRecord(id: UUID(), speakerRaw: "them", sourceText: "图片文字", translatedText: "Image",
                                  engineName: nil, latency: nil, createdAt: Date(), kindRaw: TurnKind.photo.rawValue)
            turn.conversation = chat
            context.insert(turn)
        }
        try context.save()
        let rows = records()
        let result = try await HistoryFilter.withImages.matchingIDs(rows, query: "")
        XCTAssertEqual(result.count, 515)
        let subset = Array(rows.prefix(3))
        let small = try await HistoryFilter.withImages.matchingIDs(subset, query: "image")
        XCTAssertEqual(small, Set(subset.map(\.id)))
    }

    func testBatchFilteringReturnsTheSameIDsAndHonorsCancellation() async throws {
        for i in 0..<18 {
            let item = info(title: "记录 \(i)")
            let kind: TurnKind = i.isMultiple(of: 3) ? .photo : (i.isMultiple(of: 2) ? .lookup : .voice)
            store.save(turn("文档 \(i)", translated: "Café \(i)", kind: kind), in: item)
            if i.isMultiple(of: 5) { store.setFavorite(true, conversationID: item.id) }
        }
        let rows = records()
        for filter in HistoryFilter.allCases {
            for text in ["", " CAFE ", "文档 1", "no results"] {
                let ids = try await filter.matchingIDs(rows, query: text)
                XCTAssertEqual(ids, Set(HistoryFilter.apply(rows, filter: filter, query: text).map(\.id)))
            }
        }
        let search = Task { try await HistoryFilter.all.matchingIDs(rows, query: "文档") }
        search.cancel()
        do {
            _ = try await search.value
            XCTFail("取消后不能发布旧结果")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testDeletionWhileSavingIsOffUpdatesOnlyTheStoredTitle() {
        let session = ConversationSession(recognizer: FakeRecognizer(), synthesizer: FakeSynthesizer(),
                                          engine: ScriptedEngine(), history: store)
        let first = session.addIncoming(source: "Remove me", translated: "删除", kind: .paste)
        let second = session.addIncoming(source: "Keep me", translated: "保留", kind: .paste)
        session.addIncoming(source: "Another", translated: "其他", kind: .paste)
        session.savesHistory = false
        session.addIncoming(source: "Private", translated: "隐私", kind: .paste)
        session.deleteTurn(first)
        XCTAssertEqual(store.info(of: session.conversationID)?.title, "Keep me")
        store.rename(conversationID: session.conversationID, to: "Name")
        session.deleteTurn(second)
        XCTAssertEqual(store.info(of: session.conversationID)?.title, "Name")
        XCTAssertEqual(store.turns(in: session.conversationID).map(\.sourceText), ["Another"])
    }

    func testConversationSummaryRecognizesLanguageChangesAndReverseDirection() throws {
        let i = info()
        store.save(Turn(speaker: .them, sourceText: "hi", translatedText: "你好", state: .done,
                        kind: .voice, fromID: "en", toID: "zh-Hans"), in: i)
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(HistorySummary(record).languages, "\(LanguageOption.zhHans.shortName) ⇄ EN")
        store.save(Turn(speaker: .me, sourceText: "你好", translatedText: "Bonjour", state: .done,
                        kind: .text, fromID: "zh-Hans", toID: "fr"), in: i)
        XCTAssertEqual(HistorySummary(record).languages, String(localized: "多种语言"))
    }

    func testRecordingResumesWithoutPublishingPrivateMessagesAsTitles() {
        let session = ConversationSession(recognizer: FakeRecognizer(), synthesizer: FakeSynthesizer(),
                                          engine: ScriptedEngine(), history: store)
        session.savesHistory = false
        session.addIncoming(source: "Private", translated: "隐私", kind: .paste)
        session.savesHistory = true
        let saved = session.addIncoming(source: "Public", translated: "公开", kind: .paste)
        XCTAssertEqual(store.info(of: session.conversationID)?.title, "Public")
        XCTAssertEqual(store.turns(in: session.conversationID).map(\.id), [saved])
        session.deleteTurn(saved)
        XCTAssertTrue(records().isEmpty)
        XCTAssertEqual(session.turns.map(\.sourceText), ["Private"])
    }
}

final class HistoryRowInteractionTests: XCTestCase {
    func testSwipeOnlyRevealsAndOppositeSwipeCloses() {
        XCTAssertNil(RowReveal.target(start: nil, distance: 9, velocity: 1000))
        XCTAssertEqual(RowReveal.target(start: nil, distance: 32, velocity: 0), .leading)
        XCTAssertEqual(RowReveal.target(start: nil, distance: -280, velocity: -1100), .trailing)
        XCTAssertNil(RowReveal.target(start: .leading, distance: -140, velocity: -300))
        XCTAssertNil(RowReveal.target(start: .trailing, distance: 130, velocity: 500))
        XCTAssertEqual(RowReveal.target(start: .leading, distance: -6, velocity: -50), .leading)
    }

    func testLanguageSearchIncludesCurrentAndAcceptsOtherNamesAndDiacritics() {
        func found(_ text: String) -> [String] {
            LanguageOption.search(text, current: .zhHans, locale: Locale(identifier: "ko")).map(\.id)
        }
        XCTAssertFalse(found("   ").contains("zh-Hans"))
        XCTAssertEqual(found("  中文 "), ["zh-Hans"])
        XCTAssertEqual(found("zh-Hans"), ["zh-Hans"])
        XCTAssertEqual(found("日语"), ["ja"])
        XCTAssertEqual(found("Japanese"), ["ja"])
        XCTAssertEqual(found("francais"), ["fr"])
        XCTAssertEqual(found("espanol"), ["es"])
        XCTAssertEqual(found("독일어"), ["de"])
    }
}
