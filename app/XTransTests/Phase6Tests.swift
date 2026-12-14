import XCTest
@testable import XTrans

final class AdaptiveLayoutTests: XCTestCase {
    private func layout(_ w: CGFloat, _ h: CGFloat) -> LayoutClass { LayoutClass.forSize(CGSize(width: w, height: h)) }

    func testPhonesAreCompactInBothOrientations() {
        // 直板 iPhone：iPhone 17（402×874）、最大的 Pro Max 约 440×956；横过来很宽但很矮
        XCTAssertEqual(layout(320, 568), .compact)
        XCTAssertEqual(layout(402, 874), .compact)
        XCTAssertEqual(layout(440, 956), .compact)
        XCTAssertEqual(layout(874, 402), .compact, "横屏直板 iPhone 太矮，放不下工具面板")
        XCTAssertEqual(layout(956, 440), .compact)
    }

    func testDuoOuterDisplayIsCompact() {
        // Xcode 的 iPhone Duo 外屏：1398×2034px @3x = 466×678pt（横过来 678×466 也一样矮）
        XCTAssertEqual(layout(466, 678), .compact)
        XCTAssertEqual(layout(678, 466), .compact)
    }

    func testDuoInnerDisplayIsWideInBothOrientations() {
        // iPhone Duo 内屏：2007×2853px @3x = 669×951pt；展开后默认是横向 951×669
        XCTAssertEqual(layout(669, 951), .wide)
        XCTAssertEqual(layout(951, 669), .wide)
    }

    func testTabletsAreWide() {
        XCTAssertEqual(layout(744, 1133), .wide)   // iPad mini 竖屏
        XCTAssertEqual(layout(1133, 744), .wide)
        XCTAssertEqual(layout(1024, 1366), .wide)
    }

    func testThresholdsAreInclusive() {
        XCTAssertEqual(layout(LayoutClass.wideMinWidth - 0.5, 900), .compact)
        XCTAssertEqual(layout(LayoutClass.wideMinWidth, 900), .wide)
        XCTAssertEqual(layout(900, LayoutClass.wideMinHeight - 0.5), .compact)
        XCTAssertEqual(layout(900, LayoutClass.wideMinHeight), .wide)
    }

    func testToolCardsAreTwoColumnsAtNormalSizes() {
        for size in [CGSize(width: 359, height: 274), CGSize(width: 404, height: 390),
                     CGSize(width: 300, height: 286), CGSize(width: 540, height: 600)] {
            let layout = AddPanelLayout(size: size, type: .large, short: false)
            XCTAssertEqual(layout.columns, 2)
            XCTAssertGreaterThanOrEqual((size.width - 2 * layout.inset - layout.spacing) / 2, 120)
            XCTAssertGreaterThanOrEqual(layout.cardHeight, 44)
        }
    }

    func testToolCardsReflowForNarrowAndAccessibility() {
        let size = CGSize(width: 393, height: 360)
        XCTAssertEqual(AddPanelLayout(size: size, type: .xxxLarge, short: false).columns, 2)
        XCTAssertEqual(AddPanelLayout(size: size, type: .accessibility1, short: false).columns, 1)
        XCTAssertEqual(AddPanelLayout(size: size, type: .accessibility5, short: false).columns, 1)
        XCTAssertEqual(AddPanelLayout(size: CGSize(width: 240, height: 500), type: .large, short: false).columns, 1)
    }

    func testToolCardsTurnSidewaysOnShortScreens() {
        let size = CGSize(width: 450, height: 332)
        let short = AddPanelLayout(size: size, type: .large, short: true)
        let tall = AddPanelLayout(size: size, type: .large, short: false)
        XCTAssertTrue(short.horizontal)
        XCTAssertFalse(tall.horizontal)
        XCTAssertLessThan(short.cardHeight, tall.cardHeight)
    }

    func testPhraseCellsFillTheSameColumnsAsTheCards() {
        XCTAssertEqual(QuickPhrases.rows(count: 4, columns: 2), [0..<2, 2..<4])
        XCTAssertEqual(QuickPhrases.rows(count: 5, columns: 2), [0..<2, 2..<4, 4..<5])
        XCTAssertEqual(QuickPhrases.rows(count: 2, columns: 1), [0..<1, 1..<2])
        XCTAssertEqual(QuickPhrases.rows(count: 0, columns: 2), [])
    }

    func testConversationFractionIsReasonable() {
        XCTAssertGreaterThan(LayoutClass.conversationFraction, 0.4)
        XCTAssertLessThan(LayoutClass.conversationFraction, 0.65)
    }
}
