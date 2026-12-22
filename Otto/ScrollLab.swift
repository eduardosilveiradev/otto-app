import SwiftUI

#if DEBUG || SCROLLLAB
/// Otto's long answer, for the cases that stop the thread under your message.
private let basilAnswer = "Here’s how:\n\n" + [
    "Pick a pot one size up, with a hole in the bottom.", "Water the basil an hour before, so the roots hold together.",
    "Put a layer of fresh potting soil in the new pot.", "Tip the old pot on its side and ease the plant out by the base.",
    "Loosen the outer roots with your fingers; leave the middle alone.", "Set it in so the top of the roots sits just under the rim.",
    "Fill around it with soil and press it down lightly.", "Water until it runs out of the bottom, then let it drain.",
    "Keep it out of strong sun for two or three days.", "After that, back to a bright window, and pinch the tips to keep it bushy.",
].enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n\n")

/// `-scrollCase <case>`: one way the thread moves on its own, replayed with invented messages, while a display
/// link writes the thread's scroll position for every frame to `tmp/scroll-lab-<case>.tsv` in the app's container.
/// Each step's name goes in the rows from the moment it runs, so a recording and the numbers line up.
/// `-scrollCase list` prints the cases. Columns: t, step, offset, shown offset (the presentation layer's),
/// content height, view height, insets top and bottom, tracking, dragging, decelerating.
@MainActor enum ScrollLab {
    static var on: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-scrollCase"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static func run(_ store: OttoStore, _ scroller: ThreadScroller) async {
        guard let name = on else { return }
        guard let script = cases[name] else { print("LAB cases: \(cases.keys.sorted().joined(separator: " "))"); return }
        let rec = FrameLog(name, scroller)
        rec.probeName = { id in store.messages.first { $0.id.uuidString == id }.map { String($0.text.prefix(while: \.isNumber)) } }
        if name == "open" || name == "openland" {
            // A cold open of the thread the last run left on disk: recorded from the first frame, nothing seeded.
            // "openland": opened for a notification's message, as the tap handler sets it.
            if name == "openland" {
                // As the history loads from disk (a tapped notification's message is set as it arrives).
                for _ in 0..<200 where store.messages.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
                store.landOn = store.messages.dropLast(15).last?.wireID
                if store.landOn == nil { rec.expected.append("FAIL expect [opened] a thread on disk to open") }
            }
            rec.start()
        } else {
            store.messages = seed(40)
            try? await Task.sleep(for: .seconds(2))   // laid out, at the bottom, nothing moving
            rec.start()
        }
        await script(Lab(store: store, scroller: scroller, rec: rec))
        try? await Task.sleep(for: .seconds(1.5))
        rec.stop()
    }

    /// Invented, generic, numbered so a jump can't hide behind repeats.
    static func seed(_ n: Int, from start: Int = 1) -> [Message] {
        let t = Date.now.addingTimeInterval(-600)
        let words = ["the train is at nine", "can you move the dentist to friday", "done, it’s friday at four now",
                     "what’s the weather like tomorrow", "sunny, 21 degrees, light wind in the afternoon",
                     "remind me to water the plants", "set for 7pm", "and the parcel?", "out for delivery, before noon"]
        return (0..<n).map { i in
            Message(from: i % 3 == 1 ? .me : .otto, text: "\(start + i) · \(words[i % words.count])", date: t, read: true)
        }
    }

    @MainActor struct Lab {
        let store: OttoStore
        let scroller: ThreadScroller
        let rec: FrameLog
        /// `system`: the system moves the thread in this step (the status bar's scroll to the top), so it isn't held.
        func step(_ name: String, after s: Double = 0, system: Bool = false, _ f: () -> Void = {}) async {
            if s > 0 { try? await Task.sleep(for: .seconds(s)) }
            rec.step = name
            rec.system = system
            f()
        }
        func otto(_ text: String) { store.messages.append(Message(from: .otto, text: text)) }
        /// A case's own assertion, reported with the frame invariants.
        func expect(_ ok: Bool, _ what: String) { if !ok { rec.expected.append("FAIL expect [\(rec.step)] \(what)") } }
        /// Waits for the script driving the simulator (it touches `tmp/scroll-lab-<word>`), up to a minute.
        func wait(for word: String) async {
            let url = FileManager.default.temporaryDirectory.appending(path: "scroll-lab-\(word)")
            for _ in 0..<240 where !FileManager.default.fileExists(atPath: url.path) { try? await Task.sleep(for: .milliseconds(250)) }
            try? FileManager.default.removeItem(at: url)
        }
        /// Asks the script driving the simulator to do something now (it polls `tmp/scroll-lab-cue`).
        func cue(_ word: String) {
            try? word.write(to: FileManager.default.temporaryDirectory.appending(path: "scroll-lab-cue"), atomically: true, encoding: .utf8)
        }
        /// Where the dots end on screen, at rest.
        var dotsBottom: CGFloat? { scroller.labFrame("composing").map { $0.maxY - scroller.view.contentOffset.y } }
        /// The keyboard and the draft, through the store's demo hooks.
        func focus(_ on: Bool) { store.demoFocus = on }
        func draft(_ text: String) { store.demoDraft = text }
        /// The reader up the thread by `by` points, as if they had scrolled there.
        func scrollUp(_ by: CGFloat) { scroller.labScroll(by: -by) }
    }

    static let cases: [String: @MainActor (Lab) async -> Void] = [
        "reply": { l in
            await l.step("reply", after: 1) { l.otto("one reply, pinned") }
        },
        "burst": { l in
            await l.step("burst 1", after: 1) { l.otto("first of three") }
            await l.step("burst 2", after: 0.3) { l.otto("second, a moment later") }
            await l.step("burst 3", after: 0.35) { l.otto("third, and a longer one that wraps onto a second line to change the height") }
        },
        "reading": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(700) }
            await l.step("reply while up", after: 1) { l.otto("lands while you read above") }
            await l.step("thinking while up", after: 1) { l.store.ottoTyping = true }
            await l.step("reply ends thinking while up", after: 1.5) { l.store.ottoTyping = false; l.otto("and the answer") }
        },
        "think": { l in
            await l.step("thinking on", after: 1) { l.store.ottoTyping = true; l.store.ottoStatus = "Reading" }
            await l.step("status wraps", after: 1.2) { l.store.ottoStatus = "Searching the mail for the receipt from the hardware shop last week" }
            await l.step("todos", after: 1.2) {
                l.store.ottoTodos = [TodoItem(text: "Find the receipt", status: .completed), TodoItem(text: "Log it", status: .in_progress), TodoItem(text: "Reply", status: .pending)]
            }
            await l.step("reply replaces", after: 1.5) { l.store.ottoTyping = false; l.otto("found it, 17 euro, logged") }
        },
        // The owner's script on the phone, through the real composer and the live loop (run with -quickReply: the mock
        // answers in 1.5 s, inside a composing span the lab plays as the server would): the to-dos pill in the header, the
        // keyboard up, a question typed and sent, Otto at work, its short answer out of the dots, the pill back.
        "owner": { l in
            await l.step("to-dos pill", after: 0.5) {
                l.store.openTodos = [TodoItem(text: "Book the dentist", status: .pending), TodoItem(text: "Renew the parking permit", status: .pending)]
            }
            await l.step("keyboard up", after: 1) { l.focus(true) }
            for (i, typed) in ["is", "is the parcel", "is the parcel coming today?"].enumerated() {
                await l.step("type \(i + 1)", after: 0.35) { l.draft(typed) }
            }
            await l.step("send", after: 0.8) { l.store.demoSend += 1 }
            await l.step("Otto at work", after: 0.3) { l.store.ottoTyping = true; l.store.ottoStatus = "Checking the tracking page" }
            await l.step("composing", after: 0.7) { l.store.heardComposing(true) }
            await l.step("composed", after: 0.55) { l.store.heardComposing(false) }
            await l.step("answer lands", after: 1.15) {
                l.expect(l.store.messages.last?.from == .otto && !l.store.ottoComposing, "the answer landed out of the dots")
            }
            await l.step("rest", after: 1) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
            await l.step("keyboard down", after: 0.5) { l.focus(false) }
            await l.step("rest down", after: 1.2)
        },
        // Otto writes its answer: a dot opens into the dots, and the answer grows out of them (Claude Duet's sequence).
        "compose": { l in
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            await l.step("reply out of them", after: 0.8) { l.store.ottoComposing = false; l.otto("sure, it’s done") }
            await l.step("rest", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
        },
        // Three in a row under one set of dots: the first two go in above them and they stay where they are on screen;
        // the third takes their place.
        "compose3": { l in
            let replies = ["first, a short one", "second, a little longer than the first",
                           "third, and a longer one that wraps onto a second line to change the height"]
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            var held: CGFloat?
            for (i, text) in replies.enumerated() {
                await l.step("reply \(i + 1)", after: 0.9) {
                    let now = l.dotsBottom
                    if i > 0 { l.expect(now != nil && held != nil && abs(now! - held!) < 0.5, "the dots held (\(held ?? -1) then \(now ?? -1))") }
                    held = now
                    if i == replies.count - 1 { l.store.ottoComposing = false }
                    l.otto(text)
                }
            }
            await l.step("rest", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
        },
        // The dots open under Otto's to-do bubble and the answer grows out of them, under it, while Otto works on: the
        // bubble stays where it is against the message it came up under (on screen it moves only with the thread).
        // Then Otto stops and it goes.
        "composeunder": { l in
            let above = l.store.messages.last!.id.uuidString
            @MainActor func gap() -> CGFloat? {
                guard let b = l.scroller.labFrame("typing"), let a = l.scroller.labFrame(above) else { return nil }
                return b.minY - a.maxY
            }
            await l.step("thinking on", after: 1) {
                l.store.heardTyping(true); l.store.ottoStatus = "Checking"
                l.store.ottoTodos = [TodoItem(text: "Find the receipt", status: .completed), TodoItem(text: "Reply", status: .in_progress)]
            }
            await l.step("dots", after: 1.2) { l.store.ottoComposing = true }
            let before = gap()
            await l.step("dots open", after: 0.8) { l.expect(before != nil && gap() == before, "the to-do bubble held over the dots") }
            await l.step("reply out of them", after: 0.1) { l.otto("found it, 17 euro"); l.store.doneComposing() }
            await l.step("grown", after: 0.8) {
                l.expect(gap() == before && l.scroller.pinned && abs(l.scroller.distance) < 0.5, "the bubble held over the reply (\(String(describing: before)) then \(String(describing: gap())))")
            }
            await l.step("Otto stops", after: 0.3) { l.store.heardTyping(false) }
            await l.step("rest", after: 1.5) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
        },
        // Your open to-dos (the pill in the header): coming, going, counting, and Otto starting and stopping work over
        // them, with the keyboard down and up, move neither the newest row nor the composer's field nor the thread's
        // bottom inset, not by a point. Each state's numbers are printed (`LAB marks`); `-todosOpen` runs it with the list
        // open, `-openTodos <kind>` starts it with some. Runs on a build without the change too, for the numbers before.
        "todopill": { l in
            let two = [TodoItem(text: "Book the boiler service", status: .pending), TodoItem(text: "Drafting the reply to the landlord", status: .in_progress)]
            let many = (1...29).map { TodoItem(text: "Follow up on invoice #\($0)", status: .pending) }
                + [TodoItem(text: "Reconciling the March and April statements against the receipts folder, then flagging anything without a match", status: .in_progress)]
            var base: (field: CGFloat, newest: CGFloat, inset: CGFloat)?
            /// `thread: false` while Otto's bubble is in the thread: that row is new, so only the field and the inset hold.
            @MainActor func mark(thread: Bool = true) {
                let m = l.rec.marks, now = (field: m.field, newest: m.newest, inset: l.scroller.view.contentInset.bottom)
                var top = l.scroller.view.window?.rootViewController
                while let p = top?.presentedViewController { top = p }
                let up = top is UIHostingController<AnyView> ? "" : " (\(top.map { String(describing: type(of: $0)) } ?? "-") up)"
                print(String(format: "LAB marks [%@] todos %d field %.2f newest %.2f inset %.2f%@", l.rec.step, l.store.openTodos.count, now.field, now.newest, now.inset, up))
                guard let b = base else { base = now; return }
                l.expect(now.field == b.field && now.inset == b.inset && (!thread || now.newest == b.newest),
                         String(format: "moved: field %+.2f newest %+.2f inset %+.2f", now.field - b.field, now.newest - b.newest, now.inset - b.inset))
            }
            await l.step("start", after: 0.5) { mark() }
            for (name, list) in [("none", [TodoItem]()), ("one", Array(two.prefix(1))), ("two", two), ("thirty", many), ("none again", []), ("two again", two)] {
                await l.step(name) { l.store.openTodos = list }
                await l.step(name, after: 1.2) { mark() }
            }
            await l.step("open") { l.store.demoTodosOpen = true }
            await l.step("open", after: 1.2) { mark(); l.cue("open") }
            await l.wait(for: "shot")
            await l.step("thirty, open", after: 1) { l.store.openTodos = many }
            await l.step("thirty, open", after: 2.5) { mark(); l.cue("open-thirty") }
            await l.wait(for: "shot")
            await l.step("closed", after: 1) { l.store.demoTodosOpen = false }
            await l.step("closed", after: 1.2) { mark() }
            await l.step("Otto at work", after: 0.3) { l.store.heardTyping(true); l.store.ottoStatus = "Checking"; l.store.ottoTodos = two }
            await l.step("Otto at work", after: 1.5) { mark(thread: false) }
            await l.step("list grows at work") { l.store.openTodos = many }
            await l.step("list grows at work", after: 1.2) { mark(thread: false) }
            await l.step("Otto done") { l.store.heardTyping(false); l.store.ottoTodos = [] }
            await l.step("Otto done", after: 1.5) { mark() }
            await l.step("keyboard up", after: 0.3) { l.focus(true) }
            await l.step("keyboard up", after: 1.5) { base = nil; mark() }
            for (name, list) in [("none, keyboard up", [TodoItem]()), ("two, keyboard up", two)] {
                await l.step(name) { l.store.openTodos = list }
                await l.step(name, after: 1.2) { mark() }
            }
            await l.step("open, keyboard up") { l.store.demoTodosOpen = true }
            await l.step("open, keyboard up", after: 1.2) { mark(); l.cue("open-keyboard") }
            await l.wait(for: "shot")
            await l.step("closed, keyboard up", after: 1) { l.store.demoTodosOpen = false }
            await l.step("closed, keyboard up", after: 1.2) { mark() }
            await l.step("keyboard down") { l.focus(false) }
        },
        // A burst through the live loop (the mock backend's): three of Otto's at once, in turn, under one set of dots.
        "composeburst": { l in
            await l.step("three at once", after: 1) {
                // One span around them, closed as the last goes out (the server's order: the messages, then off).
                l.store.heardComposing(true)
                defer { l.store.heardComposing(false) }
                (l.store.backend as? MockBackend)?.labSay(["first of three", "second, a moment later",
                                                          "third, and a longer one that wraps onto a second line to change the height"])
            }
            await l.step("first in, dots still up", after: 1.1) {
                l.expect(l.store.messages.last?.text == "first of three" && l.store.ottoComposing, "the first went in above the dots")
            }
            await l.step("rest", after: 2.4) {
                l.expect(l.store.messages.suffix(3).allSatisfy { $0.from == .otto } && !l.store.ottoComposing, "all three landed")
                l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned")
            }
        },
        // Your message's caption: "Sending…", then "Delivered", then "Read", in place, nothing moving.
        "receipt": { l in
            let sent = UUID()
            await l.step("send", after: 1) { l.store.messages.append(Message(id: sent, from: .me, text: "is the parcel coming today?", pending: true)) }
            await l.step("delivered", after: 1) {
                if let i = l.store.messages.firstIndex(where: { $0.id == sent }) { l.store.messages[i].pending = nil }
            }
            await l.step("read", after: 1) {
                if let i = l.store.messages.firstIndex(where: { $0.id == sent }) { l.store.messages[i].read = true }
            }
            await l.step("rest", after: 1)
        },
        // An answer taller than the screen: the thread stops with your question at the top and the answer under it,
        // not pinned, with the way back showing (Claude, ChatGPT). A short one stays at the end ("compose").
        "longanswer": { l in
            // Made as it's sent, as the composer does: only one sent from here just now counts as your question.
            let asked = UUID()
            await l.step("send", after: 1) { l.store.messages.append(Message(id: asked, from: .me, text: "how do I repot a basil plant?", pending: true)) }
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            await l.step("long answer", after: 0.6) { l.store.ottoComposing = false; l.otto(basilAnswer) }
            await l.step("rest", after: 1.5) {
                let top = l.scroller.labTop(asked.uuidString), want = l.scroller.view.contentInset.top + 8
                l.expect(!l.scroller.pinned && top != nil && abs(top! - want) < 1, "your message at the top (\(top ?? -1), want \(want)), not pinned")
                l.expect(l.scroller.farFromEnd, "the way back shows")
            }
            await l.step("another while parked", after: 0.3) { l.otto("and one more thing") }
            await l.step("rest again", after: 1.2) {
                let top = l.scroller.labTop(asked.uuidString), want = l.scroller.view.contentInset.top + 8
                l.expect(top != nil && abs(top! - want) < 1 && l.scroller.unread?.count == 1, "held there, one new below")
            }
        },
        // Three of Otto's at once through the live loop, in one composing span closed as the last goes out (the server's
        // order). While the first one's dots show, the server edits the second and deletes the third, both still queued
        // behind it; then you send while the dots hold the second one. It lands as edited, the third never does, and
        // the reply the dots held lands before what you sent.
        "composequeue": { l in
            guard let mock = l.store.backend as? MockBackend else { l.expect(false, "needs the mock backend"); return }
            let a = Message(from: .otto, text: "first, with its dots"), b = Message(from: .otto, text: "second, before its edit"),
                c = Message(from: .otto, text: "third, deleted before it lands")
            await l.step("three at once", after: 1) {
                l.store.heardComposing(true)
                defer { l.store.heardComposing(false) }
                mock.labSay([a, b, c])
            }
            await l.step("edit and delete, queued", after: 0.3) { mock.labEdit(b.wireID, "second, as edited"); mock.labDelete(c.wireID) }
            await l.step("send during the second's dots", after: 0.75) { l.store.send("sent while Otto writes") }
            await l.step("rest", after: 2.5) {
                let ms = l.store.messages
                l.expect(!ms.contains { $0.wireID == c.wireID }, "the deleted one never landed")
                l.expect(ms.contains { $0.wireID == b.wireID && $0.text == "second, as edited" }, "the second landed as edited")
                let ib = ms.firstIndex { $0.wireID == b.wireID }, im = ms.firstIndex { $0.text == "sent while Otto writes" }
                l.expect(ib != nil && im != nil && ib! < im!, "the held reply before what you sent (\(ib ?? -1), \(im ?? -1))")
            }
        },
        // A finger resting on the thread as the long answer lands: when it lets go, the thread stops with your message at
        // the top, as it does with no finger. It used to follow to the end, taking your message out of view.
        "longfinger": { l in
            let asked = UUID()
            await l.step("send", after: 1) { l.store.messages.append(Message(id: asked, from: .me, text: "how do I repot a basil plant?", pending: true)) }
            await l.step("finger down", after: 1) { l.scroller.labPress(true) }
            await l.step("long answer under it", after: 0.3) { l.otto(basilAnswer) }
            await l.step("lift", after: 1) { l.scroller.labPress(false) }
            await l.step("rest", after: 1.5) {
                let top = l.scroller.labTop(asked.uuidString), want = l.scroller.view.contentInset.top + 8
                l.expect(!l.scroller.pinned && top != nil && abs(top! - want) < 1, "your message at the top (\(top ?? -1), want \(want)), not pinned")
            }
        },
        // The server's order: its "typing off" a moment after the message, which the dots hold back. Taken in during the
        // dots it took the thinking bubble down under them before the message came; it waits for the message now.
        "composeoff": { l in
            await l.step("thinking on", after: 1) { l.store.heardTyping(true); l.store.ottoStatus = "Checking" }
            await l.step("dots", after: 1.2) { l.store.ottoComposing = true }
            await l.step("typing off, held", after: 0.1) { l.store.heardTyping(false) }
            await l.step("reply out of them", after: 0.5) {
                l.expect(l.store.ottoTyping, "the bubble stayed up under the dots")
                l.otto("sure, it’s done"); l.store.doneComposing()
            }
            await l.step("rest", after: 1.2) { l.expect(!l.store.ottoTyping && l.scroller.pinned && abs(l.scroller.distance) < 0.5, "off with the message, at the end") }
        },
        // An answer a screen's height or so that fits under your message: it grows out of the dots like a short one.
        "composemid": { l in
            // Made as it's sent, as the composer does: only one sent from here just now counts as your question.
            let asked = UUID()
            await l.step("send", after: 1) { l.store.messages.append(Message(id: asked, from: .me, text: "what should I pack for two days in the mountains?", pending: true)) }
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            let answer = "Warm layers: a fleece and a light down jacket, since it gets cold at night even in summer. A rain shell, "
                + "good walking shoes with grip, two pairs of thick socks, a hat and gloves. Sunscreen and sunglasses, the sun is strong "
                + "up there. A small first-aid kit, a head torch, a refillable bottle and some snacks for the walks. Your charger "
                + "and a power bank, as the huts don’t always have plugs."
            await l.step("answer", after: 0.6) { l.store.ottoComposing = false; l.otto(answer) }
            await l.step("rest", after: 1.5) {
                let top = l.scroller.labTop(asked.uuidString)
                l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5 && top != nil && top! >= l.scroller.view.contentInset.top,
                         "at the end, your message still in view (\(top ?? -1))")
            }
        },
        // The keyboard up, so less room: an answer that fits with it down doesn't, and the thread stops with your message
        // at the top. Either way your message stays in view.
        "composekeyboard": { l in
            await l.step("keyboard up", after: 1) { l.focus(true) }
            // Made as it's sent, as the composer does: only one sent from here just now counts as your question.
            let asked = UUID()
            await l.step("send", after: 1) { l.store.messages.append(Message(id: asked, from: .me, text: "and the trains back on sunday?", pending: true)) }
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            let answer = "There are three on Sunday afternoon: 14:10, 16:40 and 18:55. The 16:40 is the direct one, about two hours, "
                + "and it usually has seats if you book by Saturday. The other two change at the junction, with a twenty-minute wait. "
                + "Tickets are cheaper online than at the station."
            await l.step("answer", after: 0.6) { l.store.ottoComposing = false; l.otto(answer) }
            await l.step("rest", after: 1.5) {
                let top = l.scroller.labTop(asked.uuidString), inset = l.scroller.view.contentInset.top
                let atEnd = l.scroller.pinned && abs(l.scroller.distance) < 0.5 && top != nil && top! >= inset
                let parked = !l.scroller.pinned && top != nil && abs(top! - inset - 8) < 1
                l.expect(atEnd || parked, "at the end with your message in view, or parked with it at the top (\(top ?? -1))")
            }
            await l.step("keyboard down", after: 0.3) { l.focus(false) }
        },
        // Things happening while an answer grows out of the dots: the keyboard coming up, a finger landing and lifting.
        "composeinterrupt": { l in
            await l.step("dots", after: 1) { l.store.ottoComposing = true }
            await l.step("reply out of them", after: 0.7) { l.store.ottoComposing = false; l.otto("here it is, a short one") }
            await l.step("keyboard up mid-growth", after: 0.1) { l.focus(true) }
            await l.step("dots again", after: 1.2) { l.store.ottoComposing = true }
            await l.step("second reply", after: 0.6) { l.store.ottoComposing = false; l.otto("and a second, a little longer than the first one") }
            // Under the finger nothing moves; the follow it held back runs when it lifts.
            await l.step("finger mid-growth", after: 0.1) { l.scroller.labPress(true) }
            await l.step("lift", after: 0.8) { l.scroller.labPress(false) }
            await l.step("rest", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
            await l.step("keyboard down", after: 0.3) { l.focus(false) }
        },
        // Reading a little way up while Otto works: its step still rolls into the next, and nothing above moves.
        "thinkup": { l in
            // With its to-dos, so there's a bubble in the thread to keep still.
            await l.step("thinking on", after: 1) {
                l.store.ottoTyping = true; l.store.ottoStatus = "Reading"
                l.store.ottoTodos = [TodoItem(text: "Find the receipt", status: .in_progress), TodoItem(text: "Log it", status: .pending)]
            }
            await l.step("scroll up", after: 1) { l.scrollUp(40) }
            let held = l.scroller.labAnchor, top = held.flatMap { l.scroller.labTop($0) }
            await l.step("status wraps while up", after: 1) { l.store.ottoStatus = "Searching the mail for the receipt from the hardware shop last week" }
            await l.step("rest", after: 1.2) {
                let now = held.flatMap { l.scroller.labTop($0) }
                l.expect(!l.scroller.pinned && top != nil && now != nil && abs(now! - top!) < 0.5, "still up, the row read held (\(top ?? -1) then \(now ?? -1))")
            }
        },
        // A finger resting at the end while the end comes up under it: the bubble goes with nothing said, then a
        // reply shorter than the bubble takes its place and the finger lands while that's still closing up.
        // Nothing moves under the finger; when it lifts, the thread closes up to the end.
        "press": { l in
            let todos = [TodoItem(text: "Find the receipt", status: .completed), TodoItem(text: "Log it", status: .in_progress),
                         TodoItem(text: "Reply", status: .pending)]
            await l.step("thinking on", after: 1) { l.store.ottoTyping = true; l.store.ottoStatus = "Checking"; l.store.ottoTodos = todos }
            await l.step("finger down", after: 1.5) { l.scroller.labPress(true) }
            await l.step("thinking off under it", after: 0.3) { l.store.ottoTyping = false; l.store.ottoTodos = [] }
            await l.step("lift", after: 1.2) { l.scroller.labPress(false) }
            await l.step("thinking again", after: 1.5) { l.store.ottoTyping = true; l.store.ottoTodos = todos }
            await l.step("reply replaces", after: 1.5) { l.store.ottoTyping = false; l.store.ottoTodos = []; l.otto("logged") }
            await l.step("finger lands mid-collapse", after: 0.1) { l.scroller.labPress(true) }
            await l.step("lift again", after: 1.2) { l.scroller.labPress(false) }
            await l.step("rest", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "at the end, pinned") }
        },
        // Reading up the thread, the phone turns to landscape and back: the row being read stays in view.
        "rotate": { l in
            @MainActor func turn(_ o: UIInterfaceOrientationMask) {
                guard let scene = l.scroller.view.window?.windowScene else { l.expect(false, "no window scene"); return }
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: o)) { e in
                    Task { @MainActor in l.expect(false, "rotation refused: \(e.localizedDescription)") }
                }
            }
            await l.step("scroll up", after: 0.5) { l.scrollUp(600) }
            let held = l.scroller.labAnchor, top = held.flatMap { l.scroller.labTop($0) }
            await l.step("landscape", after: 1, system: true) { turn(.landscapeRight) }
            await l.step("in landscape", after: 1.5) {
                l.expect(held.map { l.scroller.labVisible($0) } == true && !l.scroller.pinned, "the row being read in view, not pinned")
            }
            await l.step("portrait", after: 1, system: true) { turn(.portrait) }
            await l.step("back", after: 1.5) {
                l.expect(held.map { l.scroller.labVisible($0) } == true && !l.scroller.pinned, "the row being read in view again, not pinned")
                let now = held.flatMap { l.scroller.labTop($0) }
                l.expect(top != nil && now != nil && abs(now! - top!) < 2, "and back in its place (\(top ?? -1) then \(now ?? -1))")
            }
            await l.step("reply while up", after: 0.3) { l.otto("lands below while you read") }
            await l.step("rest", after: 1.2)
        },
        "linger": { l in
            await l.step("thinking on", after: 1) { l.store.ottoTyping = true; l.store.ottoStatus = "Thinking" }
            await l.step("reply", after: 1.5) { l.otto("here’s the answer, typing still on") }
            await l.step("thinking off", after: 0.15) { l.store.ottoTyping = false }
        },
        "flicker": { l in
            for i in 0..<5 {
                await l.step("on \(i)", after: 0.25) { l.store.ottoTyping = true }
                await l.step("off \(i)", after: 0.12) { l.store.ottoTyping = false }
            }
        },
        "noreply": { l in
            await l.step("thinking on", after: 1) { l.store.ottoTyping = true; l.store.ottoStatus = "Checking" }
            await l.step("thinking off, nothing said", after: 2) { l.store.ottoTyping = false }
        },
        "twice": { l in
            await l.step("thinking 1", after: 1) { l.store.ottoTyping = true }
            await l.step("reply 1", after: 1.2) { l.store.ottoTyping = false; l.otto("first answer") }
            await l.step("thinking 2", after: 0.4) { l.store.ottoTyping = true }
            await l.step("reply 2", after: 1.2) { l.store.ottoTyping = false; l.otto("second answer, a little longer than the first one was") }
        },
        "keyboard": { l in
            await l.step("keyboard up", after: 1) { l.focus(true) }
            await l.step("reply mid-keyboard", after: 0.1) { l.otto("arrives while the keyboard rises") }
            await l.step("reply, keyboard up", after: 1.5) { l.otto("and one with it up") }
            await l.step("keyboard down", after: 1.5) { l.focus(false) }
            await l.step("reply mid-close", after: 0.1) { l.otto("arrives while it closes") }
        },
        "composer": { l in
            await l.step("keyboard up", after: 1) { l.focus(true) }
            for n in [2, 3, 5, 3, 1] {
                await l.step("draft \(n) lines", after: 1) { l.draft(Array(repeating: "a line of a draft that is long enough", count: n).joined(separator: "\n")) }
            }
            await l.step("cleared", after: 1) { l.draft("") }
            await l.step("keyboard down", after: 1) { l.focus(false) }
        },
        "send": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(900) }
            await l.step("send from above", after: 1) { l.store.messages.append(Message(from: .me, text: "sent while reading up there", pending: true)) }
        },
        "prepend": { l in
            l.store.messages = seed(200)
            await l.step("near the top", after: 1.5) { l.scroller.labScroll(toOffset: 650 - l.scroller.view.contentInset.top) }
            await l.step("older page goes in", after: 0.2) { l.scrollUp(80) }
        },
        "above": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(300) }
            // ~30 rows from the end sit well above what's on screen; ~10 from the end are on it.
            await l.step("tapback above", after: 1) { let i = l.store.messages.count - 30; l.store.messages[i].reaction = "❤️" }
            await l.step("edit above", after: 1) { let i = l.store.messages.count - 29; l.store.messages[i].text += ", and a much longer version of it now, wrapping onto more lines than before" }
            await l.step("delete above", after: 1) { l.store.messages.remove(at: l.store.messages.count - 31) }
            await l.step("tapback in view", after: 1) { let i = l.store.messages.count - 10; l.store.messages[i].reaction = "👍" }
            await l.step("receipt below", after: 1) { if let i = l.store.messages.lastIndex(where: { $0.from == .me }) { l.store.messages[i].read = false } }
        },
        "short": { l in
            l.store.messages = Array(seed(2))
            for i in 0..<16 { await l.step("grow \(i)", after: 0.7) { l.otto("message \(i + 3), the thread fills up") } }
        },
        // A reader a little way up (less than a screen): nothing that lands below should move them.
        "nearby": { l in
            await l.step("scroll up 250", after: 0.5) { l.scrollUp(250) }
            await l.step("thinking on", after: 1) { l.store.ottoTyping = true }
            await l.step("thinking off, nothing said", after: 1.5) { l.store.ottoTyping = false }
            await l.step("thinking on again", after: 1) { l.store.ottoTyping = true }
            await l.step("reply ends it", after: 1.5) { l.store.ottoTyping = false; l.otto("an answer while you’re a little way up") }
        },
        // Up far enough to lay out older pages, then back down near (not at) the newest.
        "unpage": { l in
            l.store.messages = seed(200)
            await l.step("near the top", after: 1.5) { l.scroller.labScroll(toOffset: 650 - l.scroller.view.contentInset.top) }
            await l.step("older page goes in", after: 0.2) { l.scrollUp(80) }
            await l.step("back near the newest", after: 1.5) { l.scroller.labScroll(by: l.scroller.distance - 300) }
        },
        // Messages keep landing while a finger drags and then flicks (driven from outside with agent-device).
        "finger": { l in
            await l.wait(for: "go")
            for i in 0..<100 { await l.step("message \(i) under the finger", after: 0.35) { l.otto("lands while you touch the thread \(i)") } }
        },
        // The new-messages control at its worst realistic counts, shot from outside on each cue (break-ui).
        "count": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(700) }
            for (n, add) in [(1, 1), (9, 8), (10, 1), (99, 89), (100, 1), (1284, 1184)] {
                await l.step("\(n) unread", after: 0.6) { for i in 0..<add { l.otto("new while you read \(n).\(i)") } }
                await l.step("shot \(n)", after: 0.9) { l.cue("shot\(n)") }
            }
            try? await Task.sleep(for: .seconds(1))
        },
        // Older pages laid out on the way up, then back to the end: the pages go, and nothing on screen moves.
        "repage": { l in
            l.store.messages = seed(200)
            await l.step("near the top", after: 1.5) { l.scroller.labScroll(toOffset: 400 - l.scroller.view.contentInset.top) }
            await l.step("older page goes in", after: 0.5) { l.scrollUp(80) }
            await l.step("back to the end", after: 1.5) { l.scroller.labScroll(by: l.scroller.distance) }
            await l.step("reply at the end", after: 1.5) { l.otto("and a reply once you're back") }
            for i in 0..<4 { await l.step("more \(i)", after: 0.5) { l.otto("one more after the pages went \(i)") } }
        },
        // Messages landing through two flicks, away from the newest and back (driven from outside with agent-device).
        "flick": { l in
            await l.wait(for: "go")
            for i in 0..<18 { await l.step("message \(i) during a flick", after: 0.4) { l.otto("lands mid-flick \(i)") } }
        },
        // Away to another app and back while messages land (driven from outside with simctl): pinned, then reading up.
        "background": { l in
            @MainActor func away() async {
                l.cue("away")
                while UIApplication.shared.applicationState == .active { try? await Task.sleep(for: .milliseconds(50)) }
                for i in 0..<3 { l.otto("arrived while away \(i)") }
                while UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(50)) }
            }
            await l.step("away while pinned", after: 1) {}
            await away()
            await l.step("back, pinned", after: 0.5) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "back at the end, pinned") }
            await l.step("scroll up", after: 1.5) { l.scrollUp(700) }
            await l.step("away while reading", after: 1) {}
            await away()
            await l.step("back, reading", after: 0.5) {
                l.expect(!l.scroller.pinned && l.scroller.unread?.count == 3, "kept its place, and the count shows the three")
            }
            try? await Task.sleep(for: .seconds(1.5))
        },
        // The status bar tapped (driven from outside with agent-device): to the top, unpinned, so a reply holds.
        "totop": { l in
            await l.wait(for: "go")
            await l.step("status bar tapped", system: true)
            // The tap comes from outside, whenever the driver gets to it: wait until the thread is at the top.
            let v = l.scroller.view
            for _ in 0..<160 where v.contentOffset.y > -v.contentInset.top + 1 { try? await Task.sleep(for: .milliseconds(50)) }
            l.expect(v.contentOffset.y <= -v.contentInset.top + 1 && !l.scroller.pinned, "at the top, not pinned")
            await l.step("reply at the top", after: 0.8) { l.otto("lands while you're at the top") }
            await l.step("rest", after: 1.5)
        },
        // Reading up the thread while replies land: the control counts them; tapped, to the first; then home.
        // Three short ones are all in view from the end, so the tap is the way back, pinned; ten aren't, so it stops
        // on the first of them, not pinned.
        "unread": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(700) }
            await l.step("three replies while up", after: 1) { l.otto("first while you read") }
            await l.step("second", after: 0.4) { l.otto("second while you read") }
            await l.step("third", after: 0.4) { l.otto("third while you read, a longer one that wraps onto two lines") }
            let first = l.store.messages.first { $0.text == "first while you read" }?.id.uuidString
            await l.step("tap the control", after: 1.5) {
                l.expect(l.scroller.unread?.count == 3 && l.scroller.unread?.first == first, "the count is three, from the first")
                l.scroller.unreadTapped()
            }
            await l.step("one more", after: 1.5) {
                l.expect(first.map { l.scroller.labVisible($0) } == true, "the first new one in view")
                l.expect(l.scroller.unread == nil, "the count gone")
                l.expect(l.scroller.pinned, "pinned: the first new one is within reach of the end")
                l.otto("and one more")
            }
            await l.step("followed", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "the next one followed") }
            await l.step("scroll up again", after: 0.3) { l.scrollUp(700) }
            for n in 1...10 {
                await l.step("reply \(n) while up", after: n == 1 ? 1 : 0.3) { l.otto("reply \(n) while you read, long enough that it wraps onto a second line") }
            }
            let firstOfTen = l.store.messages.first { $0.text.hasPrefix("reply 1 while") }?.id.uuidString
            await l.step("tap the control again", after: 1.5) {
                l.expect(l.scroller.unread?.count == 10 && l.scroller.unread?.first == firstOfTen, "the count is ten, from the first")
                l.scroller.unreadTapped()
            }
            await l.step("on the first of ten", after: 1.5) {
                l.expect(firstOfTen.map { l.scroller.labVisible($0) } == true, "on the first new one")
                l.expect(l.scroller.unread == nil && !l.scroller.pinned, "the count gone, not pinned")
                l.otto("and one more")
            }
            await l.step("back to the end", after: 1.5) { l.scroller.endTapped() }
            await l.step("at the end", after: 1.2) { l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5 && l.scroller.unread == nil, "at the end, pinned, nothing counted") }
        },
        // A quote or search result: to a row far up, lit; then a reply doesn't pull back down.
        // Through the thread's own path (what a tapped notification sets): lands on the row, lit up, not pinned.
        // Then a jump to a row the thread hasn't laid out yet, made while another is still moving.
        "jump": { l in
            l.store.messages = seed(150)
            @MainActor func row(_ n: Int) -> Message? { l.store.messages.first { $0.text.hasPrefix("\(n) ·") } }
            @MainActor func landed(_ n: Int) { l.expect(row(n).map { l.scroller.labVisible($0.id.uuidString) } == true && !l.scroller.pinned, "on row \(n), not pinned") }
            await l.step("jump to 120", after: 1.5) { l.store.landOn = row(120)?.wireID }
            await l.step("landed", after: 1.2) { landed(120) }
            await l.step("reply after the jump", after: 0.3) { l.otto("a reply while you look at an old one") }
            await l.step("jump to 140, then 30", after: 1.5) { l.store.landOn = row(140)?.wireID }
            await l.step("jump to 30 mid-flight", after: 0.08) { l.store.landOn = row(30)?.wireID }
            await l.step("landed far up", after: 1.5) { landed(30) }
        },
        // Leaves a thread on disk for "open": 40 rows and a photo of yours near the end (its size settles late).
        "seedopen": { l in
            let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 450)).jpegData(withCompressionQuality: 0.8) { ctx in
                UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
            }
            l.store.messages += [Message(from: .me, text: "", image: jpeg, read: true), Message(from: .otto, text: "nice view")]
            try? await Task.sleep(for: .seconds(1))
        },
        // Opened for a notification's message well up the thread: there from the start, lit, not pinned, no travel.
        "openland": { l in
            var sprang = false
            await l.step("opened", after: 0, system: true) {}
            for _ in 0..<90 { if l.scroller.springing { sprang = true }; try? await Task.sleep(for: .milliseconds(16)) }
            let row = l.store.messages.dropLast(15).last?.id.uuidString
            await l.step("landed", after: 0.5) {
                l.expect(!sprang, "no travel")
                l.expect(row.map { l.scroller.labVisible($0) } == true && !l.scroller.pinned, "on its message, not pinned")
            }
            await l.step("reply while there", after: 0.3) { l.otto("lands below the message you opened") }
            await l.step("rest", after: 1.2)
        },
        // Reading just up the thread, the keyboard comes up and goes: the same messages above the composer, the
        // row being read as far above it as before. (The composer can report a few points more height once the
        // keyboard has gone; the thread keeps to what it reports.)
        "keyreading": { l in
            @MainActor func above(_ id: String?) -> CGFloat? {
                id.flatMap { l.scroller.labTop($0) }.map { l.scroller.view.bounds.height - l.scroller.labState.cover - $0 }
            }
            await l.step("scroll up", after: 0.5) { l.scrollUp(150) }
            let held = l.scroller.labAnchor, before = above(held)
            await l.step("keyboard up", after: 1) { l.focus(true) }
            await l.step("keyboard down", after: 1.5) { l.focus(false) }
            await l.step("back", after: 1.5) {
                let now = above(held)
                l.expect(before != nil && now != nil && abs(now! - before!) < 1 && !l.scroller.pinned,
                         "the row being read as far above the composer as before (\(before ?? -1) then \(now ?? -1)), not pinned")
            }
        },
        "open": { l in
            await l.step("opened", after: 0) {}
            try? await Task.sleep(for: .seconds(3))
            l.expect(l.scroller.pinned && abs(l.scroller.distance) < 0.5, "opened at the end, pinned")
        },
        // Still frames for comparing builds: at rest at the end, then 300 pt up the thread (cue "shoot" each time).
        "still": { l in
            await l.step("rest", after: 1) { l.rec.dump("rest"); l.cue("shoot1") }
            await l.step("up 300", after: 3) { l.scrollUp(300) }
            await l.step("up 300 shot", after: 1) { l.rec.dump("up"); l.cue("shoot2") }
            try? await Task.sleep(for: .seconds(3))
        },
        // A long thread: a reply every 0.7 s on top of thousands of messages, for the frame clock.
        "long": { l in
            l.store.messages = seed(3000)
            try? await Task.sleep(for: .seconds(3))
            for i in 0..<10 { await l.step("long reply \(i)", after: 0.7) { l.otto("reply \(i) on a long thread") } }
        },
        // The text size changes while reading up the thread (driven from outside with simctl ui content_size).
        "typesize": { l in
            await l.step("scroll up", after: 0.5) { l.scrollUp(600) }
            await l.step("size up", after: 1) { l.cue("bigger") }
            await l.step("size down", after: 3) { l.cue("smaller") }
            try? await Task.sleep(for: .seconds(3))
        },
    ]
}

