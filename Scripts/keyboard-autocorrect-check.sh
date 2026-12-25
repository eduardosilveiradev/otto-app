#!/bin/bash
# The keyboard's autocorrect and next-letter lean (OttoKeyboard/Lexicon.swift) on the real EN and IT word lists:
# "teh" becomes "the", "ciao" stays "ciao", an apostrophe they typed stays ("don't", "l'amico", "po'"), Italian's "i" isn't
# English's "I", an Italian elision ("l'a") still leans, and a swiped word joins it.
# Runs as a plain Swift script on the Mac (no simulator): UIKit's UITextChecker is stood in for by AppKit's NSSpellChecker,
# so only the spell-checker fallback can differ from the phone; the word-list paths are the shipped code.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
cp OttoKeyboard/words-*.txt "$T/"
{ echo 'import AppKit'; echo 'import NaturalLanguage'
  cat <<'SWIFT'
final class UITextChecker {
    func rangeOfMisspelledWord(in s: String, range: NSRange, startingAt: Int, wrap: Bool, language: String) -> NSRange {
        NSSpellChecker.shared.checkSpelling(of: s, startingAt: startingAt, language: language, wrap: wrap, inSpellDocumentWithTag: 0, wordCount: nil)
    }
    func guesses(forWordRange range: NSRange, in s: String, language: String) -> [String]? {
        NSSpellChecker.shared.guesses(forWordRange: range, in: s, language: language, inSpellDocumentWithTag: 0)
    }
}
SWIFT
  awk '/^enum Lang/,/^}/' OttoKeyboard/Style.swift
  grep -v '^import' OttoKeyboard/Layout.swift
  grep -v '^import' OttoKeyboard/Lexicon.swift
  cat <<SWIFT
let bundle = Bundle(path: "$T")!
SWIFT
  cat <<'SWIFT'
func expect(_ got: String?, _ want: String?, _ why: String) { precondition(got == want, "\(why): got \(got ?? "nil"), want \(want ?? "nil")") }
let en = Lexicon(langs: [.en], bundle: bundle), both = Lexicon(langs: [.en, .it], bundle: bundle), it = Lexicon(langs: [.it], bundle: bundle)
precondition(!en.byWord.isEmpty && !it.byWord.isEmpty, "the word lists load")
for lex in [en, both] {
    expect(lex.correction(for: "teh"), "the", "teh → the (\(lex.langs))")
    expect(lex.correction(for: "the"), nil, "the stays (\(lex.langs))")
}
expect(both.correction(for: "ciao"), nil, "ciao stays, English and Italian")
expect(it.correction(for: "ciao"), nil, "ciao stays, Italian")
expect(both.correction(for: "qunado"), "quando", "qunado → quando")
expect(both.correction(for: "grazei"), "grazie", "grazei → grazie")
// The lists have no word with an apostrophe in it, so a word typed with one is left as it is.
for w in ["don't", "I'm", "we're", "she'll", "parents'", "'hello"] { expect(en.correction(for: w), nil, "\(w) stays, English") }
for lex in [it, both] {
    for w in ["l'amico", "c'è", "po'", "l'ho", "com'è", "E'", "dell'anno"] { expect(lex.correction(for: w), nil, "\(w) stays (\(lex.langs))") }
}
// A lone "i": English's "I", unless the word before it is Italian.
expect(en.correction(for: "i", before: "and i"), "I", "and i → I, English")
expect(both.correction(for: "i", before: "i"), "I", "i alone → I")
expect(both.correction(for: "i", before: "when can i"), "I", "when can i → I")
expect(both.correction(for: "i", before: "vedo i"), nil, "vedo i stays, English and Italian")
expect(both.correction(for: "i", before: "dove sono i"), nil, "dove sono i stays, English and Italian")
for t in ["con i", "per i", "sono i", "tutti i", "e i"] { expect(both.correction(for: "i", before: t), nil, "\(t) stays, English and Italian") }
for t in ["and i", "do i", "so i", "if i", "that i"] { expect(both.correction(for: "i", before: t), "I", "\(t) → I, English and Italian") }
expect(it.correction(for: "i", before: "vedo i"), nil, "vedo i stays, Italian")
// Where a swiped word needs no space before it.
for t in ["", "ciao ", "(", "vedo l'", "un'", "c'", "@", "#", "'"] { precondition(both.joins(t), "a swiped word joins \"\(t)\"") }
for t in ["ciao", "un po'", "ok.", "3"] { precondition(!both.joins(t), "a swiped word keeps its space after \"\(t)\"") }
precondition(!en.joins("parents'"), "no elisions in English")
// The lean follows the word being typed, in Italian too.
func top(_ l: Lexicon, _ p: String) -> Character? { l.nextLetters(after: p).max { $0.value < $1.value }?.key }
expect(top(it, "q").map(String.init), "u", "q → u")
expect(top(it, "perch").map(String.init), "e", "perch → e (perché)")
precondition(!both.nextLetters(after: "l'a").isEmpty, "l'a leans like a: Italian elision")
precondition(!both.nextLetters(after: "dell'i").isEmpty, "dell'i leans like i")
print("keyboard autocorrect ok")
SWIFT
} > "$T/check.swift"
swift "$T/check.swift"
