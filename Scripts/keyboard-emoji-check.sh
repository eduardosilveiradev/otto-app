#!/bin/bash
# What VoiceOver calls the emoji keyboard's pages: every page has a name, in the order they're shown, and it's the
# name of what's on it. Runs OttoKeyboard/Emoji.swift as a plain Swift script (no simulator).
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
{ cat OttoKeyboard/Emoji.swift
  cat <<'SWIFT'
let pages: [(name: String, has: String)] = [
    ("Smileys and people", "😀"), ("Animals and nature", "🐶"), ("Food and drink", "🍕"), ("Activities", "⚽"),
    ("Travel and places", "🚗"), ("Objects", "💡"), ("Symbols", "💜"), ("Flags", "🇮🇹"),
]
precondition(Emoji.categories.count == pages.count, "a page came or went: name it here too")
for (category, page) in zip(Emoji.categories, pages) {
    precondition(category.name == page.name, "\(category.icon) is called \(category.name), not \(page.name)")
    precondition(category.items.contains(page.has), "\(page.has) isn't under \(category.name)")
}
print("emoji page names ok")
SWIFT
} > "$T"
swift "$T"
