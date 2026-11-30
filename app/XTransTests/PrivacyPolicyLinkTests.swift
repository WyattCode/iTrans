import XCTest
@testable import XTrans

final class PrivacyPolicyLinkTests: XCTestCase {
    func testOnlyHTTPSAddressIsShown() {
        XCTAssertEqual(SettingsView.privacyPolicyURL(from: "https://example.com/privacy")?.absoluteString, "https://example.com/privacy")
        for raw in [nil, "", "   ", "http://example.com/privacy", "example.com/privacy", "https:", "$(PRIVACY_POLICY_URL)"] {
            XCTAssertNil(SettingsView.privacyPolicyURL(from: raw), raw ?? "nil")
        }
    }
}