/// Every frame of the thread's scroll view, from a display link at the screen's full rate.
@MainActor final class FrameLog: NSObject {
    let name: String
    let scroller: ThreadScroller
    var step = "start"
    /// The system moves the thread in this step (see `Lab.step`).
    var system = false
    private var link: CADisplayLink?
    private var rows: [String] = []
    private var t0: CFTimeInterval = 0
    init(_ name: String, _ scroller: ThreadScroller) { self.name = name; self.scroller = scroller }

    /// One frame, for the invariants checked at the end (`verdict`).
    private struct Frame {
        var t: Double, step: String, watch: String, y: CGFloat, pinned: Bool, touch: Bool, springing: Bool
        var animating: Bool, cover: CGFloat, distance: CGFloat, shown: CGFloat, lab: Int, system: Bool
        var field: CGFloat, newest: CGFloat, pressed: Bool
    }
    private var frames: [Frame] = []
    private var fought0 = 0
    /// What a case asserted along the way (`Lab.expect`), failures only.
    var expected: [String] = []
    /// A row's probe name (its number) from its id, for following the scroller's held row.
    var probeName: (String) -> String? = { _ in nil }

    var view: UIScrollView? { scroller.view.window == nil ? nil : scroller.view }

    /// The composer's text field top in window points, from the presentation tree. Found once, not every frame:
    /// the log itself mustn't cost the frames it measures.
    private weak var field: UITextView?
    private var fieldTop: CGFloat? {
        guard let window = view?.window, let wl = window.layer.presentation() else { return nil }
        if field?.window == nil {
            func walk(_ v: UIView) { if let t = v as? UITextView, t.isEditable, t.window != nil { field = t }; v.subviews.forEach(walk) }
            walk(window)
        }
        guard let f = field, let p = f.layer.presentation() else { return nil }
        return p.convert(p.bounds, to: wl).minY
    }

