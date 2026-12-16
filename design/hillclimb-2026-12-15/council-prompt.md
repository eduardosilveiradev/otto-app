# Review: the look of Otto's iPhone app

Score the visual quality of Otto's iPhone app out of 10 and list the concrete fixes that would raise the score. This is a read-only review. Change nothing, don't build or run the app, and don't boot a simulator: the screenshots are the running app. Don't ask questions; where something is unclear, say what you assumed.

## What Otto is

Otto is a personal assistant that runs on its owner's own Mac. The iPhone app is how the owner reaches it: one Messages-style conversation with Otto, a drawer with the other conversations, and a contact card behind the header with what Otto knows and the settings. It is written in SwiftUI for iOS 26 and later.

## What to review

Everything is in one folder: `~/.otto/build/j305e04-review/`

- `screens/`: screenshots of the app's main screens, taken in the iOS simulator (iPhone 17 Pro) with sample data, each in the dark and the light appearance. `screens/index.md` names each one and says what it shows.
- `source/`: the app's source as it is now. Read it for the exact values behind what you see (sizes, weights, colours, paddings, radii, materials) and for what a still picture can't show: Dynamic Type, Increase Contrast, and the parts of a screen that are below the fold.

Review only what is in that folder. Don't read anything outside it: no git history, no pull requests, no other folders on this machine. Don't browse the web.

## What is being judged

Only the look, on the layout the app already has:

1. **Type**: sizes, weights, line height, tracking, hierarchy, numbers, wrapping, truncation.
2. **Colour**: roles, contrast, the dark and the light appearance each judged in its own right.
3. **Spacing**: rhythm, grouping, alignment, margins, optical balance.
4. **Surfaces**: bubbles, cards, sheets, the composer, the header, the drawer: shape, fill, material, edges, depth, how each sits on what is behind it.
5. **Detail**: icons and glyphs, hairlines, corner radii, tails, receipts and timestamps, badges and dots, and how each screen holds up with real content in it (long and wrapped text, the draft card, the composer with text).

The reference is Apple's own Messages app and the iOS 26 design language as you know them, and beyond that the standard of a carefully designed native app.

Not being judged: motion, features, behaviour, reliability, copy that is correct but that you would have worded differently, anything about the server, and screens that have no screenshot here.

## Fixed constraints

The owner has decided these. Don't propose a fix that breaks one. If you think one of them costs points, say so under "What blocks 10", not in the fixes.

- The app is a faithful iMessage-style single conversation. No tab bar, no dashboard, no cards added to the layout.
- No screen, section or control is moved, added, removed or restructured, and navigation stays as it is. Fixes refine what is there: type, colour, spacing, shape, surface and detail.
- Buttons that commit are iOS system blue, never orange. Tangerine only marks Otto and things that need the owner.
- The owner's own bubbles are slate, not blue: blue is kept for actions.
- No glows, no gradients, no emoji used as icons.
- Otto's face (the orange 3D mascot) is approved as it is.

## How to score

1. Read `screens/index.md`, then look at every screenshot at full resolution, dark and light.
2. Read the source for the screens you saw, for the exact values.
3. Score each screen in each appearance from 1 to 10, and each of the five axes from 1 to 10.
4. Give one overall score from 1 to 10. It is your judgement of the whole, not an average.

Score to one decimal, and be exact: 8.4 and 8.6 are different verdicts. Work by deduction from 10. As a guide, take off about 0.1 for a flaw only a careful designer would find at full resolution, about 0.3 for one a regular user would notice, and 0.5 or more for one that makes a screen look unfinished or breaks the feeling of a native Messages thread. Every tenth you take off, overall or on a screen or an axis, has to come with a fix in your list, or with a plain statement under "What blocks 10" of why it can't be fixed within the constraints.

What 10 means: every screen here would pass as Apple's own work next to Messages, in both appearances, Otto's own elements (its cards, sheets, drawer and face) are drawn with the same care, and you have no fix left that a person using the app would notice. Don't hold a point back on principle, and don't give one out of politeness.

## What to send back

Use exactly this shape:

```
OVERALL: <n.n>/10

## Screens
| Screen | Dark | Light |
(one row per screen, in the order of screens/index.md)

## Axes
| Axis | Score |
(five rows: Type, Colour, Spacing, Surfaces, Detail)

## Fixes
(Numbered, most valuable first, the 12 most valuable in full. For each one: the screenshot and the source file and line it is about, the axis it would raise, what is wrong, and exactly what to change, with values. Only real flaws that would raise a score: no restyling to taste, no new features, and nothing that breaks a fixed constraint.)

## Further fixes
(Any fix past the first 12, one line each: the screenshot, the source file and line, and the change with values. Write "None" if there are none.)

## What blocks 10
(The shortest honest list of what would have to be true for you to give 10.)
```
