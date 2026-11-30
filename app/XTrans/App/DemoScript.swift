import Foundation

/// 调试 / 截图用的示例对话。默认是中 ↔ 英（单元测试和日常走查用的就是它）；
/// 商店截图用 `-XTransShot <界面语言>` 换成那种语言的一套（只在 Debug 版生效），每种语言的截图里对话也是那种语言。
struct DemoScript {
    /// 同一句话的两种写法：`mine` 是「我」的语言，`theirs` 是对方的语言
    struct Line {
        let mine: String
        let theirs: String
        init(_ mine: String, _ theirs: String) { self.mine = mine; self.theirs = theirs }
    }

    var me: LanguageOption = .zhHans
    var them: LanguageOption = .en

    let hello: Line           // 对方打招呼
    let ask: Line             // 我问路
    let directions: Line      // 对方指路
    let price: Line           // 我问价
    let fare: Line            // 对方报价
    let nextStop: Line        // 只听不说：报站
    let doors: Line           // 只听不说：开门方向
    let longQuestion: Line    // 大字展示
    let allergy: Line
    let cheaper: Line
    let again: Line
    let ticket: Line
    let menuItem: Line
    let menuTitle: String
    /// 只听不说里「正在听」时已经识别出的半句（对方语言）
    let nextStopPartial: String
    let doorsPartial: String
    let farewellPartial: String

    nonisolated(unsafe) static var current = chinese
    /// 正在为商店截图摆内容（只在 Debug 版会置位）
    nonisolated(unsafe) static var isShot = false

    private static func language(_ id: String) -> LanguageOption { LanguageOption.all.first { $0.id == id }! }

    static func script(for interfaceLanguage: String) -> DemoScript {
        switch interfaceLanguage {
        case "zh-Hant": return traditionalChinese
        case "en": return english
        case "ja": return japanese
        case "ko": return korean
        default: return chinese
        }
    }

    static let chinese = DemoScript(
        hello: Line("你好！欢迎来到东京。", "Hello! Welcome to Tokyo."),
        ask: Line("请问最近的地铁站怎么走？", "Excuse me, how do I get to the nearest subway station?"),
        directions: Line("一直往前走，然后在红绿灯左转。", "Go straight and turn left at the traffic light."),
        price: Line("多少钱？", "How much is it?"),
        fare: Line("一次 180 日元。", "It's 180 yen for one ride."),
        nextStop: Line("下一站是涩谷。请注意站台间隙。", "The next stop is Shibuya. Please mind the gap."),
        doors: Line("左侧车门将会打开。", "Doors on the left side will open."),
        longQuestion: Line("请问最近的地铁站怎么走？我想去机场，需要换乘吗？大概要多长时间？",
                           "Excuse me, how do I get to the nearest subway station? I want to go to the airport. Do I need to transfer? How long will it take?"),
        allergy: Line("我对花生过敏", "I'm allergic to peanuts."),
        cheaper: Line("可以便宜一点吗？", "Could you make it a bit cheaper?"),
        again: Line("请再说一遍", "Could you say that again?"),
        ticket: Line("哪里可以买票？", "Where can I buy a ticket?"),
        menuItem: Line("酱油拉面 900 日元", "Soy Sauce Ramen 900 yen"),
        menuTitle: "拉面店菜单",
        nextStopPartial: "The next stop is", doorsPartial: "Doors on the left", farewellPartial: "Thank you for riding")

    static let traditionalChinese = DemoScript(
        hello: Line("你好！歡迎來到東京。", "Hello! Welcome to Tokyo."),
        ask: Line("請問最近的地鐵站怎麼走？", "Excuse me, how do I get to the nearest subway station?"),
        directions: Line("一直往前走，然後在紅綠燈左轉。", "Go straight and turn left at the traffic light."),
        price: Line("多少錢？", "How much is it?"),
        fare: Line("一趟 180 日圓。", "It's 180 yen for one ride."),
        nextStop: Line("下一站是澀谷。請注意月台間隙。", "The next stop is Shibuya. Please mind the gap."),
        doors: Line("左側車門即將開啟。", "Doors on the left side will open."),
        longQuestion: Line("請問最近的地鐵站怎麼走？我想去機場，需要轉車嗎？大概要多久？",
                           "Excuse me, how do I get to the nearest subway station? I want to go to the airport. Do I need to transfer? How long will it take?"),
        allergy: Line("我對花生過敏", "I'm allergic to peanuts."),
        cheaper: Line("可以便宜一點嗎？", "Could you make it a bit cheaper?"),
        again: Line("請再說一次", "Could you say that again?"),
        ticket: Line("哪裡可以買票？", "Where can I buy a ticket?"),
        menuItem: Line("醬油拉麵 900 日圓", "Soy Sauce Ramen 900 yen"),
        menuTitle: "拉麵店菜單",
        nextStopPartial: "The next stop is", doorsPartial: "Doors on the left", farewellPartial: "Thank you for riding")

