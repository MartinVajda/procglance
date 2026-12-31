import Foundation

/// Compares every translation with the English template: same texts, same number of %@.
func translationSelfTest() {
    func texts(_ language: String) -> [String: String] {
        Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language)
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
    }
    func values(_ s: String) -> [String] {
        let r = try! NSRegularExpression(pattern: "%([0-9]\\$)?@")
        let found = r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }
        // "%2$@ %1$@" uses the same values as "%@ %@".
        return found.enumerated().map { $1 == "%@" ? "%\($0 + 1)$@" : $1 }.sorted()
    }
    let english = texts("en")
    print(english.isEmpty ? "FAIL  English template is missing" : "OK    English template has \(english.count) texts")
    for l in Bundle.main.localizations.sorted() where l != "en" && l != "Base" {
        let t = texts(l)
        let missing = english.keys.filter { t[$0]?.isEmpty != false }.sorted()
        let unknown = t.keys.filter { english[$0] == nil }.sorted()
        let wrong = t.keys.filter { english[$0] != nil && values($0) != values(t[$0]!) }.sorted()
        print((missing + unknown + wrong).isEmpty ? "OK    translation \(l)" : "FAIL  translation \(l)")
        for k in missing { print("        missing: \(k)") }
        for k in unknown { print("        not in the template: \(k)") }
        for k in wrong { print("        different %@: \(k)") }
    }
}
