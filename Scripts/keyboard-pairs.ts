/**
 * Builds OttoKeyboard/pairs-<lang>.txt, the swipe decoder's next-word table: which word follows which, from
 * sentences by Tatoeba's contributors (tatoeba.org, CC BY 2.0 FR). Only pairs of words the keyboard's own list has are kept.
 * Each line is `first second p`, p = P(second | first) in ten-thousandths.
 *
 *   curl -O https://downloads.tatoeba.org/exports/per_language/ita/ita_sentences.tsv.bz2
 *   bzcat ita_sentences.tsv.bz2 | bun Scripts/keyboard-pairs.ts it > OttoKeyboard/pairs-it.txt
 */
import { readFileSync } from 'fs'

const lang = process.argv[2]
const fold = (w: string) => w.toLowerCase().replaceAll("'", '')
const known = new Set(readFileSync(`${import.meta.dir}/../OttoKeyboard/words-${lang}.txt`, 'utf8').split('\n').map(fold))
// Tatoeba's stock characters: in its sentences they follow every verb, in a message they don't.
for (const w of ['tom', 'mary', 'john']) known.delete(w)

/** The same rule as Lexicon.word(before:): the folded word when the list has it, else the part after an elision. */
function word(tok: string): string | null {
  const t = tok.replace(/^'+|'+$/g, '')
  if (known.has(fold(t))) return fold(t)
  const tail = t.slice(t.lastIndexOf("'") + 1)
  return t.includes("'") && known.has(fold(tail)) ? fold(tail) : null
}

const pairs = new Map<string, number>(), firsts = new Map<string, number>()
let rest = ''
for await (const chunk of Bun.stdin.stream().pipeThrough(new TextDecoderStream())) {
  const lines = (rest + chunk).split('\n')
  rest = lines.pop()!
  for (const line of lines) {
    // A sentence end breaks the chain; commas don't.
    for (const part of (line.split('\t')[2] ?? '').split(/[.!?;:]+/)) {
      let prev: string | null = null
      for (const tok of part.toLowerCase().split(/[^\p{L}']+/u)) {
        if (!tok) continue
        const w = word(tok)
        if (prev && w) {
          pairs.set(`${prev} ${w}`, (pairs.get(`${prev} ${w}`) ?? 0) + 1)
          firsts.set(prev, (firsts.get(prev) ?? 0) + 1)
        }
        prev = w
      }
    }
  }
}
// The commonest pairs, seen at least 5 times. Not by share: "come stai" is 0.3% of what follows "come".
const out = [...pairs].map(([k, n]) => [k, n, n / firsts.get(k.split(' ')[0])!] as const)
  .filter(([, n]) => n >= 5)
  .sort((a, b) => b[1] - a[1])
  .slice(0, 40_000)
console.log(out.map(([k, , p]) => `${k} ${Math.round(p * 10_000)}`).join('\n'))