    /// Where SwiftUI actually drew the probed rows this frame (window points, presentation tree): the newest
    /// row's bottom, and one watched row's top: the one nearest the middle of the screen, kept until it leaves it.
    private var watched: String?
    private func probes() -> (newest: CGFloat, watched: CGFloat) {
        guard let wl = view?.window?.layer else { return (-1, -1) }
        let root = wl.presentation() ?? wl
        func y(_ p: ProbeView) -> CGFloat { let l = p.layer.presentation() ?? p.layer; return l.convert(l.bounds, to: root).minY }
        let all = ProbeView.all.allObjects.filter { $0.window != nil }
        let height = view?.window?.bounds.height ?? 0
        let shown = all.filter { $0.id != "newest" && (0...height).contains(y($0)) }
        // Reading up the thread: the row the scroller holds. Otherwise the probed row nearest the middle, kept
        // until it leaves the screen; none on screen, nothing watched.
        if !scroller.pinned, let a = scroller.labAnchor, let n = probeName(a), shown.contains(where: { $0.id == n }) { watched = n }
        if let w = watched, !shown.contains(where: { $0.id == w }) { watched = nil }
        if watched == nil {
            let mid = (view.map { $0.convert(CGPoint(x: 0, y: $0.bounds.midY), to: nil).y }) ?? 400
            watched = shown.min { abs(y($0) - mid) < abs(y($1) - mid) }?.id
        }
        let newest = all.filter { $0.id == "newest" }.map(y).max() ?? -1
        return (newest, all.first { $0.id == watched }.map(y) ?? -1)
    }

