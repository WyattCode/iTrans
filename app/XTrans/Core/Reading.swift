import Foundation

/// 译文下面的读音行（文本翻译页）：中文给拼音，日文给罗马字，韩文给罗马字转写。其他语言本来就是拉丁 / 西里尔字母，不加。
/// 都用系统自带的转写，不联网。中文和日文**按词**读（「地铁」读 dì tiě 不是 de tiě、「多长」读 duō cháng 不是 duō zhǎng）；
/// 系统的词库偶尔也会错——所以它只是一行小字辅助，不参与朗读。
enum Reading {
    /// 太长的句子不给读音：一整段拼音没人读，还把译文挤走
    static let maxLength = 80

    /// 同一句反复问（页面每次重画都会问一遍，滚动时每帧一次）不重新切词转写
    private static let cache: NSCache<NSString, NSString> = { let c = NSCache<NSString, NSString>(); c.countLimit = 64; return c }()

    static func line(for text: String, languageID: String?) -> String? {
        guard let languageID, languageID.hasPrefix("zh") || languageID == "ja" || languageID == "ko" else { return nil }
        // 不为长段落生成缓存键，也不把整篇内容留在缓存里。
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.prefix(maxLength + 1).count <= maxLength else { return nil }
        let key = "\(languageID)\u{1}\(trimmed)" as NSString
        if let hit = cache.object(forKey: key) { return hit.length == 0 ? nil : hit as String }
        let result = compute(trimmed, languageID: languageID)
        cache.setObject((result ?? "") as NSString, forKey: key)
        return result
    }

    private static func compute(_ trimmed: String, languageID: String) -> String? {
        let raw: String?
        if languageID.hasPrefix("zh") {
            raw = mandarin(trimmed)
        } else if languageID == "ja" {
            raw = words(trimmed, locale: "ja") { _, latin in latin }
        } else if languageID == "ko" {
            raw = trimmed.applyingTransform(.toLatin, reverse: false)
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        let tidy = tidied(raw)
        // 没转出东西（原文本来就是拉丁字母、或只有标点 / 数字）：不显示一行和译文一样的字
        guard !tidy.isEmpty, tidy.lowercased() != trimmed.lowercased(), tidy.contains(where: \.isLetter) else { return nil }
        return tidy
    }

    /// 中文：按词取读音（多音字靠词来定），再拆回一个字一个音节、空格隔开。
    /// 繁体先换成简体再切词——系统的简体词库全，繁体直接切会一个字一个字切，又回到按单字猜。
    private static func mandarin(_ text: String) -> String? {
        let simplified = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        // 换简体后字数变了（极少见）就不换：下面按字对音节，字数必须对得上
        let source = simplified.count == text.count ? simplified : text
        return words(source, locale: "zh-Hans") { word, latin in
            // 系统把 ü 写成「v + 声调」（nv̌），拼音里没有 v，换回 ü
            let pinyin = latin.replacingOccurrences(of: "v", with: "ü", options: .literal).precomposedStringWithCanonicalMapping
            return syllables(of: pinyin, for: word)?.joined(separator: " ") ?? pinyin
        } ?? text.applyingTransform(.mandarinToLatin, reverse: false)
    }

    /// 按词切开，每个词取系统给的拉丁转写；切不出读音的（标点、数字、拉丁字母、空格）原样留着、不另加空格
    private static func words(_ text: String, locale: String, render: (_ word: String, _ latin: String) -> String) -> String? {
        let cf = text as CFString
        let length = CFStringGetLength(cf)
        guard let tokenizer = CFStringTokenizerCreate(nil, cf, CFRangeMake(0, length), kCFStringTokenizerUnitWordBoundary,
                                                      Locale(identifier: locale) as CFLocale) else { return nil }
        var out = ""
        var found = false
        var cursor = 0
        func raw(_ from: Int, _ to: Int) -> String {
            to > from ? (CFStringCreateWithSubstring(nil, cf, CFRangeMake(from, to - from)) as String? ?? "") : ""
        }
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            out += raw(cursor, range.location)          // 两个词之间被跳过的字符
            cursor = range.location + range.length
            let original = raw(range.location, cursor)
            // 只有带字的词才算读音；标点系统也会给「转写」（？→ ?），那不是词，原样留着交给 tidied 处理
            if original.contains(where: \.isLetter),
               let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
               !latin.isEmpty, latin != original {
                out += " " + render(original, latin) + " "
                found = true
            } else {
                out += original
            }
        }
        out += raw(cursor, length)
        return found ? out : nil
    }

