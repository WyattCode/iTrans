import XCTest
@testable import XTrans

final class ReviewPromptTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "ReviewPromptTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testDoesNotAskBeforeThreshold() {
        XCTAssertFalse(ReviewPrompt.shouldAsk(count: ReviewPrompt.threshold - 1, askedVersion: nil, currentVersion: "1.0.1"))
        XCTAssertTrue(ReviewPrompt.shouldAsk(count: ReviewPrompt.threshold, askedVersion: nil, currentVersion: "1.0.1"))
    }

    func testAsksOncePerVersion() {
        let d = freshDefaults()
        var asked = 0
        for _ in 0..<(ReviewPrompt.threshold + 10) where ReviewPrompt.recordSuccess(defaults: d, version: "1.0.1") { asked += 1 }
        XCTAssertEqual(asked, 1)
        // 新版本里再问一次
        XCTAssertTrue(ReviewPrompt.recordSuccess(defaults: d, version: "1.0.2"))
        XCTAssertFalse(ReviewPrompt.recordSuccess(defaults: d, version: "1.0.2"))
    }

    func testFirstTranslationsDoNotAsk() {
        let d = freshDefaults()
        for _ in 0..<(ReviewPrompt.threshold - 1) {
            XCTAssertFalse(ReviewPrompt.recordSuccess(defaults: d, version: "1.0.1"))
        }
    }
}