    /// Every probed row's drawn top, by id, to `tmp/scroll-lab-<case>-<tag>.txt`: for comparing two builds' layouts.
    func dump(_ tag: String) {
        guard let wl = view?.window?.layer else { return }
        let root = wl.presentation() ?? wl
        let lines = ProbeView.all.allObjects.filter { $0.window != nil }.map { p -> String in
            let l = p.layer.presentation() ?? p.layer
            return "\(p.id)\t\(l.convert(l.bounds, to: root).minY)"
        }.sorted()
        try? lines.joined(separator: "\n").write(to: FileManager.default.temporaryDirectory.appending(path: "scroll-lab-\(name)-\(tag).txt"), atomically: true, encoding: .utf8)
    }

    func start() {
        t0 = CACurrentMediaTime()
        fought0 = scroller.fought
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let v = view else { return }
        let shown = v.layer.presentation()?.bounds.origin.y ?? v.contentOffset.y
        let i = v.adjustedContentInset
        // Where the composer's field is on screen this frame (its presentation, so mid-animation too), and where the
        // thread's content ends on screen: the gap between them is what a reader sees above the composer.
        let field = fieldTop.map { $0 } ?? -1
        let end = (v.window.map { v.convert(CGPoint(x: 0, y: v.contentSize.height), to: $0).y } ?? 0) + v.contentOffset.y - shown
        let p = probes()
        let st = scroller.labState
        // The hosting view, model and drawn: where UIKit has it against where it is on screen this frame.
        let h = scroller.view.host, hp = h?.layer.presentation()
        let host = String(format: "\t%.2f\t%.2f\t%.2f\t%.2f", h?.frame.minY ?? -1, hp?.frame.minY ?? -1, h?.frame.height ?? -1, hp?.frame.height ?? -1)
        frames.append(Frame(t: l.timestamp - t0, step: step, watch: watched ?? "-", y: p.watched, pinned: scroller.pinned,
                            touch: st.touch || v.isTracking || v.isDecelerating, springing: st.springing,
                            animating: v.layer.animationKeys()?.isEmpty == false, cover: st.cover, distance: scroller.distance,
                            // Away in another app, nobody sees the thread: what it does then isn't checked.
                            shown: shown, lab: scroller.labMoves, system: system || UIApplication.shared.applicationState != .active,
                            field: field, newest: p.newest, pressed: scroller.labPressed))
        rows.append(String(format: "%.4f\t%@\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%d\t%d\t%d\t%.2f\t%.2f\t%.2f\t%@\t%.2f",
                           l.timestamp - t0, step, v.contentOffset.y, shown, v.contentSize.height, v.bounds.height,
                           i.top, i.bottom, v.isTracking ? 1 : 0, v.isDragging ? 1 : 0, v.isDecelerating ? 1 : 0, field, end,
                           p.newest, watched ?? "-", p.watched) + host)
    }