    /// 把一个词的连写拼音（「dìtiězhàn」）按字拆成音节（「dì」「tiě」「zhàn」）。
    /// 办法：每个字先查它单字的默认读音，能对上就按那个长度切；对不上的（多音字在这个词里换了读法）只要长得像一个音节就行。
    /// 所有切法里取「和默认读音对上最多」的那一种；并列第一就是拆不准，返回 nil，调用方整词连写显示。
    private static func syllables(of latin: String, for word: String) -> [String]? {
        let chars = Array(word)
        guard chars.count > 1 else { return [latin] }
        let letters = Array(latin)
        let plain = letters.map { toneless(String($0)) }
        guard plain.allSatisfy({ $0.count == 1 }) else { return nil }
        let defaults = chars.map { toneless(String($0).applyingTransform(.mandarinToLatin, reverse: false) ?? "") }
        var best: [Int]?
        var bestScore = -1
        var tied = false
        var steps = 0
        func walk(_ index: Int, _ offset: Int, _ cuts: [Int], _ score: Int) {
            steps += 1
            guard steps < 5000 else { return }
            if index == chars.count {
                guard offset == letters.count else { return }
                if score > bestScore { best = cuts; bestScore = score; tied = false }
                else if score == bestScore, cuts != best ?? [] { tied = true }
                return
            }
            let remaining = chars.count - index - 1
            let expected = defaults[index]
            for size in 1...6 where offset + size <= letters.count - remaining {
                let piece = plain[offset..<offset + size].joined()
                if piece == expected { walk(index + 1, offset + size, cuts + [size], score + 1) }
                else if looksLikeSyllable(piece) { walk(index + 1, offset + size, cuts + [size], score) }
            }
        }
        walk(0, 0, [], 0)
        guard let cuts = best, !tied, steps < 5000 else { return nil }
        var parts: [String] = []
        var offset = 0
        for size in cuts {
            parts.append(String(letters[offset..<offset + size]))
            offset += size
        }
        return parts
    }

    /// 去掉声调后像不像一个拼音音节：可有可无的声母 + 一串元音 + 可有可无的 n / ng / r
    private static func looksLikeSyllable(_ plain: String) -> Bool {
        var rest = Substring(plain)
        for initial in ["zh", "ch", "sh", "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "j", "q", "x", "r", "z", "c", "s", "y", "w"]
        where rest.hasPrefix(initial) {
            rest = rest.dropFirst(initial.count)
            break
        }
        let vowels = rest.prefix { "aeiou".contains($0) }
        guard !vowels.isEmpty else { return false }
        return ["", "n", "ng", "r"].contains(String(rest.dropFirst(vowels.count)))
    }

    private static func toneless(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en")).lowercased()
    }

    /// 全角标点换成半角、标点和括号 / 引号贴着字、每句首字母大写
    private static func tidied(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "　", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        // 先趁还分得清左右，把括号 / 引号贴到字上
        for open in ["（", "(", "“", "「", "『", "《", "[", "【"] { s = s.replacingOccurrences(of: open + " ", with: open) }
        for close in ["）", ")", "”", "」", "』", "》", "]", "】"] { s = s.replacingOccurrences(of: " " + close, with: close) }
        for (full, half) in [("，", ","), ("。", "."), ("？", "?"), ("！", "!"), ("、", ","), ("：", ":"), ("；", ";"),
                             ("（", "("), ("）", ")"), ("《", "\""), ("》", "\""),
                             ("｡", "."), ("､", ","), ("･", " "),          // 日文转写后系统给的是半角的「｡､･」
                             ("「", "\""), ("」", "\""), ("『", "\""), ("』", "\""), ("“", "\""), ("”", "\"")] {
            s = s.replacingOccurrences(of: full, with: half)
        }
        for mark in [",", ".", "?", "!", ":", ";"] {
            s = s.replacingOccurrences(of: " " + mark, with: mark)
        }
        // 标点后面补一个空格（「zǒu?wǒ」→「zǒu? wǒ」）；数字里的不补（3.5、10:30）
        var spaced = ""
        let scalars = Array(s)
        for (index, character) in scalars.enumerated() {
            spaced.append(character)
            guard ",.?!:;".contains(character), index + 1 < scalars.count else { continue }
            let next = scalars[index + 1]
            let opensQuote = (next == "\"" || next == "(") && index + 2 < scalars.count && scalars[index + 2].isLetter
            if next.isLetter || opensQuote { spaced.append(" ") }
        }
        s = spaced
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // 每句开头大写
        var result = ""
        var startOfSentence = true
        for character in s {
            if startOfSentence, character.isLetter {
                result += String(character).uppercased()
                startOfSentence = false
            } else {
                result.append(character)
                if ".?!".contains(character) { startOfSentence = true }
                else if character.isLetter || character.isNumber { startOfSentence = false }
            }
        }
        return result
    }
}
