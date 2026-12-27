import AppKit

/// What the Mac's dictionary says of a word.
enum Spelling {
    /// Those of `words` (each with a capital) that are names: spelt right only with it.
    @MainActor static func names(among words: Set<String>) -> Set<String> {
        let checker = NSSpellChecker.shared
        let isRight = { (w: String) in checker.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound }
        return words.filter { !isRight($0.lowercased()) && isRight($0) }
    }
}
