import Foundation

/// Sorts games by what their titles and file names say. The app can't look inside a game, so a flag
/// means "check this one", and a game with an innocent name can be missed.
enum Flags {
    enum Kind: String, CaseIterable, Sendable {
        case adult = "Check: adult content"
        case violent = "Check: strong violence"
    }

    private static func pattern(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .caseInsensitive) }

    private static let adult = pattern(
        "strip ?(fighter|mahjong|poker|jong)|脱衣|色情|18禁|hentai|porn|erotic|topless|\\bnude|\\bnaked|\\badult\\b|\\bsex\\b|\\bsexy|\\bboobs\\b|" +
        "gals ?panic|bachelor ?party|custer'?s? ?revenge|burning desire|jungle fever|beat '?em (and|&) eat|knight on the town|philly flasher|" +
        "cathouse|\\bgigolo|bubble bath babes|peek ?a ?boo ?poker|\\bhot slots\\b|\\bplayboy|penthouse|leisure suit|suchie|mahjong gakuen|" +
        "super real mahjong|idol graphics|\\bav (kyuu|mahjong)|honey peach")
    private static let violent = pattern(
        "mortal ?kombat|真人快打|splatter ?house|^doom\\b|doom troopers|duke ?nukem|resident evil|grand theft auto|\\bgta\\b|carmageddon|" +
        "max payne|\\bmanhunt\\b|wolfenstein|^chiller\\b|\\bnarc\\b|primal rage|killer instinct|time ?killers|thrill kill|silent hill|dino crisis|night trap")

    private static let translated = pattern("pt-br|t-br|[\\(\\[]br[\\)\\]]|chinese|汉化|中文")
    private static let scripts = pattern("[\\u3040-\\u30ff\\u3400-\\u9fff\\uac00-\\ud7af]")
    private static let english: Set<String> = ["usa", "u", "ue", "ju", "europe", "e", "world", "en", "uk", "australia", "american", "美版"]
    private static let foreign: Set<String> = ["japan", "j", "china", "korea", "taiwan", "hong", "france", "germany", "spain", "italy", "brazil", "日版"]
    private static let tags = pattern("[\\(\\[（]([^\\)\\]）]{1,40})[\\)\\]）]")

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func file(_ g: Game) -> String { ((g.path as NSString).lastPathComponent as NSString).deletingPathExtension }

    static func key(_ g: Game) -> String { (g.path as NSString).lastPathComponent.lowercased() }

    private struct Result { let kind: Kind?; let foreign: Bool }
    private static let lock = NSLock()
    private static var known: [String: Result] = [:]

    private static func result(_ g: Game) -> Result {
        let id = g.name + "\n" + g.path
        lock.lock(); defer { lock.unlock() }
        if let r = known[id] { return r }
        let words = [g.name, file(g)].map { $0.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ") }
        let kind: Kind? = words.contains { has(adult, $0) } ? .adult : words.contains { has(violent, $0) } ? .violent : nil
        let r = Result(kind: kind, foreign: isForeign(g.name, file(g)))
        known[id] = r
        return r
    }

    private static func isForeign(_ name: String, _ file: String) -> Bool {
        if has(translated, name) || has(translated, file) || has(scripts, name) { return true }
        var found: Set<String> = []
        for s in [name, file] {
            for m in tags.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let range = Range(m.range(at: 1), in: s) else { continue }
                found.formUnion(s[range].lowercased().split { !$0.isLetter }.map(String.init))
            }
        }
        return found.isDisjoint(with: english) && !found.isDisjoint(with: foreign)
    }

    /// Nil when nothing in the name suggests it, or you've said this one is fine.
    static func kind(_ g: Game, fine: Set<String>) -> Kind? {
        guard let kind = result(g).kind, !fine.contains(key(g)) else { return nil }
        return kind
    }

    static func nonEnglish(_ g: Game) -> Bool { result(g).foreign }
}