    /// The field's top and the newest row's probe now, in window points (as a frame's row has them).
    var marks: (field: CGFloat, newest: CGFloat) { (fieldTop ?? -1, probes().newest) }

    func stop() {
        link?.invalidate()
        let url = FileManager.default.temporaryDirectory.appending(path: "scroll-lab-\(name).tsv")
        try? (["t\tstep\toffset\tshown\tcontent\tview\ttop\tbottom\ttracking\tdragging\tdecel\tfield\tend\tnewest\twatch\twatched\thosty\thostyshown\thosth\thosthshown"] + rows).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let v = verdict()
        try? v.joined(separator: "\n").write(to: FileManager.default.temporaryDirectory.appending(path: "scroll-lab-\(name)-verdict.txt"), atomically: true, encoding: .utf8)
        print("LAB done \(name) \(rows.count) frames -> \(url.path)"); v.forEach { print("LAB \($0)") }; fflush(stdout)
    }

    /// The position invariants, frame by frame, on the row being watched (where it was drawn):
    /// - held: not pinned, no finger (nor the frame it lifted), nothing of ours or the lab's moving and the cover
    ///   still, the row doesn't move (0.5 pt);
    /// - smooth: no frame moves it more than 8 pt and 3× both neighbouring frames, in distance and in speed (a
    ///   one-frame jump; a slow frame in a Debug build isn't one). Not under Reduce Motion, which moves in one;
    /// - twitch: within a step, the row doesn't leave its place in the content by more than 4 pt and come back;
    /// - settled: each step that ends pinned and at rest ends at the end of the thread (0.5 pt), with the newest
    ///   line clear of the composer's field;
    /// - finger: the scroller made no following move while a finger was on the glass;
    /// - rests: while the lab's finger rests on the thread (it doesn't drag), the row doesn't move (0.5 pt).
    /// The first step ("start", the thread put in place all at once) is setup, not checked.
    private func verdict() -> [String] {
        var bad: [String] = []
        let f = frames
        func speed(_ i: Int) -> CGFloat { (f[i].y - f[i - 1].y) / max(1.0 / 120, f[i].t - f[i - 1].t) }
        // Across steps too: a step's first frame is where its change lands.
        func same(_ i: Int, _ j: Int) -> Bool { j >= 0 && j < f.count && f[j].watch == f[i].watch }
        func sameStep(_ i: Int, _ j: Int) -> Bool { same(i, j) && f[j].step == f[i].step }
        for i in 1..<max(1, f.count) where same(i, i - 1) && f[i].watch != "-" && f[i - 1].step != "start" {
            let d = f[i].y - f[i - 1].y
            // A move can draw a frame after it's made: the finger's last, the lab's own, the spring's landing.
            let lifted = f[i - 1].touch || (i > 1 && f[i - 2].touch)
            let labbed = f[i].lab != f[i - 1].lab || (i > 1 && f[i].lab != f[i - 2].lab)
            // The system's own move (the status bar), or the app away and just back: not ours to judge.
            let system = f[i].system || f[i - 1].system || (i > 1 && f[i - 2].system)
            let still = !f[i].pinned && !f[i].touch && !lifted && !labbed && !system && !f[i].springing && !f[i - 1].springing
                && !f[i].animating && f[i].cover == f[i - 1].cover
            if still, abs(d) > 0.5 { bad.append(String(format: "FAIL held %.2fs [%@] row %@ moved %.1f pt while reading", f[i].t, f[i].step, f[i].watch, d)) }
            if f[i].pressed, f[i - 1].pressed, !system, abs(d) > 0.5 {
                bad.append(String(format: "FAIL rests %.2fs [%@] row %@ moved %.1f pt under a resting finger", f[i].t, f[i].step, f[i].watch, d))
            }
            // A jump is far out of line with both neighbouring frames by distance and by speed: distance alone
            // flags a slow frame in a Debug build, speed alone flags two display links sampled out of step.
            // Not the frame after a slow one either: the spring catches up by the time that passed, as SwiftUI does.
            let afterSlow = f[i - 1].t - f[i - 2 < 0 ? 0 : i - 2].t > 0.034
            if !scroller.reduceMotion, !f[i].touch, !lifted, !labbed, !system, !afterSlow, same(i, i - 2), same(i, i + 1), f[i + 1].lab == f[i].lab, abs(d) > 8,
               abs(d) > 3 * max(abs(f[i - 1].y - f[i - 2].y), abs(f[i + 1].y - f[i].y)),
               abs(speed(i)) > 3 * max(abs(speed(i - 1)), abs(speed(i + 1))) {
                bad.append(String(format: "FAIL smooth %.2fs [%@] row %@ jumped %.1f pt in one frame", f[i].t, f[i].step, f[i].watch, d))
            }
        }
        // Where the row sits in the content (on screen, plus the offset drawn): a dip that springs back is a twitch.
        var start = 0
        for i in 0..<f.count where i + 1 == f.count || !sameStep(i, i + 1) {
            let run = f[start...i].filter { $0.watch != "-" && $0.y >= 0 && $0.step != "start" }
            start = i + 1
            guard let a = run.first, let z = run.last else { continue }
            let c = { (fr: Frame) in fr.y + fr.shown }
            if let far = run.max(by: { abs(c($0) - c(a)) < abs(c($1) - c(a)) }), abs(c(far) - c(a)) > 4, abs(c(z) - c(a)) < 1 {
                bad.append(String(format: "FAIL twitch %.2fs [%@] row %@ left its place by %.1f pt and came back", far.t, a.step, a.watch, c(far) - c(a)))
            }
        }
        for (i, fr) in f.enumerated() where i + 1 == f.count || f[i + 1].step != fr.step {
            if fr.pinned, !fr.touch, !fr.springing, abs(fr.distance) > 0.5 {
                bad.append(String(format: "FAIL settled [%@] ended pinned %.1f pt from the end", fr.step, fr.distance))
            }
            // Clear: pinned and at rest, the newest line ends above the composer's field, not under it.
            if fr.pinned, !fr.touch, !fr.springing, fr.field > 0, fr.newest > 0, fr.newest > fr.field + 0.5 {
                bad.append(String(format: "FAIL clear [%@] the newest line ends %.1f pt under the field", fr.step, fr.newest - fr.field))
            }
        }
        if scroller.fought != fought0 { bad.append("FAIL finger: \(scroller.fought - fought0) following moves under a finger") }
        bad += expected
        return bad.isEmpty ? ["PASS \(name): \(f.count) frames"] : Array(bad.prefix(20))
    }
}

/// A 1 pt UIKit marker the lab hangs on rows, so it can read where they were drawn from the presentation tree.
final class ProbeView: UIView {
    static let all = NSHashTable<ProbeView>.weakObjects()
    var id = ""
}

struct LabProbe: UIViewRepresentable {
    let id: String
    func makeUIView(context: Context) -> ProbeView { let v = ProbeView(); v.isUserInteractionEnabled = false; ProbeView.all.add(v); return v }
    func updateUIView(_ v: ProbeView, context: Context) { v.id = id }
}
#endif

extension View {
    /// The scroll lab's row marker (ScrollLab.swift); nothing at all unless a lab case is running.
    @ViewBuilder func labProbe(_ id: String?, _ edge: Alignment) -> some View {
        #if DEBUG || SCROLLLAB
        // Always the overlay, the marker inside it or not: a row whose probe comes and goes (the newest one) keeps
        // its identity, so the lab doesn't re-insert the very rows it measures.
        overlay(alignment: edge) {
            if let id, !id.isEmpty, ScrollLab.on != nil { LabProbe(id: id).frame(width: 1, height: 1).allowsHitTesting(false) }
        }
        #else
        self
        #endif
    }
}
