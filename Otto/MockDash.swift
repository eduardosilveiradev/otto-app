import Foundation

/// Canned /app/dash/* answers for MockBackend, so every contact-card page has something
/// to show (and to screenshot) without a server. Shapes follow the wire types in Dash.swift.
enum MockDash {
    static func data(_ path: String) -> Data? {
        #if DEBUG
        // `-emptyDash`: every list empty, for the empty states. `-mockCalls`: Otto on a live call.
        if CommandLine.arguments.contains("-emptyDash"), let e = empty[path] { return Data(e.utf8) }
        if path == "calls" { return CommandLine.arguments.contains("-mockCalls") ? Data(calls.utf8) : nil }
        // `-changelog <case>`: one of the log's states (WhatsNew.swift); `none`, an Otto from before the log.
        if path == "changelog", let c = UserDefaults.standard.string(forKey: "changelog") {
            if c == "none" { return nil }
            if let d = DashChangelog.fixture(c) { return d }
        }
        // `-rulesWorst`: the longest label a server might store, a rule used once, one used 1,284 times, one with no dates.
        if path == "rules", CommandLine.arguments.contains("-rulesWorst") {
            return Data(#"""
            {"rules":[
              {"id":"messages:send","label":"sending messages in your name to anyone in your contacts, including the groups other people added you to","created":"2026-11-15T20:05:00Z","uses":1,"lastUsed":"2026-11-16T07:02:00Z"},
              {"id":"apply:diet","label":"memory clean-ups","created":"2025-01-03T09:12:00Z","uses":1284,"lastUsed":"2026-11-16T03:00:00Z"},
              {"id":"x","label":"Überweisungsvorlagen für Aleksandra Wiśniewska-Kowalczyk vorbereiten","created":"not a date"}]}
            """#.utf8)
        }
        // `-healthOff`: no watch (the contact card has no Health row). `-healthWorst`: no sleep, no readings, a
        // long activity name, not synced since Friday. `-healthStale`: the sample, but the watch went quiet.
        if path == "health" {
            let args = CommandLine.arguments
            if args.contains("-healthOff") { return Data(#"{"connected":false}"#.utf8) }
            if args.contains("-healthWorst") { return Data(healthWorst.utf8) }
            if args.contains("-healthStale"), let h = json["health"] {
                return Data(h.replacingOccurrences(of: #""stale":false"#, with: #""stale":true"#).utf8)
            }
        }
        #endif
        if path == "tasks" { return Data(tasks.utf8) }
        if path == "made" { return Data(made.utf8) }
        return json[path].map { Data($0.utf8) }
    }

    /// A moment some hours from now, as the server writes one, and a calendar day some days from it.
    private static func at(_ hours: Double) -> String { Date.now.addingTimeInterval(hours * 3600).formatted(.iso8601) }
    private static func day(_ days: Int) -> String { (Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now).formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }

    /// The tasks Otto works on, invented, one in each state.
    private struct Own { let id: String, title: String, state: String, summary: String; var more = "", page = "" ; var row: String { #"{"id":"\#(id)","kind":"task","title":"\#(title)","state":"\#(state)","summary":"\#(summary)","by":"user","rev":1\#(more)}"# } }
    private static var own: [Own] { [
        Own(id: "t00000001", title: "Hotels near the conference", state: "ready", summary: "Three fit the budget, and all have rooms on the 12th. Which one to book is left for you.",
            more: #","priority":"high","createdAt":"\#(at(-1))","updatedAt":"\#(at(-0.07))""#,
            page: #","goal":"find three quiet hotels near the conference centre, under 120 a night","steps":[{"id":"s1","text":"Read the conference page","result":"It runs 12 to 14 March, at the old harbour"},{"id":"s2","text":"Searched for hotels within a short walk","result":"14 of them, 9 under 120 euro"},{"id":"s3","text":"Checked the 12th to the 14th","result":"One is full, three have rooms"}],"talk":[{"id":"a","who":"user","text":"breakfast matters too","read":true},{"id":"b","who":"task","text":"Noted. Two of the four have it in the price, so those come first."},{"id":"c","who":"task","kind":"result","text":"**Harbour House** is the one I’d take: 104 euro a night with breakfast, eight minutes on foot.\n\n- The Old Mill: 98 euro, 11 minutes\n- Pier 9: 117 euro, 4 minutes"}],"result":"c","links":[{"title":"Harbour House, rooms","url":"https://example.com/harbour-house"}],"files":[{"name":"hotels.md","size":2140}]"#),
        Own(id: "t00000002", title: "Dinner with the running club", state: "ready", summary: "Two places can take nine. It needs the day.",
            more: #","question":{"text":"Friday or Saturday? Both places have a long table on either evening.","options":["Friday","Saturday"]},"updatedAt":"\#(at(-0.2))""#,
            page: #","goal":"find a place for dinner with the running club, nine people","steps":[{"id":"s1","text":"Looked for tables for nine","result":"Two places nearby"}],"talk":[{"id":"a","who":"task","kind":"question","text":"Friday or Saturday? Both places have a long table on either evening."}],"result":"a""#),
        Own(id: "t00000003", title: "Compare the bike insurance offers", state: "working", summary: "Two of five read so far. Theft away from home is where they differ.",
            more: #","now":"Reading a web page","updatedAt":"\#(at(-0.02))""#, page: #","goal":"which bike insurance is worth it for a 1,400 euro bike?","steps":[{"id":"s1","text":"Found five offers for this price","result":"7 to 16 euro a month"}],"talk":[]"#),
        Own(id: "t00000005", title: "A weekend by train", state: "queued", summary: "", more: #","why":"place","updatedAt":"\#(at(-0.03))""#, page: #","goal":"where can we go by train for a weekend in April, under five hours?""#),
        Own(id: "t00000006", title: "What the boiler service costs", state: "stopped", summary: "The fitter answers mail on Mondays. Everything else is ready.",
            more: #","why":"waiting","priority":"low","updatedAt":"\#(at(-26))""#, page: #","goal":"how much is a boiler service with our fitter?","talk":[{"id":"a","who":"task","kind":"blocked","text":"The fitter has to say the price first."}],"result":"a""#),
        Own(id: "t00000007", title: "Library books to give back", state: "resolved", summary: "All four are back.", more: #","updatedAt":"\#(at(-50))""#, page: #","goal":"which library books are due?""#),
    ] }
    /// Sample data has no Mac: a page reads, and nothing can be asked of it.
    static func task(_ id: String?, _ verb: String?, body: [String: String]?) -> TaskAnswer {
        guard body == nil else { return .refused("this is sample data, there’s no Mac to tell") }
        guard let t = own.first(where: { $0.id == id }) else { return .gone }
        return .done(Data(#"{"task":\#(t.row.dropLast())\#(t.page)}}"#.utf8))
    }
    static func taskFile(_ name: String) -> TaskAnswer { .done(Data("# Hotels\n\n- **Harbour House**: 104 euro with breakfast\n- **The Old Mill**: 98 euro\n".utf8)) }

    private static var ideas: String { #"""
        [{"id":"s00000001","title":"Ferries for the island weekend","goal":"compare the ferries to the island for 14 to 16 May","brief":"The weekend is in the calendar and has no way there yet. Two people, one bike. Morning ones are better.","why":"The weekend is in your calendar, and nothing takes you there yet.","expires":"\#(at(160))"},
         {"id":"s00000002","title":"A cheaper phone plan","goal":"see whether a cheaper phone plan has the same coverage","brief":"The provider wrote that the price goes up in February.","why":"Your provider raises its price in February.","from":"mail","expires":"\#(at(110))"}]
        """# }
    private struct Round { let id: String, row: String, does: String, runs: String }
    private static var rounds: [Round] { [
        Round(id: "r1000001", row: #""title":"Morning brief","kind":"time","when":"Every day at 07:30","next":"\#(at(14))","last":{"at":"\#(at(-10))","how":"said"},"canRun":true"#, does: "Look at the calendar, the weather and the open loops, and write the day in a few lines.",
              runs: #"{"id":"a","at":"\#(at(-10))","end":"\#(at(-9.99))","by":"schedule","how":"said","text":"Two meetings, the first at ten. Rain from four, so take the coat."},{"id":"b","at":"\#(at(-34))","end":"\#(at(-33.99))","by":"schedule","how":"said","text":"A quiet day: nothing before lunch."},{"id":"c","at":"\#(at(-58))","end":"\#(at(-58))","by":"schedule","how":"failed"}"#),
        Round(id: "r1000002", row: #""title":"Concert tickets","kind":"time","when":"Every hour","next":"\#(at(0.4))","last":{"at":"\#(at(-0.6))","how":"same"},"canRun":true"#, does: "Look whether tickets for the spring concert are on sale, and say so once they are.",
              runs: #"{"id":"a","at":"\#(at(-5.6))","end":"\#(at(-0.6))","by":"schedule","how":"same","times":6},{"id":"b","at":"\#(at(-7))","end":"\#(at(-7))","by":"user","how":"nothing"}"#),
        Round(id: "r1000003", row: #""title":"Invoices to the folder","kind":"mail","when":"When this comes by mail: an invoice from a supplier","canRun":false"#, does: "Save the invoice in the folder of its month, and say which one it was.", runs: ""),
        Round(id: "r1000004", row: #""title":"Water the plants","kind":"time","when":"Every Monday and Thursday at 18:00","last":{"at":"\#(at(-290))","how":"said"},"paused":true,"canRun":true"#, does: "Remind me to water the plants, the ones on the balcony too.", runs: ""),
    ] }
    static func ask(_ list: String, _ id: String, _ verb: String?) -> TaskAnswer {
        guard verb == nil else { return .refused("this is sample data, there’s no Mac to tell") }
        guard list == "scheduled", let r = rounds.first(where: { $0.id == id }) else { return .gone }
        return .done(Data(#"{"scheduled":{"id":"\#(r.id)",\#(r.row),"does":"\#(r.does)","runs":[\#(r.runs)]}}"#.utf8))
    }

    /// One of each sort, all of it invented.
    private static var tasks: String { """
        {"asOf":"\(at(0))","suggested":\(ideas),"scheduled":[\(rounds.map { #"{"id":"\#($0.id)",\#($0.row)}"# }.joined(separator: ","))],"tasks":[\(own.filter { $0.state != "resolved" }.map(\.row).joined(separator: ","))],"resolved":[\(own.filter { $0.state == "resolved" }.map(\.row).joined(separator: ","))],"running":[
          {"id":"job:j1","kind":"job","state":"working","title":"Add a dark theme to the recipe site","detail":"Running the tests","at":"\(at(-1))","open":{"type":"job","id":"j1"}},
          {"id":"todo:compare","kind":"todo","state":"queued","title":"Compare three boiler service plans","open":{"type":"chat"}}],
         "waiting":[
          {"id":"job:j2","kind":"job","state":"review","title":"Fix the broken links on the recipe site","detail":"Pull request #12","at":"\(at(-3))","open":{"type":"job","id":"j2"}},
          {"id":"loop:l1","kind":"loop","state":"overdue","title":"Send the signed contract","day":"\(day(-2))","open":{"type":"loop","id":"l1"}}],
         "upcoming":[
          {"id":"trigger:t1","kind":"reminder","state":"scheduled","title":"Take the bread out","at":"\(at(2))","open":{"type":"trigger","id":"t1"}},
          {"id":"trigger:t2","kind":"run","state":"scheduled","title":"Look for cheaper flights","at":"\(at(20))","repeats":true,"open":{"type":"trigger","id":"t2"}},
          {"id":"loop:l2","kind":"loop","state":"due","title":"Renew the library card","day":"\(day(3))","reminder":{"id":"t3","at":"\(at(60))"},"open":{"type":"loop","id":"l2"}}],
         "done":[
          {"id":"job:j3","kind":"job","state":"merged","title":"Print view for recipes","detail":"Pull request #11","at":"\(at(-20))","open":{"type":"job","id":"j3"}},
          {"id":"loop:l3","kind":"loop","state":"done","title":"Book the boiler service","at":"\(at(-30))","open":{"type":"loop","id":"l3"}}]}
        """ }
    private static var made: String { """
        {"items":[
          {"id":"file:f1","kind":"file","title":"boiler-plans.pdf","at":"\(at(-2))","size":48213,"open":{"type":"file","id":"f1"}},
          {"id":"page:p1","kind":"page","title":"Weekend in the mountains","at":"\(at(-26))","open":{"type":"url","url":"https://claude.ai/"}},
          {"id":"file:f2","kind":"image","title":"kitchen-plan.png","at":"\(at(-50))","size":812400,"open":{"type":"file","id":"f2"}},
          {"id":"file:f3","kind":"audio","title":"bedtime-story.m4a","at":"\(at(-120))","size":2404100,"open":{"type":"file","id":"f3"}}]}
        """ }

    /// The money screen's combined total without the network: EUR→USD at the ECB rate of 12 Nov 2026.
    static let rates = ECB.Rates(base: "EUR", date: "2026-11-12", rates: ["USD": 1.1081])

    #if DEBUG
    private static let empty: [String: String] = [
        "tasks": #"{"asOf":"2026-11-15T12:00:00Z","tasks":[],"resolved":[],"running":[],"waiting":[],"upcoming":[],"done":[]}"#, "made": #"{"items":[]}"#,
        "loops": #"{"open":[],"plan":{"close":[],"propose":[],"avoidance":[]},"recent":[]}"#,
        "jobs": #"{"jobs":[]}"#, "capabilities": #"{"entries":[]}"#, "triggers": #"{"triggers":[]}"#,
        "calls": #"{"calls":[]}"#, "health": #"{"connected":false}"#, "packages": #"{"packages":[]}"#, "rules": #"{"rules":[]}"#,
        "changelog": #"{"channel":"release","currentVersion":null,"currentName":null,"releases":[],"unreleased":null}"#,
        "trips": #"{"trips":[],"current":null,"problems":{}}"#, "people": #"{"cards":[]}"#,
        "memory": #"{"items":[],"summary":{"text":"","note":"Rewritten nightly from what Otto keeps."},"generatedAt":"2026-11-04T03:00:00Z","graph":{"c":[],"clusters":[]}}"#,
    ]

    /// health.worst.json from the mockup: every number invented.
    private static let healthWorst = """
        {"connected":true,"source":"Garmin","syncedAt":"2026-11-20T23:10:00+01:00","day":"2026-11-20","stale":true,"today":{"sleep":null,"bodyBattery":null,"steps":0,"stepGoal":7500,"restingHr":null,"restingHr7d":56},"lastWorkout":null,
         "days":[
          {"date":"2026-11-07","sleepHours":6.4,"sleepScore":48,"steps":11240,"bodyBattery":[22,44]},
          {"date":"2026-11-08","sleepHours":null,"sleepScore":null,"steps":4310,"bodyBattery":[9,58]},
          {"date":"2026-11-09","sleepHours":6.9,"sleepScore":50,"steps":25480,"bodyBattery":[6,34]},
          {"date":"2026-11-10","sleepHours":13.2,"sleepScore":100,"steps":7480,"bodyBattery":[5,100]},
          {"date":"2026-11-11","sleepHours":7.1,"sleepScore":52,"steps":7215,"bodyBattery":[10,46]},
          {"date":"2026-11-12","sleepHours":9.6,"sleepScore":81,"steps":9340,"bodyBattery":[35,72]},
          {"date":"2026-11-13","sleepHours":9.2,"sleepScore":66,"steps":1420,"bodyBattery":[31,66]},
          {"date":"2026-11-14","sleepHours":5.5,"sleepScore":58,"steps":8010,"bodyBattery":[8,23]},
          {"date":"2026-11-15","sleepHours":6.3,"sleepScore":47,"steps":5630,"bodyBattery":[6,38]},
          {"date":"2026-11-16","sleepHours":6.8,"sleepScore":49,"steps":10760,"bodyBattery":null},
          {"date":"2026-11-17","sleepHours":6.0,"sleepScore":45,"steps":6890,"bodyBattery":[6,35]},
          {"date":"2026-11-18","sleepHours":7.4,"sleepScore":74,"steps":9905,"bodyBattery":[10,48]},
          {"date":"2026-11-19","sleepHours":9.1,"sleepScore":55,"steps":7260,"bodyBattery":[14,51]},
          {"date":"2026-11-20","sleepHours":null,"sleepScore":null,"steps":0,"bodyBattery":null}],
         "activity":[
          {"date":"2026-11-19","label":"Trail run to the lighthouse and back along the old coast road","km":21.1,"minutes":134,"avgHr":171},
          {"date":"2026-11-18","label":"14 walks","km":0.1,"minutes":1,"avgHr":null}]}
        """

    private static var calls: String {
        let now = Date().timeIntervalSince1970 * 1000
        return """
        {"calls":[
          {"id":"c1","to":"+1 555 0142","task":"Book a table for two at 19:30 on Friday","status":"in-progress","seq":6,"createdAt":\(now - 95_000),"startedAt":\(now - 80_000),"endedAt":null,"endedReason":null,"takeover":false,"partial":{"user":"We have a table at"},
           "lines":[{"role":"assistant","text":"Hi, I’m calling to book a table for two this Friday."},{"role":"user","text":"Sure, what time were you thinking?"},{"role":"assistant","text":"Half past seven, if you have it."}]},
          {"id":"c2","to":"+1 555 0199","task":"Ask the bike shop if the repair is ready","status":"ended","seq":4,"createdAt":\(now - 3_000_000),"startedAt":\(now - 2_990_000),"endedAt":\(now - 2_900_000),"endedReason":"customer-ended-call","takeover":false,"partial":{},
           "lines":[{"role":"assistant","text":"Hi, is the blue bike under the name Sam ready?"},{"role":"user","text":"Yes, ready after 4."}]}]}
        """
    }
    #endif

    private static let json: [String: String] = [
        // Invented notes. Nightly: this week's changes on top, then the releases.
        "changelog": """
        {"channel":"nightly","currentVersion":"0.17","currentName":"2026-12-06:0.17",
         "releases":[
          {"name":"2026-12-06:0.17","version":"0.17","date":"2026-12-06","entries":[
            {"kind":"new","text":"Otto tells you when it hits a limit or a hiccup, and again when it’s back.","app":null,"highlight":true},
            {"kind":"new","text":"A warning before the week’s usage runs out, at 80% and at 95%.","app":null,"highlight":true},
            {"kind":"new","text":"Coding jobs appear on their project boards.","app":"Mac","highlight":true},
            {"kind":"fixed","text":"A button tapped while Otto was restarting is no longer lost.","app":null,"highlight":false}]},
          {"name":"2026-11-29:0.16","version":"0.16","date":"2026-11-29","entries":[
            {"kind":"new","text":"Done to-dos clear themselves an hour after you tick them.","app":null,"highlight":true},
            {"kind":"fixed","text":"Reply bubbles stay in order when you catch up.","app":"iPhone","highlight":false},
            {"kind":"fixed","text":"The Mac app can ask for the microphone.","app":"Mac","highlight":false}]}],
         "unreleased":{"name":null,"version":null,"date":null,"entries":[
            {"kind":"new","text":"Voice replies finish in Talk and Siri.","app":"iPhone","highlight":false},
            {"kind":"fixed","text":"Finished jobs stop staying pinned in the sidebar.","app":"Mac","highlight":false},
            {"kind":"fixed","text":"Reminders keep their schedule through edits.","app":null,"highlight":false}]}}
        """,
        "rules": """
        {"rules":[
          {"id":"apply:diet","label":"memory clean-ups","created":"2026-11-03T09:12:00Z","uses":4,"lastUsed":"2026-11-14T03:00:00Z"},
          {"id":"calendar:write","label":"adding events to your calendar","created":"2026-10-28T18:40:00Z","uses":1,"lastUsed":"2026-11-09T08:15:00Z"},
          {"id":"reminders:write","label":"setting reminders","created":"2026-11-15T20:05:00Z","uses":0}]}
        """,
        "loops": """
        {"open":[
          {"id":"l1","text":"Pay electric bill, €112","tags":["money"],"createdAt":"2026-11-01T09:00:00Z","due":"2026-11-07","status":"open"},
          {"id":"l2","text":"Reply to the landlord about the boiler","tags":["home"],"createdAt":"2026-11-02T18:20:00Z","status":"open","deferrals":["2026-11-03","2026-11-04"]},
          {"id":"l3","text":"Waiting on passport renewal","tags":["waiting"],"createdAt":"2026-10-20T10:00:00Z","status":"open"},
          {"id":"l4","text":"Send Marta the slides from Thursday","tags":["work"],"createdAt":"2026-11-03T16:00:00Z","due":"2026-11-05","status":"open"}],
         "plan":{"close":[{"id":"l3","status":"done","reason":"The passport office emailed: ready for pickup."}],
                 "propose":[{"id":"p1","text":"Book the dentist for Tuesday after 16:00","reason":"You asked twice this week."}],
                 "avoidance":[{"id":"l2","text":"Reply to the landlord about the boiler","deferrals":2}]},
         "recent":[{"id":"l9","text":"Renew gym membership","tags":[],"createdAt":"2026-10-28T08:00:00Z","status":"done","closedReason":"Paid on the 2nd","closedBy":"otto","closedAt":"2026-11-02T08:10:00Z"}]}
        """,
        "memory": """
        {"items":[
          {"id":"m1","store":"durable","kind":"preference","scope":"me","name":"coffee-order","description":"Flat white, oat milk. No sugar.","updated":"2026-11-01T08:00:00Z","hits":14,"lastHitDays":1},
          {"id":"m2","store":"durable","kind":"person","scope":"me","name":"marta","description":"Design lead. Prefers Slack to email, mornings.","updated":"2026-10-30T12:00:00Z","hits":9,"lastHitDays":2},
          {"id":"m3","store":"durable","kind":"place","scope":"me","name":"dentist","description":"Studio Bianchi, Via Roma 12. Tuesdays after 16:00.","updated":"2026-10-21T12:00:00Z","hits":3,"lastHitDays":6},
          {"id":"m4","store":"durable","kind":"routine","scope":"me","name":"boiler-service","description":"Every November. Landlord books, you let them in.","updated":"2026-10-12T12:00:00Z","hits":2,"lastHitDays":20},
          {"id":"m5","store":"durable","kind":"fact","scope":"me","name":"office-wifi","description":"Network: Studio-5G. Password in 1Password.","updated":"2026-09-02T12:00:00Z","hits":0,"badge":"never"}],
         "summary":{"text":"You work in design, live in Milan, and keep mornings for deep work. Bills and home admin are where things slip.","note":"Rewritten nightly from what Otto keeps."},
         "generatedAt":"2026-11-04T03:00:00Z",
         "graph":{"c":[0,1,0,2,1],"clusters":[{"id":0,"size":2,"label":"Routines","terms":["morning","coffee"]},{"id":1,"size":2,"label":"Work","terms":["design","marta"]},{"id":2,"size":1,"label":"Home","terms":["boiler"]}]}}
        """,
        "people": """
        {"cards":[
          {"name":"Marta Rossi","relationship":"Design lead","city":"Milan","timezone":"Europe/Rome","org":"Studio","notes":[{"at":"2026-11-03","text":"Wants the slides by Wednesday."}],"inbound":24,"outbound":19,"lastContact":"2026-11-03T16:00:00Z","mentions":[1,3,2,4,6,3,5]},
          {"name":"Luca","relationship":"Landlord","city":"Milan","timezone":"Europe/Rome","notes":[{"at":"2026-11-02","text":"Boiler service, Tuesday morning."}],"inbound":6,"outbound":5,"lastContact":"2026-11-02T18:20:00Z","mentions":[0,1,0,0,2,1,1]},
          {"name":"Sam Lee","relationship":"Friend","city":"New York","timezone":"America/New_York","notes":[],"inbound":11,"outbound":8,"lastContact":"2026-10-29T21:00:00Z","mentions":[2,0,1,1,0,0,1]},
          {"name":"Dr. Bianchi","relationship":"Dentist","city":"Milan","timezone":"Europe/Rome","notes":[],"inbound":1,"outbound":2,"lastContact":"2026-10-21T10:00:00Z","mentions":[0,0,0,1,0,0,0]}]}
        """,
        "money": """
        {"records":[
          {"id":"r1","merchant":"Esselunga","amount":46.80,"currency":"EUR","date":"2026-11-04","category":"Groceries","method":"Apple Pay"},
          {"id":"r2","merchant":"Enel Energia","amount":112.00,"currency":"EUR","date":"2026-11-03","category":"Bills","method":"Bank transfer"},
          {"id":"r3","merchant":"Trenitalia","amount":29.90,"currency":"EUR","date":"2026-11-02","category":"Travel","method":"Apple Pay"},
          {"id":"r4","merchant":"Bar Luce","amount":4.50,"currency":"EUR","date":"2026-11-02","category":"Eating out","method":"Apple Pay","note":"flat white + brioche"},
          {"id":"r5","merchant":"Delta","amount":412.00,"currency":"USD","date":"2026-10-30","category":"Travel","method":"Card"}],
         "byCurrency":[{"currency":"EUR","total":1477.30,"count":42},{"currency":"USD","total":412.00,"count":1}],
         "byMonth":[{"month":"2026-11","totals":[{"currency":"EUR","total":193.20,"count":4}]},{"month":"2026-10","totals":[{"currency":"EUR","total":1284.10,"count":38},{"currency":"USD","total":412.00,"count":1}]}],
         "byCategory":[{"category":"Bills","total":112.00,"count":1},{"category":"Groceries","total":46.80,"count":1},{"category":"Travel","total":29.90,"count":1},{"category":"Eating out","total":4.50,"count":1}],
         "combined":{"currency":"EUR","total":1849.11,"count":43,"approximate":true,"missing":[],"rateDate":"2026-11-12",
          "byMonth":[{"month":"2026-11","total":193.20,"count":4,"approximate":false,"missing":[]},{"month":"2026-10","total":1655.91,"count":39,"approximate":true,"missing":[]}],
          "byCategory":[{"category":"Travel","total":401.71,"count":2,"approximate":true,"missing":[]},{"category":"Bills","total":112.00,"count":1,"approximate":false,"missing":[]},{"category":"Groceries","total":46.80,"count":1,"approximate":false,"missing":[]},{"category":"Eating out","total":4.50,"count":1,"approximate":false,"missing":[]}]}}
        """,
        "trips": """
        {"trips":[{"id":"t1","start":"2026-11-06","end":"2026-11-10","segments":[
            {"kind":"flight","flight":"TA 482","carrier":"TAP","from":"SFO","to":"JFK","depart":{"local":"2026-11-06T09:25","zone":"America/Los_Angeles"},"arrive":{"local":"2026-11-06T17:55","zone":"America/New_York"}},
            {"kind":"hotel","name":"The Jane","city":"New York","checkIn":"2026-11-06","checkOut":"2026-11-10"},
            {"kind":"flight","flight":"DL 410","carrier":"Delta","from":"JFK","to":"SFO","depart":{"local":"2026-11-10T08:00","zone":"America/New_York"},"arrive":{"local":"2026-11-10T11:30","zone":"America/Los_Angeles"}}]}],
         "current":null,"problems":{}}
        """,
        "packages": """
        {"packages":[
          {"id":"k1","carrier":"ups","carrierName":"UPS","tracking":"1Z999AA10123456784","merchant":"Apple","item":"MagSafe charger","status":"out_for_delivery","eta":"2026-11-04","updatedAt":"2026-11-04T07:30:00Z","events":[{"at":"2026-11-04T07:30:00Z","status":"out_for_delivery","text":"Out for delivery"}]},
          {"id":"k2","carrier":"dhl","carrierName":"DHL","merchant":"Zalando","item":"Running shoes","status":"in_transit","eta":"2026-11-07","updatedAt":"2026-11-03T19:00:00Z","events":[]}]}
        """,
        "status": """
        {"rows":[
          {"id":"mcp","label":"MCP server","verdict":"up","at":1793865600,"detail":"Answering, 42 ms"},
          {"id":"triggers","label":"Trigger engine","verdict":"up","at":1793865600,"detail":"5 armed, next in 2 h"},
          {"id":"email","label":"Email scan","verdict":"up","at":1793865600,"detail":"Last scan 4 min ago"},
          {"id":"voice","label":"Voice daemon","verdict":"degraded","at":1793865600,"detail":"Restarted twice today"},
          {"id":"relay","label":"Phone relay","verdict":"off","detail":"Not set up"}],
         "repairs":["03:02 voice daemon restarted (exit 137)"]}
        """,
        "jobs": """
        {"jobs":[
          {"id":"j1","task":"Compare three flat insurance quotes","state":"running","createdAt":"2026-11-11T08:40:00Z","costUsd":0.42},
          {"id":"j2","task":"Summarise the building assembly minutes","state":"queued","createdAt":"2026-11-11T08:10:00Z","notBefore":"2026-11-12T01:00:00Z"},
          {"id":"j3","task":"Find a quieter route to the office","state":"done","createdAt":"2026-11-10T18:00:00Z","costUsd":0.18,"result":"**Take Elm Street.** Two minutes longer, no main road.\\n\\n- 14 min walk\\n- one crossing"},
          {"id":"j4","task":"Check the train strike dates","state":"failed","createdAt":"2026-11-09T19:00:00Z","costUsd":0.05,"error":"The timetable site didn’t answer."}]}
        """,
        "capabilities": """
        {"entries":[
          {"id":"k1","at":"2026-11-10T21:00:00Z","what":"Added a weekly plant-watering reminder","tier":"trigger","origin":"user-message","by":"otto"},
          {"id":"k2","at":"2026-11-08T09:30:00Z","what":"Turned the news digest down to weekly","tier":"trigger","origin":"button-tap","by":"otto","revertedAt":"2026-11-08T10:00:00Z"},
          {"id":"k3","at":"2026-11-05T22:15:00Z","what":"Installed the price-watch recipe for a desk lamp","tier":"recipe","origin":"user-message","by":"otto"}]}
        """,
        "devices": """
        {"devices":[
          {"id":"d1","name":"iPhone","created":"2026-10-01T10:00:00Z","lastUsed":"2026-11-11T08:41:00Z"},
          {"id":"d2","name":"Dashboard","created":"2026-10-12T10:00:00Z","lastUsed":"2026-11-10T19:00:00Z","scope":"write","origin":"https://dash.example.com","ua":"Safari on Mac","expires":"2026-12-12T10:00:00Z"},
          {"id":"d3","name":"Dashboard","created":"2026-09-02T10:00:00Z","lastUsed":"2026-09-20T19:00:00Z","scope":"read","origin":"https://dash.example.com","ua":"Chrome on Windows","expires":"2026-10-02T10:00:00Z"}]}
        """,
        "me": #"{"id":"d1"}"#,
        // health.sample.json from the mockup, with a day of heart rate. Every number invented.
        "health": """
        {"connected":true,"source":"Garmin","syncedAt":"2026-11-22T14:52:00+01:00","day":"2026-11-22","stale":false,"today":{"sleep":{"minutes":462,"score":52,"qualifier":"poor","from":"23:41","to":"07:29","stages":{"deep":82,"light":302,"rem":78,"awake":6},"awakeCount":1,"respiration":12,"spo2":91},"bodyBattery":{"now":33,"high":49,"highAt":"07:10","low":33},"steps":3540,"stepGoal":7500,"restingHr":58,"restingHr7d":56},"lastWorkout":{"date":"2026-09-13","label":"Ride","km":1.6,"minutes":22},
         "days":[
          {"date":"2026-11-09","sleepHours":6.4,"sleepScore":48,"steps":11240,"bodyBattery":[22,44]},
          {"date":"2026-11-10","sleepHours":6.0,"sleepScore":45,"steps":4310,"bodyBattery":[9,58]},
          {"date":"2026-11-11","sleepHours":6.9,"sleepScore":50,"steps":12105,"bodyBattery":[6,34]},
          {"date":"2026-11-12","sleepHours":6.3,"sleepScore":46,"steps":7480,"bodyBattery":[5,40]},
          {"date":"2026-11-13","sleepHours":7.1,"sleepScore":52,"steps":7215,"bodyBattery":[10,46]},
          {"date":"2026-11-14","sleepHours":9.6,"sleepScore":81,"steps":9340,"bodyBattery":[35,72]},
          {"date":"2026-11-15","sleepHours":9.2,"sleepScore":66,"steps":1420,"bodyBattery":[31,66]},
          {"date":"2026-11-16","sleepHours":5.5,"sleepScore":58,"steps":8010,"bodyBattery":[8,23]},
          {"date":"2026-11-17","sleepHours":6.3,"sleepScore":47,"steps":5630,"bodyBattery":[6,38]},
          {"date":"2026-11-18","sleepHours":6.8,"sleepScore":49,"steps":10760,"bodyBattery":[5,26]},
          {"date":"2026-11-19","sleepHours":6.0,"sleepScore":45,"steps":6890,"bodyBattery":[6,35]},
          {"date":"2026-11-20","sleepHours":7.4,"sleepScore":74,"steps":9905,"bodyBattery":[10,48]},
          {"date":"2026-11-21","sleepHours":9.1,"sleepScore":55,"steps":7260,"bodyBattery":[14,51]},
          {"date":"2026-11-22","sleepHours":7.7,"sleepScore":52,"steps":3540,"bodyBattery":[33,49]}],
         "heartRate":[
          [0,56],[10,55],[20,58],[30,56],[40,58],[50,58],[60,57],[70,59],[80,57],[90,59],[100,57],[110,57],[120,59],[130,61],[140,57],
          [150,58],[160,59],[170,61],[180,59],[190,57],[200,60],[210,55],[220,58],[230,55],[240,54],[250,53],[260,54],[270,56],[280,53],[290,54],
          [300,54],[310,53],[320,54],[330,51],[340,51],[350,52],[360,55],[370,54],[380,53],[390,55],[400,55],[410,54],[420,57],[430,57],[440,55],
          [450,82],[460,81],[470,84],[480,82],[490,75],[500,83],[510,71],[520,107],[530,104],[540,67],[550,74],[560,74],[570,71],[580,74],[590,67],
          [600,71],[610,70],[620,70],[630,69],[640,74],[650,76],[660,71],[670,75],[680,69],[690,77],[700,78],[710,83],[720,82],[730,76],[740,78],
          [750,82],[760,75],[770,108],[780,107],[790,84],[800,76],[810,77],[820,78],[830,83],[840,72],[850,76],[860,76],[870,79],[880,77]],
         "activity":[
          {"date":"2026-11-22","label":"1 walk","km":1.1,"minutes":12,"avgHr":98},
          {"date":"2026-11-21","label":"3 walks","km":1.8,"minutes":27,"avgHr":104},
          {"date":"2026-11-20","label":"2 walks","km":2.4,"minutes":29,"avgHr":118},
          {"date":"2026-11-19","label":"1 walk","km":1.3,"minutes":16,"avgHr":121},
          {"date":"2026-11-18","label":"3 walks","km":2.5,"minutes":34,"avgHr":115}]}
        """,
        "memory/item": #"{"body":"Flat white, **oat milk**. No sugar.\n\nOrders it at Bar Luce most mornings."}"#,
        "proactivity": """
        {"stats":[
          {"src":"morning-brief","sent":30,"engaged":21,"silentStreak":0,"lastSent":"2026-11-04T07:57:00Z","lastEngaged":"2026-11-04T08:03:00Z"},
          {"src":"email-scan","sent":18,"engaged":11,"silentStreak":1,"lastSent":"2026-11-04T10:12:00Z"},
          {"src":"bill-reminder","sent":4,"engaged":4,"silentStreak":0,"lastSent":"2026-11-03T09:00:00Z"},
          {"src":"news-digest","sent":9,"engaged":0,"silentStreak":9,"lastSent":"2026-11-04T07:00:00Z"}]}
        """,
    ]
}
