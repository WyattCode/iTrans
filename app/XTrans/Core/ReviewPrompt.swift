import Foundation

/// 请用户给 App 评分的时机：真正用起来之后才问，而且每个版本最多问一次。
/// 累计成功翻译够 `threshold` 句（说明是真在用，不是点开看看），本版本还没问过，才请系统弹出评分框。
/// 弹不弹、弹几次由系统决定（一年最多三次），这里只管「值得问」。
enum ReviewPrompt {
    static let threshold = 6
    private static let countKey = "review.successCount"
    private static let askedKey = "review.askedVersion"

    /// 纯函数：是否该问。便于测试。
    static func shouldAsk(count: Int, askedVersion: String?, currentVersion: String) -> Bool {
        count >= threshold && askedVersion != currentVersion
    }

    /// 记一次成功翻译，返回现在该不该问（该问就同时记下「本版本已问」，避免同一版本里重复触发）。
    static func recordSuccess(defaults: UserDefaults = .standard, version: String = currentVersion) -> Bool {
        let count = defaults.integer(forKey: countKey) + 1
        defaults.set(count, forKey: countKey)
        guard shouldAsk(count: count, askedVersion: defaults.string(forKey: askedKey), currentVersion: version) else { return false }
        defaults.set(version, forKey: askedKey)
        return true
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
