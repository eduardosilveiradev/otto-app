# Review: the look and feel of Otto's iPhone app

Score the visual quality of Otto's iPhone app out of 10 and list the concrete fixes that would raise the score. This is a read-only review. Change nothing, don't build or run the app, and don't boot a simulator: the screenshots are the running app. Don't ask questions; where something is unclear, say what you assumed.

## What Otto is

Otto is a personal assistant that runs on its owner's own Mac. The iPhone app is how the owner reaches it: one Messages-style conversation with Otto, and a contact card behind the header with what Otto knows and the settings. It is written in SwiftUI for iOS 26 and later.

## What to review

Everything is in one folder: `~/.otto/build/j939d37-review/`

- `screens/`: screenshots of the app's main screens, taken in the iOS simulator (iPhone 17 Pro) with sample data, each in the dark and the light appearance. `screens/index.md` names each one and says what it shows.
- `source/`: the app's source as it is now. Read it for what a still picture can't show: motion (curves, durations, springs, what animates and what doesn't), haptics, press states, Dynamic Type, Reduce Motion, Increase Contrast, and the exact values behind what you see (sizes, weights, colours, paddings, radii).

Review only what is in that folder. Don't read anything outside it: no git history, no pull requests, no other folders on this machine. Don't browse the web.

## What is being judged

Only the look and feel, on the layout the app already has:

1. **Type**: sizes, weights, line height, tracking, hierarchy, numbers, wrapping, truncation.
2. **Colour**: roles, contrast, the dark and the light appearance each judged in its own right.
3. **Spacing**: rhythm, grouping, alignment, margins, optical balance.
4. **Bubbles**: shape, tails, grouping, widths, timestamps and receipts, what sits inside a bubble.
5. **Sheets**: the approval sheets and the contact card: structure inside the sheet, buttons, materials, detents.
6. **States**: how each screen looks with real content in it, including the draft card, the composer with text, long and wrapped content.
7. **Motion detail**: judged from `source/`: whether what moves should move, the curves and durations, interruptibility, press feedback, haptics, Reduce Motion.

The reference is Apple's own Messages app and the iOS 26 design language as you know them, and beyond that the standard of a carefully designed native app.

Not being judged: features, behaviour, reliability, copy that is correct but that you would have worded differently, anything about the server, and screens that have no screenshot here.

## Fixed constraints

The owner has decided these. Don't propose a fix that breaks one. If you think one of them costs points, say so under "What blocks 10", not in the fixes.

- The app is a faithful iMessage-style single conversation. No tab bar, no dashboard, no cards added to the layout.
- No screen, section or control is moved, added, removed or restructured, and navigation stays as it is. Fixes refine what is there: type, colour, spacing, shape, material, state and motion.
- Buttons that commit are iOS system blue, never orange. Tangerine only marks Otto and things that need the owner.
- The owner's own bubbles are slate, not blue: blue is kept for actions.
- No glows, no gradients, no emoji used as icons.
- Otto's face (the orange 3D mascot) is approved as it is.

## How to score

1. Read `screens/index.md`, then look at every screenshot at full resolution, dark and light.
2. Read the source for the screens you saw, for the exact values and for motion.
3. Score each screen in each appearance from 1 to 10, and each of the seven axes from 1 to 10.
4. Give one overall score from 1 to 10. It is your judgement of the whole, not an average.

Score to one decimal, and be exact: 8.4 and 8.6 are different verdicts. Work by deduction from 10. As a guide, take off about 0.1 for a flaw only a careful designer would find at full resolution, about 0.3 for one a regular user would notice, and 0.5 or more for one that makes a screen look unfinished or breaks the feeling of a native Messages thread. Every tenth you take off, overall or on a screen or an axis, has to come with a fix in your list, or with a plain statement under "What blocks 10" of why it can't be fixed within the constraints.

What 10 means: every screen here would pass as Apple's own work next to Messages, in both appearances, Otto's own elements (its cards, sheets and face) are drawn with the same care, and you have no fix left that a person using the app would notice. Don't hold a point back on principle, and don't give one out of politeness.

## What to send back

Use exactly this shape:

```
OVERALL: <n.n>/10

## Screens
| Screen | Dark | Light |
(one row per screen, in the order of screens/index.md)

## Axes
| Axis | Score |
(seven rows: Type, Colour, Spacing, Bubbles, Sheets, States, Motion detail)

## Fixes
(Numbered, most valuable first. For each one: the screenshot and the source file and line it is about, the axis it would raise, what is wrong, and exactly what to change, with values. Only real flaws that would raise a score: no restyling to taste, no new features, and nothing that breaks a fixed constraint.)

## What blocks 10
(The shortest honest list of what would have to be true for you to give 10.)
```
