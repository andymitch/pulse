import AVFoundation
import FluidAudio
import AppKit
import Foundation

func selfTest() throws {
    defer { try? FileManager.default.removeItem(at: Settings.dir) }
    let dbFile = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-v4db-\(UUID()).db").path
    defer { try? FileManager.default.removeItem(atPath: dbFile) }
    do {
        let old = try DB(path: dbFile)
        try old.exec("""
            CREATE TABLE prs (repo TEXT NOT NULL, number INTEGER NOT NULL, author TEXT NOT NULL, created_at TEXT NOT NULL, merged_at TEXT NOT NULL, additions INTEGER NOT NULL, PRIMARY KEY (repo, number));
            CREATE TABLE issues (id TEXT PRIMARY KEY, identifier TEXT NOT NULL, title TEXT NOT NULL, url TEXT NOT NULL, creator TEXT, assignee TEXT, created_at TEXT NOT NULL, completed_at TEXT);
            CREATE TABLE users (name TEXT PRIMARY KEY, email TEXT NOT NULL);
            DROP TABLE task_marks;
            CREATE TABLE task_marks (id TEXT PRIMARY KEY, done TEXT, later INTEGER NOT NULL DEFAULT 0, removed TEXT);
            INSERT INTO task_marks VALUES ('a', NULL, 1, NULL), ('b', '2026-09-01', 1, NULL);
            """)
        for (n, author, created, merged, adds) in [
            (1, "jane-acme", "2026-09-01T00:00:00Z", "2026-09-01T10:00:00Z", 100),
            (2, "acme-omar", "2026-09-02T00:00:00Z", "2026-09-02T20:00:00Z", 600),
            (3, "jane-acme", "2026-09-30T00:00:00Z", "2026-10-01T04:00:00Z", 50),
            (4, "jane-acme", "2025-01-01T00:00:00Z", "2025-01-02T00:00:00Z", 50),
            (5, "someone", "2026-09-03T00:00:00Z", "2026-09-03T01:00:00Z", 10),
        ] {
            try old.query("INSERT INTO prs VALUES ('r', ?, ?, ?, ?, ?)", [n, author, created, merged, adds])
        }
        try old.query("INSERT INTO users VALUES ('Jane Doe', 'jane@x.com'), ('Omar Reyes', 'omar@x.com'), ('Sam Lee', 'slee@x.com')")
        try old.query("INSERT INTO issues VALUES ('i1', 'i1', '', '', 'kai@x.com', NULL, '2026-09-05T00:00:00Z', '2026-10-02T00:00:00Z')")
        try old.query("INSERT INTO issues VALUES ('i2', 'i2', '', '', NULL, 'Omar Reyes', '2026-09-06T00:00:00Z', NULL)")
    }
    let db = try DB(path: dbFile)
    let moved = try db.query("SELECT count(*) FROM items").first?[0] as? Int
    let left = try db.query("SELECT count(*) FROM sqlite_master WHERE name IN ('prs', 'issues', 'users')").first?[0] as? Int
    check(moved == 7 && left == 0 && db.peopleNames() == ["Jane Doe", "Omar Reyes", "Sam Lee"], "v4's prs, issues and users move into items, people and identities")
    let marks = try db.query("SELECT id FROM task_marks").count
    check(db.marks().done == ["b": "2026-09-01"] && marks == 1, "tasks put off for later come back to their place, keeping other marks")
    try db.identify("github", handle: "omar-gh", name: "Omar R", email: "OMAR@x.com")
    try db.identify("github", handle: "ghost-dev", name: "Ghost", email: nil)
    try db.identify("github", handle: "sam-gh", name: "sam-gh", email: nil)
    let omar = try db.query("SELECT count(DISTINCT person) FROM identities WHERE handle IN ('Omar Reyes', 'omar-gh')").first?[0] as? Int
    check(omar == 1 && db.peopleNames() == ["Ghost", "Jane Doe", "Omar Reyes", "Sam Lee"], "a GitHub login with a Linear user's email is the same person; one without an email is someone new")
    do {
        let team = try DB(path: ":memory:")
        for (name, email) in [("Andrew Mitchell", "andrew@k.com"), ("Drew Osmond", "drew@k.com"), ("Drew Leahy", "dleahy@k.com"), ("nathan@k.com", "nathan@k.com")] {
            try team.identify("linear", handle: name, name: name, email: email)
        }
        for login in ["andrew-klear", "drew-klear", "nathanklear", "bot-x"] { try team.identify("github", handle: login, name: login, email: nil) }
        let pairs = { team.samePersonGuesses().map { "\($0.login)=\($0.name)" } }
        check(pairs() == ["andrew-klear=Andrew Mitchell", "drew-klear=Drew Osmond", "nathanklear=Nathan"],
              "a GitHub login is matched to the Linear person its words start with, preferring their email name, and never by a name inside another word")
        try team.samePerson(team.samePersonGuesses()[1], false)
        check(pairs() == ["andrew-klear=Andrew Mitchell", "drew-klear=Drew Leahy", "nathanklear=Nathan"], "saying no is remembered, and the next likeliest person is asked about")
        try team.samePerson(team.samePersonGuesses()[0], true)
        try team.identify("github", handle: "andrew-klear", name: "andrew-klear", email: nil)
        try team.query("INSERT INTO items (id, connection, kind, identifier, author, assignee, created_at, closed_at) VALUES ('p', 'github', 'pr', 'r#1', 'andrew-klear', NULL, '2026-09-01', '2026-09-02'), ('t', 'linear', 'ticket', 'K-1', NULL, 'Andrew Mitchell', '2026-09-01', '2026-09-02')")
        let joined = try team.trends(since: "2026-01-01"), everyone = try team.query("SELECT count(*) FROM people").first?[0] as? Int
        check(pairs() == ["drew-klear=Drew Leahy", "nathanklear=Nathan"] && team.personName("github", "andrew-klear") == "Andrew Mitchell"
              && joined.prs.map(\.person) == ["Andrew Mitchell"] && joined.completed.map(\.person) == ["Andrew Mitchell"]
              && everyone == 7,
              "a confirmed match joins the accounts into one person, who Trends counts once, and a later sync doesn't split them")
    }
    try db.query("INSERT INTO items (id, connection, kind, identifier, title, created_at) VALUES ('t1', 'linear', 'ticket', 'KLE-12', 'Fix', '2026-09-01'), ('t2', 'linear', 'ticket', 'KLE-3', 'Other', '2026-09-01')")
    try db.query("INSERT INTO items (id, connection, kind, identifier, title, branch, created_at) VALUES ('p1', 'github', 'pr', 'r#10', 'Fix it', 'kle-12-fix-it', '2026-09-02'), ('p2', 'github', 'pr', 'r#11', 'Follow-up (KLE-3)', 'main-fix', '2026-09-02'), ('p3', 'github', 'pr', 'r#12', 'KLE-120 nope', 'x', '2026-09-02')")
    try db.linkItems()
    let links = try db.query("SELECT from_item, to_item, how FROM links ORDER BY to_item").map { $0.compactMap { $0 as? String }.joined(separator: " ") }
    check(links == ["t1 p1 branch", "t2 p2 title"], "Pulse links a PR to the ticket named in its branch or title, and says which rule made the link")
    try db.query("DELETE FROM items WHERE id IN ('t1', 't2', 'p1', 'p2', 'p3')")
    let t = try db.trends(since: "2026-01-01")
    func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok { FileHandle.standardError.write("FAIL line \(line): \(what)\n".data(using: .utf8)!); exit(1) }
    }
    check(t.prs.map(\.person) == ["jane-acme", "acme-omar", "someone", "jane-acme"], "PRs are counted by GitHub login, with no guessing at Linear names")
    let stats = prStats(t.prs.filter { $0.person != "someone" })
    check(stats["2026-09"]?.merged == 2 && stats["2026-10"]?.merged == 1, "merged per month")
    check(abs(stats["2026-09"]!.medianHours - 15) < 1e-6, "median hours")
    check(stats["2026-09"]?.medianAdditions == 350, "median additions")
    check(stats["2026-09"]?.over500 == 1, "over 500")
    check(t.completed.isEmpty, "completed skips missing assignee")
    let started = Date()
    let hung = (try? shell("sleep 30 | cat", timeout: 1)) == nil
    check(hung && Date().timeIntervalSince(started) < 5, "a hung shell command is stopped at its timeout, children included")
    check(prReasons(ci: "SUCCESS", mergeState: "UNKNOWN", decision: nil, unanswered: 0).reasons.isEmpty, "quiet PR is skipped")
    check(prReasons(ci: "SUCCESS", mergeState: "CLEAN", decision: "APPROVED", unanswered: 0).reasons == ["Approved, ready to merge"], "approved")
    check(prReasons(ci: "PENDING", mergeState: "CLEAN", decision: "APPROVED", unanswered: 0).reasons.isEmpty, "approved but CI pending")
    let bad = prReasons(ci: "FAILURE", mergeState: "BEHIND", decision: "APPROVED", unanswered: 2)
    check(bad.failing && bad.reasons == ["CI failing", "2 unanswered threads", "Behind main"], "failing and behind")
    let u = URL(string: "https://x")!
    let merged = mergeTicketsAndPRs([
        ActionItem(id: "KLE-1", kind: .ticket, title: "One", reason: "KLE-1 · In Review", url: u, ticket: "KLE-1", started: true, branch: "kle-1-one", priority: 3, since: Date()),
        ActionItem(id: "KLE-2", kind: .ticket, title: "Two", reason: "KLE-2 · Todo", url: u, ticket: "KLE-2", branch: "kle-2-two", priority: 2, since: Date()),
        ActionItem(id: "pr1", kind: .failing, title: "Fix one", reason: "CI failing", url: u, started: true, branch: "kle-1-one", pr: u, since: Date()),
        ActionItem(id: "pr9", kind: .pr, title: "Loose PR", reason: "Behind main", url: u, started: true, branch: "other", pr: u, since: Date()),
        ActionItem(id: "rev", kind: .review, title: "Their PR", reason: "Review", url: u, pr: u, since: Date()),
    ])
    check(merged.map(\.id) == ["KLE-1", "rev", "pr9", "KLE-2"], "ticket absorbs its PR and takes its urgency")
    check(merged[0].kind == .failing && merged[0].pr == u && merged[0].reason.hasSuffix("CI failing"), "merged ticket carries PR state")
    check(!merged[3].started && merged[3].pr == nil, "todo ticket stays startable")
    let pr = { (n: Int, branch: String, base: String, kind: ActionItem.Kind, reason: String, draft: Bool) in
        ActionItem(id: "p\(n)", kind: kind, title: "PR \(n)", reason: reason, url: u, started: true, branch: branch, pr: u, base: base, draft: draft, since: Date())
    }
    let stack = mergeTicketsAndPRs([
        pr(3, "kle-1359-z", "kle-1358-y", .failing, "CI failing · klear#3", false),
        ActionItem(id: "KLE-1300", kind: .ticket, title: "Entity services", reason: "KLE-1300", url: u, ticket: "KLE-1300", branch: "kle-1300-x", since: Date()),
        pr(1, "kle-1300-x", "main", .followUp, "Draft · klear#1", true),
        pr(9, "other", "main", .followUp, "Waiting on review · klear#9", false),
        pr(2, "kle-1358-y", "kle-1300-x", .followUp, "Draft · klear#2", true),
    ])
    check(closedIssues("Closes #163, closes #10.\nFixes: #5 and fixed #7, resolves #8") == [163, 10, 5, 7, 8]
          && closedIssues("See #4, closes the #9, closes andymitch/other#4, prefix#12, closes #12x").isEmpty, "Pulse reads which issues a PR says it closes")
    let issueURL = { (repo: String, n: Int) in URL(string: "https://github.com/me/\(repo)/issues/\(n)")! }
    let prURL = { (repo: String, n: Int) in URL(string: "https://github.com/me/\(repo)/pull/\(n)")! }
    let closing = mergeTicketsAndPRs([
        githubIssueItem(repo: "pulse", number: 163, title: "Header", url: issueURL("pulse", 163), since: Date()),
        githubIssueItem(repo: "pulse", number: 160, title: "Popover", url: issueURL("pulse", 160), since: Date()),
        ActionItem(id: "x", kind: .followUp, title: "A tidier header", reason: "Draft · pulse#164", url: prURL("pulse", 164), started: true, branch: "tidy-header",
                   pr: prURL("pulse", 164), closes: [160, 163], since: Date()),
        ActionItem(id: "y", kind: .followUp, title: "Elsewhere", reason: "Draft · vellum#9", url: prURL("vellum", 9), started: true, branch: "b",
                   pr: prURL("vellum", 9), closes: [163], since: Date()),
    ])
    check(closing.count == 3 && closing.first { $0.id == "pulse#163" }?.pr == prURL("pulse", 164) && closing.first { $0.id == "pulse#160" }?.pr == nil
          && closing.contains { $0.id == "y" }, "a PR joins the first issue on the list that it says it closes in its own repo, and a PR in another repo doesn't")
    let stackTicket = stack.first { $0.id == "KLE-1300" }
    check(stack.count == 2 && stackTicket?.nested.map(\.id) == ["p1", "p2", "p3"] && stackTicket?.kind == .failing
          && stackTicket?.reason == "KLE-1300 · Stack of 3 PRs · 2 drafts · CI failing · klear#3" && stack.contains { $0.id == "p9" && $0.nested.isEmpty },
          "PRs stacked on each other's branches show as one task under the ticket at the bottom, bottom first, with the stack's most urgent status")
    let sub = { (id: String, parent: String?, days: Double) in
        ActionItem(id: id, kind: .ticket, title: id, reason: id, url: u, ticket: id, branch: "\(id.lowercased())-x", parent: parent, issueID: id, since: Date(timeIntervalSince1970: days * 86400))
    }
    let family = mergeTicketsAndPRs([
        sub("KLE-1406", "KLE-1375", 2), sub("KLE-1375", nil, 0), sub("KLE-1405", "KLE-1375", 1), sub("KLE-1409", "KLE-1406", 3), sub("KLE-1500", "KLE-1499", 0),
        ActionItem(id: "p5", kind: .failing, title: "Helper", reason: "CI failing · klear#5", url: u, started: true, branch: "kle-1405-x", pr: u, since: Date()),
    ])
    let parent = family.first { $0.id == "KLE-1375" }
    check(family.map(\.id).sorted() == ["KLE-1375", "KLE-1500"] && parent?.nested.map(\.id) == ["KLE-1405", "KLE-1406"] && parent?.nested[1].nested.map(\.id) == ["KLE-1409"]
          && parent?.nested[0].pr == u && parent?.kind == .failing && parent?.reason == "KLE-1375 · 2 sub-issues · KLE-1405 · CI failing · klear#5",
          "sub-issues show under their parent, oldest first, with their PRs and the most urgent status, and one whose parent isn't listed stands alone")
    var tree = family
    tree.update("KLE-1409") { $0.started = true }
    check(tree.first { $0.id == "KLE-1375" }?.nested[1].nested[0].started == true, "a nested sub-issue's status can change in place")
    let weeks = try db.trends(since: "2026-09-01", range: .month)
    check(Set(weeks.prs.map(\.bucket)) == ["2026-08-31", "2026-09-28"], "weeks start on Monday")
    check(TrendRange.month.buckets(now: iso.date(from: "2026-10-21T12:00:00Z")!) == ["2026-09-21", "2026-09-28", "2026-10-05", "2026-10-12", "2026-10-19"], "last 5 weeks")
    check(TrendRange.week.buckets(now: iso.date(from: "2026-10-21T12:00:00Z")!).last == "2026-10-21", "last 7 days end today")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let pace = monthPace(db.merged(since: iso.date(from: "2026-09-01T00:00:00Z")!, author: "jane-acme"), now: iso.date(from: "2026-10-03T12:00:00Z")!, calendar: utc)
    check(pace.totals == [1, 1, 1] && pace.days == 31 && db.merged(since: iso.date(from: "2026-10-02T00:00:00Z")!, author: "jane-acme").isEmpty,
          "my month's pace is a running total per day of the PRs I merged this month")
    check(Version("v2")! > Version("1.4.0")!, "major beats minor")
    check(Version("2.0.0-beta.3")! < Version("v2")!, "stable beats its beta")
    check(Version("v2-beta.2")! < Version("v2-beta.10")!, "beta numbers compare as numbers")
    check(Version("v2-beta.1")! > Version("v1.3")!, "a beta of the next major beats the current stable")
    check(!(Version("1.0.0")! < Version("v1")!), "1.0.0 equals v1")
    check(Version("4.0.0-beta.4")! < Version("4-beta.5")!, "old X.Y.Z versions compare with tag-style ones")
    check(Settings.load(Data(#"{"superwhisperFolder": "~/x", "briefingHour": 9}"#.utf8), connections: nil).briefingHour == 9, "old settings Pulse no longer has are ignored, the rest kept")
    let whisper = "com.superduper.superwhisper"
    check(callName(micUsers: [whisper], event: true, meetOpen: false) == nil && callName(micUsers: [whisper], event: false, meetOpen: false) == nil
          && callName(micUsers: [whisper], event: true, meetOpen: true) == nil
          && callName(micUsers: ["com.tinyspeck.slackmacgap.helper"], event: false, meetOpen: false) == "Slack huddle"
          && callName(micUsers: ["com.google.Chrome"], event: false, meetOpen: true) == "Google Meet"
          && callName(micUsers: ["us.zoom.xos"], event: true, meetOpen: false) == "Call" && callName(micUsers: ["us.zoom.xos"], event: false, meetOpen: false) == nil,
          "only a call starts a recording: dictating before a meeting doesn't, a huddle or Meet window does, and a call app does when a meeting is on the calendar")
    let installed = ["app.zen-browser.zen", "company.thebrowser.Browser"]
    check(callName(micUsers: ["app.zen-browser.zen"], event: false, meetOpen: true, apps: installed) == "Google Meet"
          && callName(micUsers: ["company.thebrowser.browser.helper"], event: true, meetOpen: false, apps: installed) == "Call"
          && callName(micUsers: [whisper], event: true, meetOpen: true, apps: installed) == nil,
          "a call in any installed browser starts a recording, whatever its helper's ID looks like")
    var work = Connections(), home = Connections(), quiet = Connections()
    work.slack = .init(workspace: "klear", meetings: true)
    work.google = .init(account: "me@klear.com")
    home.google = .init()
    quiet.slack = .init(workspace: "other")
    let rooms = [("work", work), ("home", home), ("quiet", quiet)]
    check(claimants(.slack(workspace: "klear"), in: rooms) == ["work"] && claimants(.slack(workspace: nil), in: rooms) == ["work"] && claimants(.slack(workspace: "other"), in: rooms).isEmpty
          && claimants(.calendar(account: "ME@klear.com"), in: rooms) == ["work"] && claimants(.calendar(account: "me@gmail.com"), in: rooms) == ["home"]
          && claimants(.calendar(account: nil), in: rooms) == ["work", "home"],
          "a huddle goes to the project recording that workspace, a calendar call to the project with that account or any account, and an unknown Meet could be either")
    let oldSlack = try JSONDecoder().decode(Connections.Slack.self, from: Data(#"{"channels": [{"id": "C1", "name": "eng"}]}"#.utf8))
    check(oldSlack.channels.count == 1 && oldSlack.workspace == "" && !oldSlack.meetings, "a v5-beta.3 Slack connection keeps its channels and doesn't record huddles until asked")
    var off = Settings()
    off.hotkey = .off
    check(Settings.load(try JSONEncoder().encode(off)).hotkey == .off && Settings.load(Data("{}".utf8)).hotkey == .standard, "a turned-off shortcut stays off")
    let key = { (flags: NSEvent.ModifierFlags) in NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40).flatMap(Hotkey.init) }
    check(key([.command, .option])?.label == "⌥⌘K" && key([.command, .option])?.modifiers == 2304 && key([.shift]) == nil, "a shortcut needs a modifier and is labelled in order")
    let w = { (word: String, t: Double) in WordTiming(word: word, startTime: t, endTime: t + 0.3) }
    let lines = transcriptText(mine: [w("Ship", 0), w("it.", 0.4), w("Sounds", 5.2), w("Agreed.", 70)],
                               theirs: [w("Sounds", 5), w("good.", 5.4), w("Next", 61), w("week.", 61.5)],
                               turns: [Turn(speaker: "S7", start: 4.8, end: 6), Turn(speaker: "S2", start: 60.5, end: 62)],
                               me: "Jane", attendees: ["Omar", "Priya"])
    check(lines == "[0:00] Jane: Ship it.\n[0:05] Speaker 1: Sounds good.\n[1:01] Speaker 2: Next week.\n[1:10] Jane: Agreed.", "transcript merges tracks, drops echo, numbers speakers")
    check(transcriptText(mine: [], theirs: [w("Hi", 1)], turns: [], me: "Jane", attendees: ["Omar"]) == "[0:01] Omar: Hi", "one other attendee is named")
    let marked = transcriptText(mine: [], theirs: [w("Ship", 1), w("Friday.", 2), w("Agreed.", 9)], turns: [], me: "Jane", attendees: ["Omar"], marks: [5])
    check(marked == "[0:01] Omar: Ship Friday.\n[0:05] \(markLine)\n[0:09] Omar: Agreed." && spokenWords(marked) == 3, "a marked moment sits in the transcript at its time and isn't counted as speech")
    let take = { (dir: String, start: Double, end: Double?) in
        (folder: URL(fileURLWithPath: "/p/\(dir)/recordings/\(Int(start))"), meeting: Optional(Meeting(title: "T", start: Date(timeIntervalSince1970: start), me: "Jane", attendees: [], end: end.map { Date(timeIntervalSince1970: $0) })))
    }
    let takes = [take("a", 1000, 1030), take("a", 1100, 1200), take("a", 1500, 4000), take("b", 1210, 1300), take("a", 4050, nil)]
    let names = { (groups: [[URL]]) in groups.map { $0.map(\.lastPathComponent) } }
    check(names(captureGroups(takes, now: Date(timeIntervalSince1970: 5000), recording: nil)) == [["1000", "1100"], ["1500", "4050"], ["1210"]]
          && names(captureGroups(takes, now: Date(timeIntervalSince1970: 1250), recording: nil)) == [["1500", "4050"]]
          && names(captureGroups(Array(takes.prefix(2)), now: Date(timeIntervalSince1970: 1400), recording: Date(timeIntervalSince1970: 1290))) == [],
          "captures restarted within two minutes join one meeting, which waits until no restart can follow")
    let cut = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-cut-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: cut, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: cut) }
    let cutAudio = cut.appendingPathComponent("mic.caf")
    try Data().write(to: cutAudio)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1150)], ofItemAtPath: cutAudio.path)
    let crashed = Meeting(title: "T", start: Date(timeIntervalSince1970: 1000), me: "Jane", attendees: [])
    check(ended(crashed, in: cut)?.end == Date(timeIntervalSince1970: 1150) && ended(crashed, in: cut)?.minutes == 2
          && ended(takes[0].meeting, in: cut)?.end == Date(timeIntervalSince1970: 1030),
          "a capture cut off by a crash ends when its audio was last written; a stopped one keeps its end")
    let standup = Meeting(title: "Standup", start: Date(timeIntervalSince1970: 0), me: "Jane", attendees: ["Omar"], minutes: 15)
    let notes = MeetingNotes(title: "Standup", summary: "Talked launch.\nAll good.", decisions: ["Ship Friday"], points: ["Omar: update docs", "Risk: QA time"], speakers: nil)
    let file = URL(fileURLWithPath: "/m/0.md")
    let parsed = parseMeeting(meetingMarkdown(standup, notes: notes, transcript: "[0:01] Jane: # Not a title\n- not a point"), file: file, start: standup.start)
    check(parsed.title == "Standup" && parsed.recorded.hasPrefix("Recorded ") && parsed.summary == notes.summary, "saved meeting keeps title and summary")
    check(parsed.decisions == notes.decisions && parsed.points == notes.points, "saved meeting keeps decisions and points, not the transcript")
    let long = MeetingNotes(title: "Standup", summary: "", decisions: (1...7).map { "**D\($0)** why" }, points: [], speakers: nil)
    check(parseMeeting(meetingMarkdown(standup, notes: long, transcript: ""), file: file, start: standup.start).decisions == Array(long.decisions.prefix(5)), "saved meeting keeps at most 5 decisions")
    let bare = parseMeeting(meetingMarkdown(standup, notes: nil, transcript: "[0:01] Jane: Hi"), file: file, start: standup.start)
    check(bare.title == "Standup" && bare.summary.isEmpty && bare.decisions.isEmpty, "meeting saved without a summary")
    check(bare.people == ["Jane", "Omar"] && parsed.people == ["Jane", "Omar"] && SavedMeeting(file: file, start: standup.start, recorded: "Recorded Nov 3, 2026 at 9:00 AM.").people.isEmpty,
          "summarizing a saved meeting again reads who was there from its recorded line")
    let rate = 16000.0
    let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let tone = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 1600)!
    tone.frameLength = 1600
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-selftest-\(UUID()).caf")
    defer { try? FileManager.default.removeItem(at: audio) }
    let track = try AVAudioFile(forWriting: audio, settings: mono.settings)
    try append(tone, to: track, since: Date())
    try append(tone, to: track, since: Date(timeIntervalSinceNow: -3))
    check((48000...48100).contains(track.length), "a gap in the audio is filled with silence so tracks stay aligned")
    let high = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, frameCapacity: 4800)!
    high.frameLength = 4800
    let converter = AVAudioConverter(from: high.format, to: mono)!
    let converted = (0..<10).compactMap { _ in convert(high, with: converter)?.frameLength }.reduce(0, +)
    check(abs(Int(converted) - 16000) < 300, "mic audio is converted when the input format changes")
    check(spokenWords("[0:26] Andrew Mitchell: Uh") == 1 && spokenWords("[61:02] Jane: Note: ship it\n[61:05] Speaker 1: Sure") == 4, "spoken words skip timestamps and speakers")
    let notice = PulseTask(id: "a", title: "Send the notice", why: "", url: "https://acme.slack.com/archives/C08QBJ75EUB/p1761234567123456", source: "slack")
    let dana = PulseTask(id: "b", title: "Reply to Dana", why: "", url: "message://%3Cm1%3E", source: "mail")
    let taskChanges = try JSONDecoder().decode(TaskChanges.self, from: Data(#"""
        {"add": [{"title": "Ask Jed who gets the notice, then send it", "why": "Jed asked", "url": "https://acme.slack.com/archives/C08QBJ75EUB/p1761234999000100?thread_ts=1761234567.123456&cid=C08QBJ75EUB", "source": "slack"},
                 {"title": "Book the room", "why": "", "url": "message://%3Cm2%3E", "source": "mail"}],
         "update": [{"id": "b", "title": null, "why": "Dana asked again", "url": null, "reply": null}],
         "close": [{"id": "b", "reason": "Answered"}, {"id": "nope", "reason": ""}]}
        """#.utf8))
    let applied = applyTaskChanges(taskChanges, to: [notice, dana], open: ["a", "b"], newID: { "c" })
    check(applied.tasks.map(\.id) == ["a", "b", "c"] && applied.tasks[0].title == "Ask Jed who gets the notice, then send it" && applied.tasks[0].url == notice.url
          && applied.tasks[1].why == "Answered" && applied.closed == ["b"] && applied.tasks[2].title == "Book the room",
          "a new task from the same Slack thread updates the open one, a new link adds a task, and a closed task keeps the reason")
    check(applyTaskChanges(try JSONDecoder().decode(TaskChanges.self, from: Data("{}".utf8)), to: [notice], open: ["a"]).tasks == [notice], "no changes leave the tasks alone")
    let thread = slackThread(URL(string: "https://acme.slack.com/archives/C08QBJ75EUB/p1761234567123456")!)
    let inThread = slackThread(URL(string: "https://acme.slack.com/archives/C08QBJ75EUB/p1761234999000100?thread_ts=1761234567.123456&cid=C08QBJ75EUB")!)
    check(thread?.channel == "C08QBJ75EUB" && thread?.thread == "1761234567.123456" && inThread?.thread == "1761234567.123456" && slackThread(URL(string: "https://x.com/archives/C1/p1761234567123456")!) == nil
          && slackThread(URL(string: "https://acme.slack.com/archives/C1/p1")!) == nil, "Slack links give the channel and thread to reply in, and others are refused")
    check((try? JSONDecoder().decode(Synthesis.self, from: Data(#"{"focus": [], "today": [{"ref": null}], "sources": []}"#.utf8))) != nil, "a briefing from before the task list still loads")
    let archive = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-meetings-\(UUID())")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: archive) }
    let now = Int(Date().timeIntervalSince1970)
    for t in [now - 86400, now - 3600, now - 30 * 86400] { try Data().write(to: archive.appendingPathComponent("\(t).md")) }
    check(meetingTranscripts(in: archive).map { URL(fileURLWithPath: $0).lastPathComponent } == ["\(now - 3600).md", "\(now - 86400).md"], "briefing meetings are newest first and skip old ones")
    let mem = try DB(path: ":memory:")
    let changes = { (json: String) in try applyFacts(try JSONDecoder().decode(FactChanges.self, from: Data(json.utf8)), to: mem, now: iso.date(from: "2026-11-03T12:00:00Z")!) }
    let slack = #""sources": [{"id": 1, "kind": "slack", "url": "https://x.slack.com/archives/C1/p1", "title": "Maya in #eng"}, {"id": 2, "kind": "doc", "url": "javascript:alert(1)", "title": "Bad"}]"#
    let fact = { (subject: String, text: String, observed: String, extra: String) in
        #"{"subject": {"kind": "ticket", "name": "\#(subject)", "aliases": ["Invite teammates"]}, "kind": "status", "text": "\#(text)", "observed": "\#(observed)", "sources": [1]\#(extra)}"#
    }
    check(try changes("{\(slack), \"add\": [\(fact("KLE-1", "Invites are in review", "2026-11-01", ""))]}") == FactCounts(added: 1), "a new fact is added with its subject and source")
    check(try changes("{\(slack), \"add\": [\(fact("invite teammates", "Invites are in review", "2026-11-02", ""))]}") == FactCounts(confirmed: 1), "the same fact under a subject alias confirms it instead of adding it again")
    check(try changes("{\(slack), \"add\": [\(fact("KLE-1", "Invites merged", "2026-11-03", ", \"supersedes\": [1]"))]}") == FactCounts(added: 1, superseded: 1), "a newer fact supersedes the old one")
    check(try changes("{\(slack), \"add\": [\(fact("KLE-1", "Invites are blocked", "2026-10-20", ", \"supersedes\": [2]"))]}") == FactCounts(added: 1), "an older fact can't supersede a newer one")
    check(try currentFacts(mem).map { $0["text"] as? String } == ["Invites merged"], "only the newest fact is current")
    check(try changes("{\(slack), \"add\": [\(fact("KLE-2", "Uncited", "2026-11-03", "").replacingOccurrences(of: "[1]", with: "[2]")), \(fact("KLE-2", "Soon", "2027-01-01", "").replacingOccurrences(of: "status", with: "rumor"))], \"confirm\": [{\"id\": 1, \"sources\": [1]}]}") == FactCounts(),
          "facts without a real source or a known kind, and confirmations of superseded facts, are skipped")
    let future = try changes("{\(slack), \"add\": [\(fact("KLE-3", "Due Friday", "2027-01-01", ""))]}")
    let dated = try mem.query("SELECT observed_at FROM facts WHERE text = 'Due Friday'")[0][0] as? String
    check(future == FactCounts(added: 1) && dated == "2026-11-03", "a fact dated in the future is dated today, and a shared alias doesn't merge two tickets")
    let counts = try mem.query("SELECT (SELECT count(*) FROM subjects), (SELECT count(*) FROM sources)")[0]
    check(counts[0] as? Int == 2 && counts[1] as? Int == 1, "subjects and sources are reused")
    let texts = { (facts: [[String: Any]]) in facts.map { $0["text"] as? String ?? "" } }
    let secret = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-secret-\(UUID())")
    defer { try? FileManager.default.removeItem(at: secret) }
    try writePrivate(Data("one".utf8), to: secret)
    try writePrivate(Data("two".utf8), to: secret)
    let mode = (try FileManager.default.attributesOfItem(atPath: secret.path)[.posixPermissions] as? Int) ?? 0
    let saved = try String(contentsOf: secret, encoding: .utf8)
    check(mode == 0o600 && saved == "two", "the Linear key file is readable only by its owner, and saving again replaces it")
    let state = FileManager.default.temporaryDirectory.appendingPathComponent("slack-state-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: state) }
    try Data(#"{"workspaces": {"T02ABC": {"domain": "acme", "name": "Acme"}}}"#.utf8).write(to: state)
    check(slackWorkspaces(state: state).map(\.domain) == ["acme"] && slackWorkspaces(state: state).first?.name == "Acme", "Pulse reads the signed-in Slack workspaces")
    let deep = slackDeepLink(URL(string: "https://acme.slack.com/archives/C08QBJ75EUB/p1793817031868429?thread_ts=1793810000.000100&cid=C08QBJ75EUB")!, state: state)
    check(deep?.absoluteString == "slack://channel?team=T02ABC&id=C08QBJ75EUB&message=1793817031.868429&thread_ts=1793810000.000100"
          && slackDeepLink(URL(string: "https://other.slack.com/archives/C1/p1793817031868429")!, state: state) == nil,
          "a Slack message link opens at that message in the Slack app, and other workspaces fall back to the browser")
    let slackLink = URL(string: "https://acme.slack.com/archives/C1/p1")!, linearLink = URL(string: "https://linear.app/acme/review/fix-it")!
    check(sourceKind(slackLink, given: "session") == "slack" && sourceKind(linearLink, given: "doc") == "linear" && sourceKind(URL(fileURLWithPath: "/x/Pulse/sessions/pi-1.md"), given: "doc") == "session"
          && sourceKind(URL(string: "message://%3Ca%3E")!, given: "doc") == "mail", "a source's kind comes from its link, whatever the agent called it")
    check(sourceTitle("https://acme.slack.com/archives/C1/p1", url: slackLink) == "Slack message" && sourceTitle("", url: linearLink) == "Linear review"
          && sourceTitle("Standup", url: slackLink) == "Standup" && sourceTitle("https://x.slack.com/a", url: URL(fileURLWithPath: "/x/Pulse/sessions/pi-1.md")) == "pi session",
          "a source titled with a bare link gets a readable name")
    let real = try DB(path: ":memory:")
    try real.identify("linear", handle: "Jane Doe", name: "Jane Doe", email: "jane@x.com")
    try real.set(["Requests v1", "MCP v2"], "linear_projects")
    let linked = try realSubject(kind: "project", names: ["requests V1"], in: real), made = try realSubject(kind: "project", names: ["Pulse"], in: real)
    let stranger = try realSubject(kind: "person", names: ["Maya"], in: real), teammate = try realSubject(kind: "person", names: ["jane doe"], in: real)
    let titled = try realSubject(kind: "topic", names: ["Invite teammates", "KLE-9"], in: real)
    check(linked.kind == "project" && linked.names[0] == "Requests v1", "a project subject takes the Linear project's own name")
    check(made.kind == "topic" && stranger.kind == "topic" && teammate.kind == "person" && teammate.names[0] == "Jane Doe", "only Linear projects and teammates are projects and people; anything else is a topic")
    check(titled.kind == "ticket" && titled.names == ["KLE-9", "Invite teammates"], "a subject with a ticket ID is that ticket, named by the ID")
    try real.query("INSERT INTO subjects (kind, name, aliases) VALUES ('project', 'Pulse', '[]'), ('topic', 'mcp v2', '[]'), ('ticket', 'Ship invites', '[\"KLE-4\"]'), ('ticket', 'KLE-5', '[\"Requests v1\"]')")
    try fixSubjects(real)
    check(try real.query("SELECT kind || ':' || name FROM subjects ORDER BY id").compactMap { $0[0] as? String } == ["topic:Pulse", "project:MCP v2", "ticket:KLE-4", "project:Requests v1"],
          "existing subjects are fixed up to real projects, tickets and topics, and a project name wins over a ticket ID")
    let invites = try searchFacts(mem, query: "invite")
    check(texts(invites) == ["Due Friday", "Invites merged"] && (invites[1]["replaces"] as? [[String: Any]])?.count == 2, "search finds current facts by word stem or subject alias, with what they replaced")
    let replaced = (try searchFacts(mem, query: "invites are"), try searchFacts(mem, query: "invites are", superseded: true))
    check(replaced.0.isEmpty && texts(replaced.1) == ["Invites are in review", "Invites are blocked"], "replaced facts are only returned when asked for, newest first")
    check(texts(try searchFacts(mem, query: "KLE-3")) == ["Due Friday"], "search matches a subject name")
    check(texts(try searchFacts(mem, since: "2026-11-03")) == ["Due Friday", "Invites merged"], "search since a date lists what changed")
    check(texts(try searchFacts(mem, query: "\"merged* (")) == ["Invites merged"], "search treats quotes, stars and brackets in the query as plain words")
    let ticket = try subjectFacts(mem, name: "invite teammates") as? [String: Any]
    check(ticket?["name"] as? String == "KLE-1" && (ticket?["current"] as? [Any])?.count == 1 && (ticket?["history"] as? [Any])?.count == 2, "a subject by alias shows current facts and history")
    check((try subjectFacts(mem, name: nil) as? [[String: Any]])?.map { $0["name"] as? String } == ["KLE-1", "KLE-3"], "subjects list most recently active first, then by name")
    let noted = { (subject: String, text: String, replaces: Int) in
        try applyFacts(FactChanges(sources: nil, add: [FactChanges.Add(subject: FactChanges.Subject(kind: "ticket", name: subject, aliases: nil), kind: "status", text: text,
                                                                      observed: "2026-11-03", sources: [], supersedes: [replaces])], confirm: nil),
                       to: mem, now: iso.date(from: "2026-11-03T12:00:00Z")!, origin: "agent")
    }
    let agentAdded = try noted("KLE-1", "Invites shipped to everyone", 2)
    let stillCurrent = texts(try searchFacts(mem, query: "invites")).contains("Invites merged")
    check(agentAdded == FactCounts(added: 1) && stillCurrent, "an agent's fact needs no source and doesn't replace a confirmed one yet")
    check(try doubtedFacts(mem).isEmpty, "a briefing's replacements and agents' notes don't ask me anything")
    let picked = try factsFor(question: "When is KLE-3 due?", in: mem).map { $0["text"] as? String ?? "" }
    let worded = try factsFor(question: "What about the invites?", in: mem).map { $0["text"] as? String ?? "" }
    let filler = try factsFor(question: "what is the", in: mem)
    check(picked.first == "Due Friday" && worded.contains("Invites merged") && !worded.contains("Invites are in review") && filler.isEmpty,
          "a question gets the current facts about the subjects it names and the words it uses, not replaced facts or filler words")
    let bySubjectWord = try factsFor(question: "What's the teammates deadline?", in: mem).map { $0["text"] as? String ?? "" }
    check(Set(bySubjectWord).isSuperset(of: ["Due Friday", "Invites merged"]), "a question finds facts whose subject shares one of its words, even when the fact's text doesn't")
    check(withoutCitations("[2] Chad owns it [1, 3].") == "Chad owns it." && withoutCitations("See [the doc](https://x).") == "See [the doc](https://x).", "on-device answers drop citation numbers but keep links")
    check(linkLabel("PR #1490", kind: "github") == "#1490" && linkLabel("PR #1490", kind: "slack") == "PR #1490" && linkLabel("KLE-630", kind: "linear") == "KLE-630", "GitHub links in answers read as #123")
    let codemode = #"{"type":"tool_execution_start","toolName":"codemode","args":{"code":"const a = await tools.mcp__pulse__search({ query: 'allianz' });\nconst b = await tools.mcp__linear__list_issues({ query: \"allianz credit\" });"}}"#
    check(agentEvents(codemode) == [.step("Checking what Pulse knows"), .step("Looking in Linear for \"allianz\"")], "pi codemode calls read as the services they look in")
    check(agentEvents(#"{"type":"tool_execution_start","toolName":"codemode","args":{"code":"await tools.mcp__pulse__lookup({ query: 'invites' })"}}"#) == [.step("Looking in Linear and GitHub for \"invites\"")]
          && agentEvents(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__pulse__fetch","input":{"url":"https://x"}}]}}"#) == [.step("Looking in Linear and GitHub")],
          "Pulse's live lookup and fetch read as looking in Linear and GitHub")
    check(agentEvents(#"{"type":"tool_execution_start","toolName":"bash","args":{"command":"gh pr view 1502"}}"#) == [.step("Looking in GitHub")]
          && agentEvents(#"{"type":"tool_execution_start","toolName":"read","args":{"path":"/x"}}"#).isEmpty, "gh commands are GitHub, and plain file reads aren't shown")
    check(agentEvents(#"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"Checking the "}}"#) == [.thought("Checking the ")], "pi reasoning streams as thought")
    check(agentEvents(#"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Look in Slack"},{"type":"tool_use","name":"mcp__slack__search","input":{"query":"refresh"}}]}}"#)
          == [.thought("Look in Slack "), .step("Looking in Slack for \"refresh\"")], "Claude Code events read the same way")
    check(streaming("pi -p --no-session @'/x'") == "pi --mode json -p --no-session @'/x'" && streaming("claude -p \"$(cat x)\"").hasPrefix("claude --output-format stream-json --verbose -p")
          && streaming("my-agent {prompt}") == "my-agent {prompt}", "pi and Claude Code run with streaming output, other commands as they are")
    check(lookedIn(["Checking what Pulse knows", "Looking in Linear for \"a\"", "Looking in Slack", "Looking in Linear"]) == "Looked in Pulse, Linear and Slack", "the steps fold into where it looked")
    check(latestThought("I should check Linear. Then look at the Slack thread for the cause") == "Then look at the Slack thread for the cause", "the latest line of reasoning is shown")
    let unconfirmed = { try mem.query("SELECT id FROM facts WHERE status = 'unconfirmed' AND superseded_by IS NULL").compactMap { $0[0] as? Int } }
    let note = try unconfirmed()[0]
    try confirmFact(mem, id: note, text: "Invites shipped to all workspaces")
    let afterConfirm = (try searchFacts(mem, query: "workspaces"), try searchFacts(mem, query: "invites"), try unconfirmed())
    check(texts(afterConfirm.0) == ["Invites shipped to all workspaces"] && !texts(afterConfirm.1).contains("Invites merged") && afterConfirm.2.isEmpty,
          "confirming with an edit saves the new text, finds it in search, and replaces the old fact")
    try rejectFact(mem, id: note)
    let afterReject = (try searchFacts(mem, query: "invites"), try searchFacts(mem, query: "workspaces", superseded: true))
    check(texts(afterReject.0).contains("Invites merged") && afterReject.1.isEmpty, "rejecting a fact hides it and makes what it replaced current again")
    _ = try noted("KLE-3", "Due next Friday", 4)
    let checked = try changes("{\(slack), \"confirm\": [{\"id\": \(try unconfirmed()[0]), \"sources\": [1]}]}")
    let due = try searchFacts(mem, query: "KLE-3")
    check(checked == FactCounts(confirmed: 1) && texts(due) == ["Due next Friday"], "a briefing run confirming an agent's fact applies what it replaces")
    let dueID = due[0]["id"] as! Int
    _ = try changes("{\(slack), \"add\": [\(fact("KLE-3", "Due in December", "2026-11-03", ", \"supersedes\": [\(dueID)], \"doubt\": \"Maya and the ticket give different dates\""))]}")
    let unsure = try doubtedFacts(mem)
    check(texts(try searchFacts(mem, query: "KLE-3")) == ["Due in December", "Due next Friday"] && texts(unsure) == ["Due in December"]
          && unsure[0]["doubt"] as? String == "Maya and the ticket give different dates" && (unsure[0]["replaces"] as? [[String: Any]])?.first?["id"] as? Int == dueID,
          "a fact the briefing is unsure of asks me, with its reason and what it would replace, and replaces nothing yet")
    try confirmFact(mem, id: unsure[0]["id"] as! Int)
    let settled = (try searchFacts(mem, query: "KLE-3"), try doubtedFacts(mem))
    check(texts(settled.0) == ["Due in December"] && settled.1.isEmpty, "confirming it applies the replacement and stops asking")
    _ = try changes("{\"doubt\": [{\"id\": \(unsure[0]["id"] as! Int), \"reason\": \"A new thread says Friday again\"}, {\"id\": \(dueID), \"reason\": \"replaced\"}]}")
    check(texts(try doubtedFacts(mem)) == ["Due in December"], "the briefing can flag a known current fact, but not a replaced one")
    let piLog = [
        #"{"type":"session","cwd":"/code/app","timestamp":"2026-11-03T10:00:00Z"}"#,
        #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"Ship the invite flow"}]}}"#,
        #"{"type":"message","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"Done, PR #9 is open."},{"type":"toolCall","name":"bash"}]}}"#,
        #"{"type":"message","message":{"role":"toolResult","content":[{"type":"text","text":"tool output"}]}}"#,
        #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"Keep the flag on for now"}]}}"#,
    ].joined(separator: "\n")
    let claudeLog = [
        #"{"type":"user","cwd":"/code/api","message":{"role":"user","content":"Fix the retry bug"}}"#,
        #"{"type":"user","isSidechain":true,"message":{"role":"user","content":"subagent prompt"}}"#,
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"output"}]}}"#,
        #"{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>"}}"#,
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Fixed in #12."},{"type":"tool_use","name":"Edit"}]}}"#,
        #"{"type":"user","message":{"role":"user","content":"Thanks, merge it"}}"#,
    ].joined(separator: "\n")
    let pi = sessionTurns(Data(piLog.utf8)), claude = sessionTurns(Data(claudeLog.utf8))
    check(pi.cwd == "/code/app" && pi.turns == [SessionTurn(you: true, text: "Ship the invite flow"), SessionTurn(you: false, text: "Done, PR #9 is open."), SessionTurn(you: true, text: "Keep the flag on for now")],
          "a pi session keeps what was said, without thinking, tool calls or tool output")
    check(claude.cwd == "/code/api" && claude.turns.map(\.text) == ["Fix the retry bug", "Fixed in #12.", "Thanks, merge it"], "a Claude Code session skips subagents, tool results and slash commands")
    let at = iso.date(from: "2026-11-03T10:00:00Z")!
    check(sessionDigest(tool: "pi", cwd: nil, start: at, end: at, turns: [SessionTurn(you: true, text: "One shot")]) == nil, "a session with one message from me isn't worth a digest")
    let chatty = (1...60).map { SessionTurn(you: $0 % 2 == 1, text: "turn \($0) " + String(repeating: "x", count: 1000)) }
    let digest = sessionDigest(tool: "pi", cwd: "/code/app", start: at, end: at, turns: chatty) ?? ""
    check(digest.hasPrefix("# turn 1 x") && digest.contains("turn 60 ") && !digest.contains("turn 2 ") && digest.contains("earlier messages left out") && digest.count < 42_000,
          "a long session keeps its first message and the latest ones under the cap")
    let roots = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-sessions-\(UUID())")
    defer { try? FileManager.default.removeItem(at: roots) }
    let project = roots.appendingPathComponent("pi/--code-app--"), digests = roots.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let log = { (name: String, body: String, ago: Double) throws in
        let url = project.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: url.path)
    }
    try log("old.jsonl", piLog, 3 * 3600)
    try log("new.jsonl", piLog.replacingOccurrences(of: "invite flow", with: "billing page"), 3600)
    try log("live.jsonl", piLog, 60)
    try log("oneshot.jsonl", #"{"type":"message","message":{"role":"user","content":"Just once"}}"#, 3600)
    let lookalike = roots.appendingPathComponent("pi/--code-application--")
    try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)
    try piLog.replacingOccurrences(of: "/code/app", with: "/code/application").write(to: lookalike.appendingPathComponent("other.jsonl"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: lookalike.appendingPathComponent("other.jsonl").path)
    try FileManager.default.createDirectory(at: digests, withIntermediateDirectories: true)
    try "# Résumé\n\npi session in /Users/me, 2026-11-01T00:00:00Z to 2026-11-01T01:00:00Z.\n".write(to: digests.appendingPathComponent("pi-personal.md"), atomically: true, encoding: .utf8)
    let found = digestSessions(into: digests, folders: ["/code/app"], roots: [("pi", roots.appendingPathComponent("pi"))])
    check(found.map { URL(fileURLWithPath: $0).lastPathComponent } == ["pi-new.md", "pi-old.md"], "finished sessions in the repo get digests, newest first; live and one-message sessions don't")
    check(!FileManager.default.fileExists(atPath: digests.appendingPathComponent("pi-other.md").path) && !FileManager.default.fileExists(atPath: digests.appendingPathComponent("pi-personal.md").path),
          "sessions outside the repo, even in a folder with a similar name, aren't digested, and old digests from outside it are deleted")
    check(digestSessions(into: digests, folders: [], roots: [("pi", roots.appendingPathComponent("pi"))]).isEmpty, "without a repo in Settings, no sessions are used")
    try log("old.jsonl", piLog.replacingOccurrences(of: "invite flow", with: "invite page"), 1800)
    let again = digestSessions(into: digests, folders: ["/code/app/"], roots: [("pi", roots.appendingPathComponent("pi"))])
    let refreshed = try String(contentsOfFile: again[0], encoding: .utf8)
    check(again.first.map { URL(fileURLWithPath: $0).lastPathComponent } == "pi-old.md" && refreshed.contains("invite page"),
          "a session picked up again gets a fresh digest")
    let savedSettings = settings
    settings.connections = Connections()
    settings.connections.github = .init()
    let githubOnly = synthesisPrompt(output: "o", today: "Tuesday", me: "Jane", transcripts: [], mail: nil, candidates: [], facts: "f.json", factsOutput: "n.json", tasks: "t.json", tasksOutput: "u.json", since: nil, gathered: "s.json")
    check(!githubOnly.contains("Linear") && !githubOnly.contains("Slack") && githubOnly.contains("open work right now, from GitHub.") && githubOnly.contains("Gather, using your Pulse (fetch and lookup) tools")
          && githubOnly.contains("What's new in the last 14 days in GitHub (issue and PR threads"),
          "a project with only GitHub gets a briefing prompt that never mentions Linear or Slack")
    settings.connections.linear = .init()
    settings.connections.slack = .init()
    let prompt = { (since: String?) in synthesisPrompt(output: "o", today: "Tuesday", me: "Jane", transcripts: [], mail: nil, candidates: [], facts: "f.json", factsOutput: "n.json", tasks: "t.json", tasksOutput: "u.json", since: since, gathered: "s.json") }
    let later = prompt("2026-11-03T22:00:00Z"), first = prompt(nil)
    settings = savedSettings
    check(later.contains("What's new since 2026-11-03T22:00:00Z in Linear") && later.contains("gathered by Pulse into s.json") && later.contains("Pulse's fetch tool")
          && later.contains("gather only what's new") && !later.contains("in the last 14 days") && first.contains("What's new in the last 14 days in Linear") && later.range(of: "u.json")!.lowerBound < later.range(of: "n.json")!.lowerBound && later.range(of: "n.json")!.lowerBound < later.range(of: "to o with")!.lowerBound,
          "after a run the briefing reads only what's new, a first run reads 14 days, and tasks are written first, then memory, then the briefing")
    let withSlack = synthesisPrompt(output: "o", today: "Tuesday", me: "Jane", transcripts: [], mail: nil, candidates: [], facts: "f.json", factsOutput: "n.json", tasks: "t.json", tasksOutput: "u.json", since: nil, gathered: "s.json", slack: "Jane Doe",
                                    connections: { var c = Connections(); c.slack = .init(); return c }())
    check(withSlack.contains("Jane is Slack \"Jane Doe\"") && withSlack.contains("in Slack (new messages in Jane's channels") && !withSlack.contains("Slack tools") && !withSlack.contains("fetch"),
          "Slack reaches the briefing in the gathered file, and a Slack-only briefing needs no tools of its own")
    let slackFile = { (json: String) in try? checkSlack(Data(json.utf8), workspace: "acme") }
    let slackFound = slackFile(#"{"workspace": "acme", "user": "Jane Doe", "reached": true, "error": null, "items": [{"title": "Omar in #launch", "url": "https://acme.slack.com/archives/C08QBJ75EUB/p1761234999000100?thread_ts=1761234567.123456&cid=C08QBJ75EUB", "author": "Omar", "date": "2026-11-03", "text": "Omar (2026-11-03 09:00): Ship it?"}, {"title": "Elsewhere", "url": "https://other.slack.com/archives/C1/p1", "text": "x"}]}"#)
    let mismatch = { () -> SlackError? in do { _ = try checkSlack(Data(#"{"workspace": "other", "reached": true, "items": []}"#.utf8), workspace: "acme"); return nil } catch { return error as? SlackError } }()
    check(slackFound?.user == "Jane Doe" && slackFound?.items.map(\.url) == ["https://acme.slack.com/archives/C08QBJ75EUB/p1761234567123456"] && slackFound?.items.first?.kind == "slack"
          && slackFile(#"{"workspace": "acme", "reached": false, "error": "no Slack tools", "items": []}"#) == nil && slackFile("nope") == nil && (try? checkSlack(nil, workspace: "")) == nil
          && mismatch?.retry == false && mismatch?.description.contains("signed in to other") == true
          && (try? checkSlack(Data(#"{"workspace": "acme.slack.com", "reached": true, "items": []}"#.utf8), workspace: ""))?.items.isEmpty == true,
          "Pulse keeps only the agent's Slack messages from the project's workspace, and says why when Slack wasn't reached or is the wrong workspace")
    check(slackGatherPrompt(output: "s", slack: .init(workspace: "acme"), since: nil, me: "Jane").contains("Only use the acme workspace") && slackGatherPrompt(output: "s", slack: .init(), since: nil, me: "Jane").contains("12 busiest channels"),
          "the Slack gathering prompt names the project's workspace and channels")
    let d = "2026-11-03"
    check(withoutOwnDate("On 2026-11-03 Drew Osmond opened PR #2047.", d) == "Drew Osmond opened PR #2047."
          && withoutOwnDate("As of 2026-11-03 document unification met 9 of 10 criteria.", d) == "Document unification met 9 of 10 criteria."
          && withoutOwnDate("Change orders are plain requests (decided 2026-11-03).", d) == "Change orders are plain requests."
          && withoutOwnDate("Jason said to skip auto-close, on 2026-11-03.", d) == "Jason said to skip auto-close.",
          "a fact's own date is left out of its text, since it's shown beside it")
    let short = { (day: String) in (try? Date(day, strategy: localDay))?.formatted(Calendar.current.component(.year, from: try! Date(day, strategy: localDay)) == Calendar.current.component(.year, from: Date()) ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year()) ?? day }
    check(withoutOwnDate("On 2026-11-02 Abe reported a gap.", d) == "On \(short("2026-11-02")) Abe reported a gap." && withoutOwnDate("Open as of 2026-11-03: who owns it.", d) == "Open as of \(short(d)): who owns it."
          && withoutOwnDate("Requests had not reached prod as of 2026-11-03, so launch moved to Monday 2026-11-09.", d) == "Requests had not reached prod, so launch moved to Monday \(short("2026-11-09")).",
          "other dates stay but read as short dates, and the fact's own date is dropped mid-sentence too")
    let wed = try Date("2026-11-04", strategy: localDay).addingTimeInterval(12 * 3600)
    let oct20 = try Date("2026-10-20", strategy: localDay).formatted(.dateTime.month(.abbreviated).day())
    check(friendlyDay("2026-11-04", now: wed) == "Today" && friendlyDay("2026-11-03", now: wed) == "Yesterday" && friendlyDay("2026-11-01", now: wed) == "Sunday"
          && friendlyDay("2026-10-20", now: wed) == oct20,
          "dates read as today, yesterday, a weekday this week, or a short date")
    let session = taskPrompt(PulseTask(id: "T-1", title: "Follow up with Jed", why: "He asked twice", url: "https://x/1", source: "slack", reply: "On it"))
    check(session.hasPrefix("Help me get this task done: Follow up with Jed") && session.contains("Why: He asked twice") && session.contains("Link: https://x/1")
          && session.contains("Suggested reply:\nOn it") && session.contains("id T-1") && session.contains("update_task"),
          "a task session's prompt gives the agent the task, why, link and reply, and asks it to mark the task done in Pulse")
    try MainActor.assumeIsolated {
        let store = Store(db: try DB(path: ":memory:"), dir: FileManager.default.temporaryDirectory.appendingPathComponent("pulse-selftest-\(UUID())"))
        store.selected = ["jane-acme"]
        store.metric = .closed
        check(store.selected.isEmpty, "switching the Trends chart resets the people filter, since PRs and tickets list different people")
        store.today = (1...8).map { ActionItem(id: "T\($0)", kind: .ticket, title: "T\($0)", reason: "", url: URL(string: "https://x")!, since: Date()) }
        store.remove("T2")
        check(store.checklist.map(\.id) == ["T1", "T3", "T4", "T5", "T6", "T7", "T8"], "all open work is listed and a removed item drops out")
        store.restoreRemoved()
        check(store.checklist.map(\.id).starts(with: ["T1", "T2"]), "restoring brings removed items back")
        store.toggleDone("T3")
        check(store.doneThisWeek.isEmpty, "nothing is logged before a successful fetch")
        store.fetchedOK = true
        store.recordDone()
        check(store.doneThisWeek.map(\.id) == ["T3"] && store.earlierThisWeek.isEmpty, "checking an item off logs it for the week, but it stays in the checklist")
        check(Store(db: store.db, dir: store.dir).doneThisWeek.map(\.id) == ["T3"], "the week's done list survives a restart")
        store.toggleDone("T3")
        check(store.doneThisWeek.isEmpty, "unchecking it takes it back out")
        store.doneThisWeek = [DoneItem(id: "old", title: "Old", url: URL(string: "https://x")!, source: "", day: "2000-01-03"),
                              DoneItem(id: "T4", title: "T4", url: URL(string: "https://x")!, source: "", day: "2000-01-03")]
        store.recordDone()
        check(store.earlierThisWeek.map(\.id) == ["old"], "earlier days show unless the item is back on the list")
        store.doneThisWeek = []
        let now = iso.string(from: Date()), lastWeek = iso.string(from: thisMonday.addingTimeInterval(-3600))
        for (id, who, closed) in [("K-9", "Me", now), ("K-8", "Me", lastWeek), ("K-7", "Someone", now), ("T5", "Me", now)] {
            try store.db.query("INSERT INTO items (id, connection, kind, identifier, title, url, assignee, created_at, closed_at) VALUES (?, 'linear', 'ticket', ?, ?, 'https://x', ?, ?, ?)", [id, id, id, who, closed, closed])
        }
        store.me = "Me"
        store.recordDone()
        check(store.doneThisWeek.map(\.id) == ["K-9"] && store.doneThisWeek[0].day == Date().formatted(localDay),
              "a ticket of mine closed in Linear this week is logged as done, even though it's no longer in my open work")
        store.me = nil
        store.doneThisWeek = []
        store.applyTasks(try JSONDecoder().decode(TaskChanges.self, from: Data(#"{"add": [{"title": "Reply to Dana", "why": "", "url": "message://%3Cm1%3E", "source": "mail"}, {"title": "Send the notice", "why": "", "url": "https://x/1", "source": "slack"}]}"#.utf8)))
        check(store.checklist.map(\.item.title) == ["T1", "T2", "T3", "T4", "T5", "T6", "T7", "T8", "Reply to Dana", "Send the notice"], "the briefing's tasks join the list after tickets and PRs")
        let danaID = store.tasks[0].id
        store.applyTasks(try JSONDecoder().decode(TaskChanges.self, from: Data(#"{"close": [{"id": "\#(danaID)", "reason": "Answered"}]}"#.utf8)))
        check(store.checklist.first { $0.id == danaID }?.done == true && store.openTasks.map(\.title) == ["Send the notice"] && store.doneThisWeek.map(\.id) == [danaID],
              "a task the briefing closes is done and logged for the week")
        check(Store(db: store.db, dir: store.dir).tasks.count == 2, "tasks survive a restart")
        store.addTask("  ")
        store.addTask(" Water the plants ")
        let mine = store.tasks.last!
        check(store.tasks.count == 3 && store.checklist.last?.item.title == "Water the plants" && store.checklist.last?.item.url == noLink
              && Store(db: store.db, dir: store.dir).tasks.last?.title == "Water the plants" && !taskPrompt(mine).contains("Link:"),
              "a task typed by hand is listed straight away without a link, survives a restart, and a blank one isn't added")
        store.remove(mine.id)
        check(!store.checklist.contains { $0.id == mine.id }, "a task typed by hand can be removed")
        try store.db.deleteTasks([mine.id])
        store.reloadDay()
        try store.db.saveTask(PulseTask(id: "from-agent", title: "Follow up with Jed", why: "", url: "https://x/3", source: "agent"))
        store.applyTasks(try JSONDecoder().decode(TaskChanges.self, from: Data(#"{"add": [{"title": "Book the room", "why": "", "url": "https://x/4", "source": "mail"}]}"#.utf8)))
        check(store.openTasks.map(\.title) == ["Send the notice", "Follow up with Jed", "Book the room"], "a task an agent adds while the app is open isn't lost when the briefing adds its own")
        try store.db.deleteTasks(["from-agent", store.tasks.last!.id])
        store.reloadDay()
        try store.db.mark(danaID, done: "2000-01-03")
        let monday = Store(db: store.db, dir: store.dir)
        check(monday.tasks.map(\.title) == ["Send the notice"] && monday.doneIDs.isEmpty, "a new week clears tasks done the week before")
        let state = { (type: String) in WorkflowState(id: type, name: type, type: type, color: "#000000", position: 0) }
        let url = URL(string: "https://x")!
        store.today = [ActionItem(id: "K-1", kind: .ticket, title: "", reason: "", url: url, state: state("unstarted"), since: Date()),
                       ActionItem(id: "K-2", kind: .ticket, title: "", reason: "", url: url, state: state("started"), since: Date()),
                       ActionItem(id: "PR", kind: .review, title: "", reason: "", url: url, pr: url, since: Date()),
                       ActionItem(id: "N", kind: .notification, title: "", reason: "", url: url, since: Date())]
        check(store.toDoCount == 4, "the menu bar counts everything open except Linear tickets that are in progress or in review")
    }
    let v4 = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-v4-\(UUID())")
    defer { try? FileManager.default.removeItem(at: v4) }
    try FileManager.default.createDirectory(at: v4.appendingPathComponent("meetings"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: v4.appendingPathComponent("Voice"), withIntermediateDirectories: true)
    try Data(#"{"githubOrg": "acmecorp", "repoPath": "~/code/acme", "briefingHour": 6}"#.utf8).write(to: v4.appendingPathComponent("settings.json"))
    try DB(path: v4.appendingPathComponent("pulse.db").path).setMeta("linear_workspace", "acme")
    try Data("meeting".utf8).write(to: v4.appendingPathComponent("meetings/1.md"))
    try Project.migrate(v4, legacyLinearKey: { Data("lin_key".utf8) })
    let acme = Project(id: "acme", root: v4)
    let global = Settings.load(try? Data(contentsOf: v4.appendingPathComponent("settings.json")), connections: acme.connections)
    let raw = String(decoding: (try? Data(contentsOf: v4.appendingPathComponent("settings.json"))) ?? Data(), as: UTF8.self)
    let movedWorkspace = try DB(path: acme.db.path).meta("linear_workspace")
    check(Project.all(in: v4) == [acme] && acme.name == "Acme" && movedWorkspace == "acme"
          && FileManager.default.fileExists(atPath: acme.dir.appendingPathComponent("meetings/1.md").path)
          && (try? String(contentsOf: acme.dir.appendingPathComponent("linear-key"), encoding: .utf8)) == "lin_key"
          && FileManager.default.fileExists(atPath: v4.appendingPathComponent("Voice").path),
          "a v4 folder becomes a project named after its Linear workspace, with its data, meetings and Linear key, and the voice models stay shared")
    check(global.githubOrg == "acmecorp" && global.briefingHour == 6 && global.defaultProject == "acme" && !raw.contains("githubOrg"),
          "source settings move into the project, and the rest stay global with the project as the default")
    check((try? DB(path: v4.appendingPathComponent("pulse.db").path)) == nil, "an older Pulse can't open the moved database and start empty")
    check(acme.connections.github?.org == "acmecorp" && acme.connections.code?.repos == ["~/code/acme"] && acme.connections.linear != nil
          && acme.connections.slack != nil && acme.connections.mail == nil && acme.fields?["githubOrg"] == nil,
          "the project's settings become connections: GitHub, Code, Linear for the saved key, Slack as it was on, and no Mail")
    let beta2Code = try JSONDecoder().decode(Connections.Code.self, from: Data(#"{"repo": "~/dev/klear", "worktrees": "~/w"}"#.utf8))
    let beta2Encoded = String(decoding: try JSONEncoder().encode(beta2Code), as: UTF8.self)
    check(beta2Code.repos == ["~/dev/klear"] && beta2Code.worktrees == "~/w" && beta2Encoded.contains("\"repos\"") && !beta2Encoded.contains("\"repo\""),
          "a v5-beta.2 Code connection's one repo becomes its list of repos")
    check(githubSlug("git@github.com:KlearBusiness/core-infrastructure.git") == "klearbusiness/core-infrastructure" && githubSlug("https://github.com/klearbusiness/klear.git") == "klearbusiness/klear" && githubSlug("https://github.com/acme/web") == "acme/web"
          && githubSlug("https://github.com/acme/web/pull/12") == "acme/web" && githubSlug("https://gitlab.com/acme/web") == nil, "a GitHub remote or link names its repo")
    check(terminals.map(appName).contains("Terminal") && !terminals.map(appName).contains("TextEdit") && !terminals.map(appName).contains("Xcode"),
          "the terminal list has the apps that run shell scripts, not the editors that open them")
    let oldGitHub = try JSONDecoder().decode(Connections.GitHub.self, from: Data(#"{"account": "me", "org": "acme", "monthlyPRTarget": 30}"#.utf8))
    check(oldGitHub.org == "acme" && oldGitHub.monthlyPRTarget == 30 && oldGitHub.repos.isEmpty && oldGitHub.issues == .off && oldGitHub.scope == "org:acme"
          && Connections.GitHub(account: "me", org: "acme", repos: ["me/pulse", "me/vellum"]).scope == "repo:me/pulse repo:me/vellum" && Connections.GitHub().scope == "",
          "a v5-beta.2 GitHub connection keeps its org, and named repos replace the org in what Pulse reads")
    let issue = githubIssueItem(repo: "pulse", number: 139, title: "Start a session: for a task!", url: URL(string: "https://github.com/me/pulse/issues/139")!, since: Date())
    let issuePR = ActionItem(id: "https://github.com/me/pulse/pull/140", kind: .followUp, title: "Sessions", reason: "Waiting on review", url: URL(string: "https://github.com/me/pulse/pull/140")!,
                             started: true, branch: issue.branch, pr: URL(string: "https://github.com/me/pulse/pull/140")!, since: Date())
    let joined = mergeTicketsAndPRs([issue, issuePR])
    check(issue.id == "pulse#139" && issue.ticket == "pulse-139" && issue.branch == "pulse-139-start-a-session-for-a-task" && issue.issueID == nil
          && joined.count == 1 && joined[0].started && joined[0].pr != nil, "a GitHub issue is a ticket with its own branch, and the PR on that branch joins it")
    try db.query("INSERT INTO items (id, connection, kind, identifier, title, url, assignee, created_at, closed_at) VALUES ('gi', 'github', 'ticket', 'pulse#7', 'Done issue', 'https://x', 'me-gh', ?, ?), ('gl', 'linear', 'ticket', 'KLE-7', 'Done ticket', 'https://y', 'Me', ?, ?)",
                 [iso.string(from: Date()), iso.string(from: Date()), iso.string(from: Date()), iso.string(from: Date())])
    check(db.closedTickets(since: thisMonday, assignees: ["Me", "me-gh"]).map(\.id) == ["pulse#7", "KLE-7"] && db.closedTickets(since: thisMonday, assignees: ["me-gh"]).map(\.id) == ["pulse#7"],
          "Done counts tickets closed this week from Linear and GitHub, by my name in each")
    try db.query("DELETE FROM items WHERE id IN ('gi', 'gl')")
    let repos = ["/r/klear", "/r/infra"], slugs = ["/r/klear": "k/klear", "/r/infra": "k/infra"]
    let pick = { (pr: String?, branch: String?, chosen: [String: String]) in
        pickRepo(pr: pr.flatMap(URL.init), branch: branch, ticket: "KLE-1", repos: repos, slugs: slugs, branches: ["kle-1-x": "/r/infra"], chosen: chosen)
    }
    check(pick("https://github.com/k/infra/pull/3", nil, ["KLE-1": "/r/klear"]) == "/r/infra" && pick(nil, "kle-1-x", ["KLE-1": "/r/klear"]) == "/r/infra"
          && pick(nil, "other", ["KLE-1": "/r/infra"]) == "/r/infra" && pick(nil, nil, [:]) == "/r/klear" && pick(nil, nil, ["KLE-1": "/gone"]) == "/r/klear",
          "a ticket starts in its PR's repo, else the repo with its branch, else the one picked for it, else the first")
    let beta1 = Project(id: "beta1", root: v4)
    try FileManager.default.createDirectory(at: beta1.dir, withIntermediateDirectories: true)
    try Data(#"{"name": "Beta", "githubAccount": "me", "githubOrg": "", "repoPath": "", "slack": false, "mail": true, "mailDays": 5}"#.utf8).write(to: beta1.file)
    let beta1Connections = beta1.connections
    try beta1.save(beta1Connections)
    check(beta1Connections.github?.account == "me" && beta1Connections.code == nil && beta1Connections.linear == nil && beta1Connections.slack == nil && beta1Connections.mail?.days == 5
          && beta1.connections == beta1Connections && beta1.name == "Beta" && beta1.fields?["mailDays"] == nil,
          "a v5-beta.1 project's flat settings become connections, and saving drops the old keys and keeps the name")
    try FileManager.default.removeItem(at: beta1.dir)
    let side = try Project.create("Pulse app", in: v4), twin = try Project.create("Pulse  App!", in: v4)
    try side.rename("  Pulse  ")
    check(side.id == "pulse-app" && twin.id == "pulse-app-2" && side.name == "Pulse" && side.connections == Connections() && Project.all(in: v4).map(\.id) == ["acme", "pulse-app", "pulse-app-2"],
          "a new project gets a unique id from its name and starts with no connections, and renaming keeps the id")
    try FileManager.default.removeItem(at: side.dir)
    try FileManager.default.removeItem(at: twin.dir)
    try Project.migrate(v4)
    check(Project.all(in: v4) == [acme] && Project.resolve(in: v4)?.id == "acme" && Project.resolve(in: v4, asked: "nope") == nil
          && Project.resolve(in: v4, folder: expand("~/code/acme/web")) == acme && Project.resolve(in: v4, asked: "acme", folder: "/elsewhere") == acme,
          "migrating twice does nothing, and a project is found by name, by the folder an agent works in, or as the default")
    let mcpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-mcp-\(UUID())")
    defer { try? FileManager.default.removeItem(at: mcpRoot) }
    let mcpProject = Project(id: "test", root: mcpRoot), mcpDir = mcpProject.dir
    try FileManager.default.createDirectory(at: mcpDir.appendingPathComponent("meetings"), withIntermediateDirectories: true)
    try Data(#"{"name": "Test"}"#.utf8).write(to: mcpProject.file)
    try meetingMarkdown(standup, notes: notes, transcript: "[0:01] Jane: One\n[0:02] Omar: Two\n[0:03] Jane: Three")
        .write(to: mcpDir.appendingPathComponent("meetings/0.md"), atomically: true, encoding: .utf8)
    try JSONEncoder().encode(Synthesis(focus: [], sources: [])).write(to: mcpDir.appendingPathComponent("synthesis.json"))
    let mcpDB = try DB(path: mcpDir.appendingPathComponent("pulse.db").path)
    try mcpDB.saveTask(dana)
    try mcpDB.saveTask(PulseTask(id: "T-1", title: "Ship it", why: "", url: "https://x/2", source: "slack"))
    try mcpDB.mark(dana.id, done: Date().formatted(localDay))
    let call = { (name: String, args: [String: Any]) -> Any? in
        let result = mcpResponse(["id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]], root: mcpRoot, project: mcpProject)?["result"] as? [String: Any]
        let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }
    check(((mcpResponse(["id": 1, "method": "tools/list"], root: mcpRoot, project: mcpProject)?["result"] as? [String: Any])?["tools"] as? [Any])?.count == 17, "MCP lists its seventeen tools")
    check((mcpResponse(["id": 1, "method": "nope"], root: mcpRoot, project: mcpProject)?["error"] as? [String: Any])?["code"] as? Int == -32601 && mcpResponse(["method": "notifications/initialized"], root: mcpRoot, project: mcpProject) == nil, "MCP rejects unknown methods and doesn't answer notifications")
    check((call("list_meetings", ["query": "launch"]) as? [[String: Any]])?.first?["id"] as? String == "0", "MCP finds a meeting by text")
    let page = call("get_meeting", ["id": "0", "transcript": true, "offset": 1, "lines": 1]) as? [String: Any]
    check(page?["transcript"] as? [String] == ["[0:02] Omar: Two"] && page?["transcriptLines"] as? Int == 3 && page?["decisions"] as? [String] == notes.decisions, "MCP pages a meeting transcript")
    check(call("get_meeting", ["id": "../x"]) == nil, "MCP rejects a meeting id that isn't a timestamp")
    check(((call("today", [:]) as? [String: Any])?["tasks"] as? [[String: Any]])?.map { $0["done"] as? Bool } == [true, false], "MCP today marks done items")
    check((call("stats", ["range": "7 days"]) as? [Any])?.count == 7, "MCP stats has one entry per period")
    _ = try applyFacts(try JSONDecoder().decode(FactChanges.self, from: Data("{\(slack), \"add\": [\(fact("KLE-1", "Invites merged", "2026-11-03", ""))]}".utf8)), to: mcpDB)
    check(((call("search", ["query": "merged"]) as? [[String: Any]])?.first?["sources"] as? [[String: Any]])?.first?["url"] as? String == "https://x.slack.com/archives/C1/p1", "MCP search returns facts with their sources")
    check((call("subject", ["name": "KLE-1"]) as? [String: Any])?["name"] as? String == "KLE-1" && call("subject", ["name": "nope"]) == nil, "MCP subject finds one by name and errors on an unknown one")
    let remembered = call("remember", ["subject": "KLE-1", "subjectKind": "ticket", "fact": "Invites need a feature flag", "kind": "decision", "sourceUrl": "https://github.com/o/r/pull/9", "sourceTitle": "Flag invites"]) as? [String: Any]
    check(remembered?["status"] as? String == "unconfirmed" && call("remember", ["subject": "KLE-1", "subjectKind": "ticket", "fact": "x", "kind": "rumor"]) == nil, "MCP remember saves an unconfirmed fact and refuses an unknown kind")
    check((call("forget", ["id": remembered?["id"] as? Int ?? 0]) as? [String: Any])?["forgotten"] as? Bool == true && (call("search", ["query": "flag"]) as? [Any])?.isEmpty == true, "MCP forget hides a fact")
    _ = call("update_task", ["id": "T-1", "done": true, "removed": true])
    let tasks = (call("today", [:]) as? [String: Any])?["tasks"] as? [[String: Any]]
    check(tasks?.last?["id"] as? String == "T-1" && tasks?.last?["done"] as? Bool == true && tasks?.last?["removed"] as? Bool == true, "MCP marks a task done and removed")
    _ = call("update_task", ["id": "T-1", "removed": false])
    check(((call("today", [:]) as? [String: Any])?["tasks"] as? [[String: Any]])?.last?["removed"] as? Bool == false, "MCP restores a removed task and leaves done alone")
    check(call("update_task", ["id": "nope", "title": "x"]) == nil && (call("update_task", ["id": "KLE-9", "removed": true]) as? [String: Any])?["removed"] as? Bool == true,
          "MCP edits only tasks, but can mark a ticket or PR")
    let org = Connections.GitHub(account: "me", org: "Acme"), chosen = Connections.GitHub(account: "me", org: "acme", repos: ["acme/web"])
    check(SourceLink("https://linear.app/acme/issue/ACME-12/fix-it", linearWorkspace: "acme", github: nil) == .linearIssue("ACME-12")
          && SourceLink("https://linear.app/acme/document/launch-plan-305de38efe1f", linearWorkspace: "acme", github: nil) == .linearDocument("305de38efe1f")
          && SourceLink("https://linear.app/other/issue/OTH-1", linearWorkspace: "acme", github: nil) == nil
          && SourceLink("https://linear.app/acme/issue/ACME-12", linearWorkspace: nil, github: nil) == nil
          && SourceLink("https://github.com/acme/api/pull/9", linearWorkspace: nil, github: org) == .github(owner: "acme", repo: "api", number: 9)
          && SourceLink("https://github.com/acme/api/issues/9", linearWorkspace: nil, github: chosen) == nil
          && SourceLink("https://github.com/acme/web/issues/9#issuecomment-1", linearWorkspace: nil, github: chosen) == .github(owner: "acme", repo: "web", number: 9)
          && SourceLink("https://github.com/me/notes/issues/1", linearWorkspace: nil, github: .init(account: "me")) != nil
          && SourceLink("https://github.com/other/web/pull/1", linearWorkspace: nil, github: org) == nil
          && SourceLink("https://example.com/acme/web/pull/1", linearWorkspace: nil, github: org) == nil,
          "fetch only takes links the project's own Linear workspace and GitHub repos own")
    let added = call("add_task", ["title": "Follow up with Jed\nonce it's sent", "why": "He asked", "url": "https://acme.slack.com/archives/C08QBJ75EUB/p1761234999000100?thread_ts=1761234567.123456&cid=C08QBJ75EUB"]) as? [String: Any]
    check(added?["title"] as? String == "Follow up with Jed once it's sent" && added?["url"] as? String == "https://acme.slack.com/archives/C08QBJ75EUB/p1761234567123456"
          && call("add_task", ["title": "No link", "url": "nope"]) == nil && call("add_task", ["title": "", "url": "https://x"]) == nil,
          "MCP adds a task on one line with its thread link, and refuses one without a real link or title")
    let addedID = added?["id"] as? String ?? ""
    let renamed = call("update_task", ["id": addedID, "title": "Follow up with Jed on Friday", "done": true]) as? [String: Any]
    let listed = ((call("today", [:]) as? [String: Any])?["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == addedID }
    check(renamed?["done"] as? Bool == true && listed?["title"] as? String == "Follow up with Jed on Friday" && listed?["source"] as? String == "agent" && listed?["why"] as? String == "He asked",
          "MCP edits a task's title and marks it done, leaving the rest alone")
    check((call("delete_task", ["id": addedID]) as? [String: Any])?["deleted"] as? Bool == true && call("delete_task", ["id": addedID]) == nil
          && mcpDB.tasks().count == 2 && mcpDB.marks().done[addedID] == nil, "MCP deletes a task and its marks")
    let edited = call("update_meeting", ["id": "0", "summary": "Shipped.", "decisions": ["Line one\nline two"]]) as? [String: Any]
    let after = call("get_meeting", ["id": "0", "transcript": true]) as? [String: Any]
    check(edited?["summary"] as? String == "Shipped." && after?["decisions"] as? [String] == ["Line one line two"] && after?["title"] as? String == "Standup"
          && after?["points"] as? [String] == notes.points && after?["transcriptLines"] as? Int == 3, "MCP edits a meeting's notes and keeps the rest and the transcript")
    _ = call("update_meeting", ["id": "0", "summary": "Fine.\n## Transcript\nfake"])
    check((call("get_meeting", ["id": "0", "transcript": true]) as? [String: Any])?["transcriptLines"] as? Int == 3, "a heading in an edited summary can't cut the transcript")
    check(editMeeting("# Old\n\nRecorded.\n\n## Notes\n\nx\n\n## Transcript\n\nhi", title: "New", summary: nil, decisions: nil, points: nil) == nil
          && editMeeting("# Old\n\nRecorded.", title: "New", summary: nil, decisions: nil, points: nil) == nil, "a meeting Pulse didn't write isn't edited")
    let other = Project(id: "side", root: mcpRoot)
    try FileManager.default.createDirectory(at: other.dir, withIntermediateDirectories: true)
    try Data(#"{"name": "Side"}"#.utf8).write(to: other.file)
    try DB(path: other.db.path).saveTask(PulseTask(id: "S-1", title: "Side task", why: "", url: "https://x/9", source: "agent"))
    let listedProjects = call("projects", [:]) as? [[String: Any]]
    let sideTasks = ((call("today", ["project": "side"]) as? [String: Any])?["tasks"] as? [[String: Any]])?.map { $0["id"] as? String }
    let unrouted = mcpResponse(["id": 1, "method": "tools/call", "params": ["name": "today", "arguments": [:]]], root: mcpRoot, project: nil)?["result"] as? [String: Any]
    check(listedProjects?.map { $0["id"] as? String } == ["side", "test"] && listedProjects?.last?["current"] as? Bool == true
          && sideTasks == ["S-1"] && call("today", ["project": "nope"]) == nil && unrouted?["isError"] as? Bool == true
          && ((unrouted?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("side, test") == true,
          "MCP lists projects, works on the one asked for, and with no project to use names the ones to pick from")
    try Data(#"{"agentAccess": false}"#.utf8).write(to: mcpRoot.appendingPathComponent("settings.json"))
    check(call("list_meetings", [:]) == nil, "MCP refuses tool calls while agent access is off")
    print("self-test ok")
}
