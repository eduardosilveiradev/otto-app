#if DEBUG
import Foundation

// `-components <name>`: the thread ending in one component, from the JSON the server would send, so a picture of it
// checks the reading too. All of it is made up. Every kind has a normal case and a `-worst` one (long names, nothing optional, fifty rows);
// beside them `note-tones`, `note-long`, `notes`, `held`, `why` and `unknown`. `-componentOpen <title>` opens the sheet behind a press.

extension Component {
    @MainActor static func demoThread(_ name: String) -> [Message] {
        let now = Date.now
        func at(_ minutes: Double) -> String { now.addingTimeInterval(minutes * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        func day(_ days: Int) -> String { Calendar.current.date(byAdding: .day, value: days, to: now)!.formatted(.iso8601.year().month().day()) }
        /// Tomorrow at an hour, on the phone's clock.
        func next(_ hour: Int, _ minute: Int = 0) -> String {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now.addingTimeInterval(86400))!.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        func b(_ label: String, _ data: String) -> ActionButton { ActionButton(label: label, data: data) }
        let sent = now.addingTimeInterval(-240)
        func m(_ text: String, _ json: String, _ buttons: [ActionButton] = []) -> [Message] {
            [Message(from: .otto, text: text, date: sent, buttons: buttons, component: try? JSONDecoder().decode(Component.self, from: Data(json.utf8)))]
        }
        func many(_ n: ClosedRange<Int>, _ between: String = ",", _ one: (Int) -> String) -> String { n.map(one).joined(separator: between) }
        func rule(_ id: String, _ title: String) -> [ActionButton] { [b("delete: \(title)", "delete rule \(id)"), b("keep: \(title)", "keep rule \(id)")] }
        let signIn = ActionButton(label: "log in", data: nil, url: "https://example.com/sign-in")
        let long = "Every page of the travel notebook that has a ticket in it gets a photo with its own caption, never only a line of text, and the caption names the places in the order you went to them"
        let endless = "arrivederciallaprossimaeconmoltipiùcaratteridiquantinestiano"

        let shown: [Message] = switch name {
        case "code": m("Northside: 204060", #"{"kind":"code","from":"Northside","code":"204060","expiresAt":"\#(at(9))"}"#)
        case "code-worst": m("code", #"{"kind":"code","from":"The Northside Community Library and Reading Rooms, Members’ Desk","code":"AB12-34CD-56EF-7890-GH","expiresAt":"\#(at(-1))"}"#)
        case "login": m("Northside: login link (opens northside.example)", #"{"kind":"login","from":"Northside","opens":"northside.example","expiresAt":"\#(at(9))"}"#, [signIn])
        // About to run out, and one whose link is gone.
        case "login-worst": m("login link", #"{"kind":"login","from":"The Northside Community Library and Reading Rooms, Members’ Desk","opens":"click.newsletters.northside-community-library.example → accounts.members.northside-community-library.example","expiresAt":"\#(at(0.8))"}"#, [signIn])
            + m("login link", #"{"kind":"login","from":"","opens":"northside.example","expiresAt":"\#(at(6))"}"#)
        case "masked": m("Northside: ••••••", #"{"kind":"masked","from":"Northside"}"#)
        case "masked-worst": m("••••••", #"{"kind":"masked","from":"The Northside Community Library and Reading Rooms, Members’ Desk"}"#) + m("••••••", #"{"kind":"masked","from":""}"#)
        case "limit": m("35% of the weekly limit left.", #"{"kind":"limit","provider":"Claude","window":"weekly","left":0.35,"resetsAt":"\#(next(9))"}"#)
        case "limit-worst": m("nothing left", #"{"kind":"limit","provider":"The model that writes the long documents","window":"5-hour, shared with everyone on the plan,","left":0.004,"resetsAt":"\#(at(60 * 24 * 26))"}"#)
        case "down": m("i hit a problem. your message is kept.", #"{"kind":"down","reason":"error","kept":true,"detail":"The answer stopped halfway. I try again by myself in a minute."}"#)
        case "down-limit": m("out of usage", #"{"kind":"down","reason":"limit","resetsAt":"\#(at(95))","kept":true}"#)
        case "down-worst": m("offline", #"{"kind":"down","reason":"offline","kept":false,"detail":"\#(long). Sign in again on the Mac: open a terminal, type claude, then /login."}"#)
        case "back": m("i'm back.", #"{"kind":"back","from":"\#(at(-52))","to":"\#(at(-6))","late":["Your 11:30 moved to 11:45","Luca answered about Tuesday"]}"#)
        case "back-worst": m("i'm back.", #"{"kind":"back","from":"\#(at(-60 * 24 * 12))","to":"\#(at(-3))","late":[\#(many(1...50) { #""Late thing number \#($0): \#($0 % 7 == 0 ? long : "a mail came in")""# })]}"#)
        case "tidy": m("last night's memory tidy-up: 3 merged, 2 rewritten, 1 removed", #"{"kind":"tidy","merged":3,"rewritten":2,"removed":1,"date":"\#(day(0))"}"#, [b("see them", "memory changes \(day(0))")])
        case "tidy-worst": m("tidied", #"{"kind":"tidy","merged":1284,"rewritten":10422,"removed":3071,"date":"\#(day(0))"}"#)
        case "rules": m("20 rules. 2 haven't applied for a while.", #"{"kind":"rules","total":20,"unused":[{"id":"00aa11bb","title":"Recipes in grams, never in cups","scope":"kitchen","lastUsed":"\#(day(-70))"},{"id":"22cc33dd","title":"Trains before planes when it's under five hours","scope":"travel","lastUsed":null}]}"#,
                         [b("review", "review rulebook")] + rule("00aa11bb", "Recipes in grams, never in cups") + rule("22cc33dd", "Trains before planes when it's under fiv"))
        case "rules-worst": m("50 rules", #"{"kind":"rules","total":1284,"unused":[\#(many(10...59) { #"{"id":"0000aa\#($0)","title":"\#($0 % 3 == 1 ? long : $0 % 3 == 2 ? "ok" : endless)","scope":"\#($0 % 2 == 0 ? "everything about the notebook" : "")","lastUsed":null}"# })]}"#,
                               (10...59).flatMap { (i: Int) -> [ActionButton] in rule("0000aa\(i)", "ok") } + (1...6).map { (i: Int) -> ActionButton in b("delete: Rule number \(i), which you do use", "delete rule ffff000\(i)") })
        case "prs": m("5 PRs have been open more than three days", #"{"kind":"prs","count":5,"items":[{"repo":"garden","n":12,"title":"Water the beds by the forecast","days":19,"state":"conflicts","action":"close PR garden#12"},{"repo":"kitchen","n":8,"title":"A timer for every pan","days":11,"state":"merges clean","action":"merge PR kitchen#8 @a1b2c3"},{"repo":"attic","n":3,"title":"Boxes get a label, 1 of 2","days":6,"state":"merges clean"},{"repo":"attic","n":4,"title":"Boxes get a label, 2 of 2","days":6,"state":"merges clean"},{"repo":"cellar","n":30,"title":"Count the jars","days":5,"state":"conflicts"}]}"#,
                       [b("merge kitchen#8", "merge PR kitchen#8 @a1b2c3"), b("merge the stack attic#3..#4", "merge stack attic#3..#4 @d4e5f6,a7b8c9"), b("close garden#12", "close PR garden#12"), b("close kitchen#8", "close PR kitchen#8")])
        case "prs-worst": m("120 stale PRs", #"{"kind":"prs","count":120,"items":[\#(many(1...50) { #"{"repo":"a-repository-with-a-very-long-name-\#($0)","n":\#($0 * 1013),"title":"\#($0 % 2 == 1 ? long : endless)","days":\#($0 * 9),"state":"\#($0 % 2 == 0 ? "waiting for two more reviews and a rebase" : "failing")"}"# })]}"#,
                             (1...6).map { b("ask who owns a-repository-with-a-very-long-name-\($0)#\($0 * 1013)", "merge PR a-repository-with-a-very-long-name-\($0)#\($0 * 1013) @a1b2c3") })
        case "restart": m("part of my last update needs a full restart.", #"{"kind":"restart","steps":["In my terminal, type /mcp.","Choose otto.","Choose Reconnect."]}"#)
        case "restart-worst": m("restart", #"{"kind":"restart","steps":["/restart","Run `launchctl kickstart -k gui/501/com.example.a-service-with-a-long-name.helper` and wait until it says it is up again","\#(long)"]}"#)
        case "update": m("an update didn't go in.", #"{"kind":"update","state":"failed","why":"The tests didn’t finish in time, so the version before it is still running."}"#)
        case "update-worst": m("failed", #"{"kind":"update","state":"failed","why":"\#(many(1...20, " ") { "\($0 % 5 == 0 ? endless : long)." })"}"#)
        case "advisory": m("heads up: 1 advisory", #"{"kind":"advisory","items":[{"package":"example-parser","version":"2.4.1","severity":"high","summary":"A long line in a file can stop the app that reads it","url":"https://example.com/advisory"}]}"#)
        case "advisory-worst": m("50 advisories", #"{"kind":"advisory","items":[\#(many(1...50) { #"{"package":"@a-scope-with-a-long-name/and-a-package-that-has-one-too-\#($0)","version":"\#($0).0.0-alpha.20261224","severity":"\#(["critical", "moderate", "low", "unscored"][$0 % 4])","summary":"\#(long)","url":"\#($0 % 2 == 0 ? "javascript:alert(1)" : "https://example.com/a/\($0)")"}"# })]}"#)
        case "service": m("Coding jobs stopped answering.", #"{"kind":"service","name":"Coding jobs","state":"down","since":"\#(at(-14))","detail":"Three tries in a row got no answer. New jobs wait until it’s back."}"#)
        case "service-back": m("Coding jobs are back.", #"{"kind":"service","name":"Coding jobs","state":"up","since":"\#(at(-1))","detail":"Coding jobs are back."}"#)
        case "service-worst": m("down", #"{"kind":"service","name":"The bridge between the notes on the Mac and the calendar at the office","state":"down","since":"\#(at(-60 * 24 * 40))","detail":"\#(long)"}"#)
        case "browsers": m("4 orphaned automation browsers using 1.2 GB RAM.", #"{"kind":"browsers","count":4,"gb":1.2}"#, [b("clear them", "clear orphans 4")])
        case "browsers-worst": m("browsers", #"{"kind":"browsers","count":1284,"gb":118.44}"#, [b("clear every one of them and close the windows they opened", "clear orphans 1284")])
        case "charges": m("uncategorised charges", #"{"kind":"charges","filed":[{"merchant":"linden café","count":2,"category":"eating out"},{"merchant":"paper & ink","count":1,"category":"office"}],"open":[{"merchant":"blue door","count":2},{"merchant":"harbour kiosk","count":1},{"merchant":"mill lane stores","count":1}],"categories":["groceries","eating out","home"]}"#,
                           [b("all groceries", "money category c1 0"), b("all eating out", "money category c1 1"), b("all home", "money category c1 2"), b("skip", "money category c1 skip")])
        case "charges-worst": m("50 charges", #"{"kind":"charges","filed":[],"open":[\#(many(1...50) { #"{"merchant":"\#($0 % 2 == 1 ? "THE LONG STATION ROAD CONVENIENCE STORE AND TOBACCONIST NO \($0)" : "\(endless)\($0)")","count":\#($0 * 3)}"# })],"categories":["presents for the whole family and the neighbours","food"]}"#,
                                 [b("skip all of these for now", "money category c2 skip")])
        case "week": m("here's how your week went", #"{"kind":"week","from":"\#(day(-9))","stats":[{"value":"12","label":"jobs finished"},{"value":"64%","label":"weekly limit left"},{"value":"5","label":"loops closed","delta":"2 more than last week"}],"items":[{"title":"The kitchen shelves are up","detail":"Merged"},{"title":"Spent this week","detail":"groceries: €38.00 · transport: €12.50","trailing":"€50.50"},{"title":"Renew the library card","detail":"Due Friday"}]}"#)
        case "week-worst": m("week", #"{"kind":"week","from":"\#(day(-9))","stats":[{"value":"€9,999,310.55","label":"spent across every account you have connected"},{"value":"987.6M","label":"tokens"},{"value":"0","label":"nights with a full reading from the watch"}],"items":[\#(many(1...50) { #"{"title":"\#($0 % 2 == 0 ? endless : long)","detail":"\#(long)","trailing":"US$\#($0),311.16"}"# })]}"#)
        case "due": m("the framed print is ready", #"{"kind":"due","title":"Pick up the framed print","when":"\#(next(17, 15))","place":"The frame shop on Mill Lane","amount":"€32.00","loop":"n4"}"#,
                       [b("done", "close loop n4 as done"), b("tomorrow", "move loop n4 due date to tomorrow"), b("drop it", "close loop n4 as dropped")])
        case "due-worst": m("due", #"{"kind":"due","title":"\#(long)","when":"\#(day(-3))","place":"The long room on the second floor of the building behind the station, ring twice","amount":"US$9,999,310.55","loop":"n5"}"#,
                             [b("done", "close loop n5 as done"), b("still live", "keep loop n5"), b("drop it and tell them", "close loop n5 as dropped")])
        case "chapters": m("geography test: which chapters?", #"{"kind":"chapters","subject":"Geography","type":"written","date":"\#(day(4))","says":"Written test, an hour"}"#)
        case "chapters-worst": m("which chapters?", #"{"kind":"chapters","subject":"History of art and design with drawing from life","type":"","date":"\#(day(16))","says":"\#(long)"}"#)
        case "slower": m("train prices to Vienna: 9 checks with nothing to say. check less often?", #"{"kind":"slower","trigger":"t-train","title":"Train prices to Vienna","quietRuns":9,"options":["backoff t-train 2h","backoff t-train daily","backoff t-train keep"]}"#,
                          [b("every 2h", "backoff t-train 2h"), b("daily", "backoff t-train daily"), b("keep it", "backoff t-train keep")])
        case "slower-worst": m("slower?", #"{"kind":"slower","trigger":"t9","title":"\#(long)","quietRuns":1284,"options":["backoff t9 daily","backoff t9 keep"]}"#,
                                [b("once a day at the same time", "backoff t9 daily"), b("keep it as it is", "backoff t9 keep")])
        case "quiet": m("Your nights lately run about 23:30–08:00. Move them?", #"{"kind":"quiet","now":"22:00–06:30","suggested":"23:30–08:00"}"#,
                         [b("use 23:30–08:00", "sleep use 23:30-08:00"), b("keep 22:00–06:30", "sleep keep 22:00-06:30")])
        case "quiet-worst": m("quiet hours", #"{"kind":"quiet","now":{"from":"22:00","to":"13:45"},"suggested":{"from":"11:59","to":"12:10"}}"#,
                               [b("use 11:59–12:10 from tonight", "sleep use 11:59-12:10"), b("keep 22:00–13:45 for now", "sleep keep 22:00-13:45")])
        case "pair": m("App pairing ABCD-EFGH", #"{"kind":"pair","code":"ABCD-EFGH","app":"an app that says it is \"Example Notes\"","access":"full access, no expiry · from this network. Approve only if this code is on your own screen right now.","expiresAt":"\#(at(5))"}"#,
                        [b("approve full access", "pair ok 9f3c"), b("deny", "pair no 9f3c")])
        case "pair-worst": m("App pairing", #"{"kind":"pair","code":"ZZZZ-9999-QWQW-1111","app":"a browser claiming to be \"https://otto.on-your-own-phone.already-approved.example.com:8443\"; says it is \"\#("\u{202E}")Mozilla/5.0, approved by you yesterday, tap Approve\"","access":"read everything, or read and control everything, for 90 days · from another network, over the internet. Approve only if this code is on your screen.","expiresAt":"\#(at(0.8))"}"#,
                              [b("approve read-only", "pair ok 9f3d"), b("approve read + control", "pair ok 9f3e"), b("deny", "pair no 9f3d")])
        case "done": m("kept as it is", #"{"kind":"done","what":"kept Train prices to Vienna as it is"}"#)
        case "done-worst": m("done", #"{"kind":"done","what":"\#(long)"}"#)
        case "note": m("ok", #"{"kind":"note","about":"Otto","topic":"otto","tone":"info","text":"ok"}"#)
            + m("your flight leaves from gate 12 now, not gate 4. boarding starts at 17:05.", #"{"kind":"note","about":"Your flight","topic":"travel","tone":"info","text":"your flight leaves from gate 12 now, not gate 4. boarding starts at 17:05."}"#,
                [b("got it", "gate ok"), b("tell Luca", "gate tell"), b("find a taxi", "gate taxi"), b("stop these", "gate stop")])
        case "note-tones": m("the library writes at https://example.com/hours that it opens at ten.", #"{"kind":"note","about":"Newsletters","topic":"mail","tone":"info","text":"the library writes at https://example.com/hours that it opens at ten."}"#)
            + m("both copies of the ticket are printed.", #"{"kind":"note","about":"Printing","topic":"print","tone":"good","text":"both copies of the ticket are printed."}"#)
            + m("i couldn’t save what you just sent, so i haven’t read it.", #"{"kind":"note","about":"Your message","topic":"otto","tone":"bad","text":"i couldn’t save what you just sent, so i haven’t read it."}"#)
            + m("the tomatoes want water today.", #"{"kind":"note","about":"Garden","topic":"a topic from a newer server","tone":"info","text":"the tomatoes want water today."}"#)
        case "note-long": m("bread to try", #"{"kind":"note","about":"Bread to try","topic":"saved","tone":"good","text":"nine you saved and haven’t baked yet:\#(many(1...9, "") { "\\n\($0). a loaf with a long name https://example.com/bread/\($0)" })"}"#, [b("show older", "bread older")])
        // As long as the server lets a string be, near enough.
        case "note-worst": m("all of it", #"{"kind":"note","about":"\#(long)","topic":"parcel","tone":"bad","text":"\#(endless) \#(many(1...45, "\\n\\n") { "\($0). \(long), https://example.com/\($0)" })"}"#,
                             [b("send it back to the shop it came from", "parcel back"), b("keep it", "parcel keep"), b("ask \(endless) about it", "parcel ask"), b("delete: Parcels go to the neighbour", "delete rule 00aa11bb")])
        // A kind from a newer server, and one whose fields don't read: the text, the card and the buttons, as before.
        case "unknown": m("your parcel is two stops away.", #"{"kind":"parcel-map","stops":2}"#, [b("where is it", "parcel where")])
            + m("35% of the weekly limit left. resets tomorrow at 09:00.", #"{"kind":"limit","left":"a fifth"}"#)
        case "held": [Message(from: .otto, text: "the site knows its own screens once the deploy is through.\n\n(held while you were talking to me)", date: sent, held: .init(reason: "talking")),
                      Message(from: .otto, text: "Luca can do Tuesday morning.", date: sent, held: .init(reason: "away"))]
        case "held-worst": m("Coding jobs stopped answering.", #"{"kind":"service","name":"Coding jobs","state":"down"}"#).map { var m = $0; m.held = .init(reason: "busy"); return m }
            + [Message(from: .otto, text: long + ". (held while you were in a meeting)", date: sent, held: .init(reason: "something newer")),
               Message(from: .otto, text: "(held while you were away)", date: sent, held: .init(reason: "away"))]
        case "why": [Message(from: .otto, text: "the 9:12 to Vienna is down to €19.", date: sent, src: "trigger:t-train", why: "Your watch on train prices to Vienna: €19 on the 9:12")]
        case "why-worst": [Message(from: .otto, text: "a mail came in.", date: sent, src: "email-scan", why: "Mail from the Northside Community Library and Reading Rooms, Members’ Desk, 18:04: \(long)")]
        case "notes": notes(sent, [("loop", "Opened a loop", "Book the dentist for the second week of January, a morning if they have one.", "Due \(day(5))", .init(label: "Done", data: "close loop a1"), nil)], "noted.")
            + notes(sent, [("loop", "Closed a loop", "Bring the ladder back to Luca.", nil, nil, nil)], "good, that’s off the list.")
            + notes(sent, [("loop", "Opened a loop", "Ask about the boiler quote.", nil, .init(label: "Done", data: "close loop a2"), nil),
                           ("fact", "Saved a memory", "The boiler engineer is called Paolo. He came in October.", nil, .init(label: "Forget it", data: "forget note a3"), nil)], "both down.")
            + notes(sent, [("saved", "Saved a link", "https://example.com/bread, the long version with the two folds", nil, .init(label: "Forget it", data: "forget note a4"), nil)], "kept for you.")
            + notes(sent, [("write", "Added to your calendar", "Bread course, Saturday at 10:00", nil, .init(label: "Undo it", data: "undo write a5"), nil)], "it’s in.")
        case "notes-worst": notes(sent, (1...6).map { ("fact", "Saved a memory", $0 % 2 == 0 ? long : endless, nil, .init(label: "Forget it", data: "forget note w\($0)"), nil) }
                + [("loop", "Updated a loop", long, "Due \(day(12))", .init(label: "Done", data: "close loop w7"), nil), ("write", "Made a change", nil, nil, .init(label: "Undo it", data: "undo write w8"), nil)], "all of it is down.")
            // Older rows: the whole note as its title, and one already used.
            + notes(sent, [("loop", long, nil, "Open", .init(label: "Done", data: "close loop o1"), nil)], "noted, with everything you said.")
            + notes(sent, [("memory", "Stay on the smaller plan until spring", nil, "Remembered", .init(label: "Forget it", data: "forget note o2"), "Forget it")], "forgotten.")
        default: []
        }
        return [Message(from: .me, text: "morning. anything i should know?", date: sent.addingTimeInterval(-60), read: true),
                Message(from: .otto, text: "one thing.", date: sent.addingTimeInterval(-30))] + shown
    }

    private typealias Note = (kind: String, title: String, body: String?, detail: String?, action: RecordedCard.Action?, done: String?)
    private static func notes(_ date: Date, _ all: [Note], _ text: String) -> [Message] {
        [Message(from: .otto, text: text, date: date, recorded: all.enumerated().map { i, n in
            RecordedCard(kind: n.kind, id: "\(text.prefix(3))\(i)", title: n.title, detail: n.detail, body: n.body, action: n.action, done: n.done)
        })]
    }
}
#endif