    static let english = DemoScript(
        me: .en, them: language("ja"),
        hello: Line("Hello! Welcome to Tokyo.", "こんにちは！東京へようこそ。"),
        ask: Line("Where is the subway station?", "地下鉄の駅はどこですか？"),
        directions: Line("Go straight and turn left at the traffic light.", "まっすぐ進んで、信号を左に曲がってください。"),
        price: Line("How much is it?", "いくらですか？"),
        fare: Line("It's 180 yen for one ride.", "1回180円です。"),
        nextStop: Line("The next stop is Shibuya. Please mind the gap.", "次は渋谷です。足元にご注意ください。"),
        doors: Line("The doors on the left side will open.", "左側のドアが開きます。"),
        longQuestion: Line("Excuse me, how do I get to the nearest subway station? I want to go to the airport. Do I need to transfer? How long will it take?",
                           "すみません、最寄りの地下鉄の駅はどう行けばいいですか？空港へ行きたいのですが、乗り換えは必要ですか？どのくらいかかりますか？"),
        allergy: Line("I'm allergic to peanuts.", "ピーナッツアレルギーがあります。"),
        cheaper: Line("Could you make it a bit cheaper?", "もう少し安くなりますか？"),
        again: Line("Could you say that again?", "もう一度言っていただけますか？"),
        ticket: Line("Where can I buy a ticket?", "切符はどこで買えますか？"),
        menuItem: Line("Soy sauce ramen, 900 yen", "醤油ラーメン 900円"),
        menuTitle: "Ramen shop menu",
        nextStopPartial: "次は渋谷", doorsPartial: "左側のドア", farewellPartial: "ご乗車ありがとう")

    static let japanese = DemoScript(
        me: language("ja"), them: .en,
        hello: Line("こんにちは！東京へようこそ。", "Hello! Welcome to Tokyo."),
        ask: Line("地下鉄の駅はどこですか？", "Where is the subway station?"),
        directions: Line("まっすぐ進んで、信号を左に曲がってください。", "Go straight and turn left at the traffic light."),
        price: Line("いくらですか？", "How much is it?"),
        fare: Line("1回180円です。", "It's 180 yen for one ride."),
        nextStop: Line("次は渋谷です。足元にご注意ください。", "The next stop is Shibuya. Please mind the gap."),
        doors: Line("左側のドアが開きます。", "Doors on the left side will open."),
        longQuestion: Line("すみません、最寄りの地下鉄の駅はどう行けばいいですか？空港へ行きたいのですが、乗り換えは必要ですか？どのくらいかかりますか？",
                           "Excuse me, how do I get to the nearest subway station? I want to go to the airport. Do I need to transfer? How long will it take?"),
        allergy: Line("ピーナッツアレルギーがあります。", "I'm allergic to peanuts."),
        cheaper: Line("もう少し安くなりますか？", "Could you make it a bit cheaper?"),
        again: Line("もう一度言っていただけますか？", "Could you say that again?"),
        ticket: Line("切符はどこで買えますか？", "Where can I buy a ticket?"),
        menuItem: Line("醤油ラーメン 900円", "Soy Sauce Ramen 900 yen"),
        menuTitle: "ラーメン店のメニュー",
        nextStopPartial: "The next stop is", doorsPartial: "Doors on the left", farewellPartial: "Thank you for riding")

    static let korean = DemoScript(
        me: language("ko"), them: .en,
        hello: Line("안녕하세요! 도쿄에 오신 것을 환영합니다.", "Hello! Welcome to Tokyo."),
        ask: Line("실례합니다, 가장 가까운 지하철역은 어떻게 가나요?", "Excuse me, how do I get to the nearest subway station?"),
        directions: Line("직진한 다음 신호등에서 왼쪽으로 가세요.", "Go straight and turn left at the traffic light."),
        price: Line("얼마예요?", "How much is it?"),
        fare: Line("한 번 타는 데 180엔이에요.", "It's 180 yen for one ride."),
        nextStop: Line("다음 역은 시부야입니다. 발 빠짐에 주의하세요.", "The next stop is Shibuya. Please mind the gap."),
        doors: Line("왼쪽 문이 열립니다.", "Doors on the left side will open."),
        longQuestion: Line("실례합니다, 가장 가까운 지하철역은 어떻게 가나요? 공항에 가려는데 갈아타야 하나요? 얼마나 걸리나요?",
                           "Excuse me, how do I get to the nearest subway station? I want to go to the airport. Do I need to transfer? How long will it take?"),
        allergy: Line("땅콩 알레르기가 있어요.", "I'm allergic to peanuts."),
        cheaper: Line("조금 깎아 주실 수 있나요?", "Could you make it a bit cheaper?"),
        again: Line("다시 한번 말씀해 주시겠어요?", "Could you say that again?"),
        ticket: Line("표는 어디에서 살 수 있나요?", "Where can I buy a ticket?"),
        menuItem: Line("쇼유 라멘 900엔", "Soy Sauce Ramen 900 yen"),
        menuTitle: "라멘 가게 메뉴",
        nextStopPartial: "The next stop is", doorsPartial: "Doors on the left", farewellPartial: "Thank you for riding")
}
