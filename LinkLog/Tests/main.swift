import Foundation

// Plain checks for the shared code. Layouts are made up, not taken from real LinkedIn pages.
var failures = 0
func expect<T: Equatable>(_ got: T, _ want: T, line: Int = #line) {
    if got != want { failures += 1; print("line \(line): got \(got), wanted \(want)") }
}
func L(_ t: String, _ x: Double, _ y: Double) -> TextLine { TextLine(text: t, x: x, y: y) }

// Page types and addresses
expect(PageParser.kind(forURL: "https://www.linkedin.com/in/ana-example/"), .profile)
expect(PageParser.kind(forURL: "https://www.linkedin.com/in/ana-example/recent-activity/all/"), .post)
expect(PageParser.kind(forURL: "https://www.linkedin.com/feed/"), .post)
expect(PageParser.kind(forURL: "https://www.linkedin.com/mynetwork/invite-connect/connections/"), .connections)
expect(PageParser.isLinkedIn("https://linkedin.com.evil.example/in/x"), false)
expect(PageParser.isLinkedIn("http://www.linkedin.com/"), false)
expect(PageParser.cleanTitle("(3) Ana Example | LinkedIn"), "Ana Example")

// Two posts in a feed, with side panels to ignore
let feed = [
    L("Profile viewers", 0.12, 0.20), L("LinkedIn News", 0.72, 0.18),
    L("Ana Example • 1st", 0.36, 0.15), L("Head of Testing at Sample Ltd", 0.36, 0.17), L("2d • Edited •", 0.36, 0.19),
    L("We shipped the new release.", 0.32, 0.24), L("Thanks to the whole team!", 0.32, 0.26), L("...more", 0.33, 0.28),
    L("1,204", 0.34, 0.40), L("48 comments • 6 reposts", 0.50, 0.40),
    L("Like", 0.35, 0.44), L("Comment", 0.42, 0.44), L("Repost", 0.49, 0.44), L("Send", 0.56, 0.44),
    L("Sample Ltd", 0.36, 0.52), L("12,345 followers", 0.36, 0.54), L("3W-", 0.36, 0.56),
    L("We have 20 comments on the draft", 0.32, 0.60), L("Bo Sample and 37 others", 0.34, 0.70),
    L("Like Comment Repost Send", 0.35, 0.74)
]
let posts = PageParser.entries(kind: .post, pageTitle: "Feed | LinkedIn", lines: feed.shuffled())
expect(posts.map(\.name), ["Ana Example", "Sample Ltd"])
expect(posts.map(\.headline), ["Head of Testing at Sample Ltd", ""])
expect(posts.map(\.when), ["2d", "3w"])
expect(posts.map(\.degree), ["1st", ""])
expect(posts.map(\.detail), ["We shipped the new release.\nThanks to the whole team!", "We have 20 comments on the draft"])
expect(posts.map(\.reactions), [1204, 38])
expect(posts.map(\.comments), [48, nil])
expect(posts.map(\.reposts), [6, nil])

// Profile
let person = PageParser.entries(kind: .profile, pageTitle: "(1) Ana Example | LinkedIn", lines: [
    L("Home", 0.4, 0.01), L("Ana Example", 0.2, 0.40), L("(She/Her) · 2nd", 0.34, 0.402),
    L("Head of Testing at Sample Ltd", 0.2, 0.44), L("Lisbon, Portugal · Contact info", 0.2, 0.48),
    L("500+ connections", 0.2, 0.51)])
expect(person.map(\.name), ["Ana Example"])
expect(person.map(\.headline), ["Head of Testing at Sample Ltd"])
expect(person.map(\.detail), ["Lisbon, Portugal"])
expect(person.map(\.degree), ["2nd"])

// Connections list
let people = PageParser.entries(kind: .connections, pageTitle: "Connections | LinkedIn", lines: [
    L("2 connections", 0.2, 0.10), L("Ana Example", 0.25, 0.25), L("Head of Testing", 0.25, 0.27),
    L("Connected on March 3, 2026", 0.25, 0.30), L("Message", 0.6, 0.27),
    L("Bo Sample", 0.25, 0.37), L("Engineer at Sample", 0.25, 0.39), L("and Example", 0.25, 0.41),
    L("Connected on March 1, 2026", 0.25, 0.43)])
expect(people.map(\.name), ["Ana Example", "Bo Sample"])
expect(people.map(\.headline), ["Head of Testing", "Engineer at Sample and Example"])
expect(people.map(\.when), ["March 3, 2026", "March 1, 2026"])
expect(PageParser.number("1.2K"), 1200)

// Extension to inbox to library, on disk
let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let inbox = Inbox(folder: temp.appendingPathComponent("Inbox"))
let png = "data:image/png;base64," + Data([0x89, 0x50, 0x4E, 0x47, 1, 2]).base64EncodedString()
func refusal(_ message: [String: Any]) -> LinkLogError? {
    do { try inbox.receive(message); return nil } catch { return error as? LinkLogError }
}
expect(refusal([:]), .badMessage)
expect(refusal(["url": "https://example.com/", "image": png]), .notSupported)
expect(refusal(["url": "https://www.linkedin.com/feed/", "image": "data:image/png;base64,AAAA"]), .badImage)
expect(inbox.pending().count, 0)
expect(refusal(["url": "https://www.linkedin.com/feed/", "image": png, "kind": "post", "note": "hi"]), nil)
let waiting = inbox.pending()
expect(waiting.map(\.requestedKind), [.post])

let libraryFolder = temp.appendingPathComponent("Library")
var library = try Library(folder: libraryFolder)
let item = waiting[0]
let saved = Capture(id: item.id, capturedAt: item.capturedAt, url: item.url, pageTitle: item.pageTitle, kind: .post,
                    note: item.note, imageFile: item.imageFile, entries: posts, lines: feed)
try library.add(saved, imageAt: inbox.imageURL(item))
try library.add(saved, imageAt: inbox.imageURL(item)) // a repeat must not duplicate
inbox.remove(item)
expect(inbox.pending().count, 0)
var reopened = try Library(folder: libraryFolder)
expect(reopened.captures, [saved])
expect(FileManager.default.fileExists(atPath: reopened.imageURL(saved).path), true)
expect(saved.matches("ana RELEASE"), true)
expect(saved.matches("ana missingword"), false)
expect(saved.title, "Ana Example and 1 more")
try reopened.delete(saved.id)
expect(FileManager.default.fileExists(atPath: reopened.imageURL(saved).path), false)

// A damaged library is reported, not replaced
try Data("broken".utf8).write(to: libraryFolder.appendingPathComponent("library.json"))
expect((try? Library(folder: libraryFolder)) == nil, true)

expect(Library.csvField("=SUM(A1)"), "\"'=SUM(A1)\"")
expect(Library.csvField("say \"hi\""), "\"say \"\"hi\"\"\"")
try? FileManager.default.removeItem(at: temp)

// Naukri jobs
let jobInbox = Inbox(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
let naukri = "https://www.naukri.com/job-listings-tester-1?src=x"
let posting: [String: Any] = ["title": "Tester", "company": "Sample Ltd", "skills": ["SQL"], "description": "Made-up job."]
do { try jobInbox.receive(["url": naukri, "image": png]); expect(true, false) } catch { expect(error as? LinkLogError, .noJob) }
try jobInbox.receive(["url": naukri, "image": png, "job": posting])
let arrived = jobInbox.pending()
expect(arrived.map { $0.job?.company }, ["Sample Ltd"])
let jobFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
var jobs = try Library(folder: jobFolder)
var jobCapture = Capture(id: arrived[0].id, capturedAt: arrived[0].capturedAt, url: naukri, pageTitle: "", kind: .job, note: "",
                         imageFile: arrived[0].imageFile, entries: [], lines: [])
jobCapture.job = arrived[0].job
try jobs.add(jobCapture, imageAt: jobInbox.imageURL(arrived[0]))
expect(try Library(folder: jobFolder).savedJob(at: "https://www.naukri.com/job-listings-tester-1")?.title, "Tester")
expect(jobCapture.matches("sql sample"), true)
for folder in [jobFolder, jobInbox.folder] { try? FileManager.default.removeItem(at: folder) }

// Groq request and answer
let body = try JSONSerialization.jsonObject(with: GroqReader.body(jpeg: Data([1, 2, 3]), model: "m", pageTitle: "T", kind: .post)) as! [String: Any]
expect(body["model"] as? String, "m")
let parts = (body["messages"] as! [[String: Any]])[1]["content"] as! [[String: Any]]
expect((parts[1]["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,AQID")

func answer(_ content: String, finish: String = "stop") -> Data {
    try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content], "finish_reason": finish]]])
}
let good = #"{"type":"profile","summary":"S","topics":["a"],"text":"all","entries":[{"name":"Ana","headline":"H","detail":"","when":"","degree":"1st","reactions":null,"comments":2,"reposts":null,"is_person":true,"relation":"connected","industry":"Technology","title":"Product","reason":"","my_messages":["Hello Ana"],"last_message_from":"them","insights":[{"sector":"Finance","point":"Rates rose."}]}]}"#
func groq(_ status: Int, _ data: Data, retry: String? = nil) -> GroqError? {
    do { _ = try GroqReader.reading(status: status, retryAfter: retry, data: data); return nil } catch { return error as? GroqError }
}
let reading = try GroqReader.reading(status: 200, retryAfter: nil, data: answer(good))
var updated = saved
updated.waitingForGroq = true
updated.apply(reading)
expect(updated.kind, .profile)
expect(updated.entries.map(\.comments), [2])
expect(updated.recognisedText, "all")
expect(updated.waitingForGroq, false)
updated = saved
updated.kindChosen = true
updated.apply(reading)
expect(updated.kind, .post)
expect(groq(401, Data()), .badKey)
expect(groq(429, Data(), retry: "17"), .busy(17))
expect(groq(503, Data()), .busy(60))
expect(groq(400, Data(#"{"error":{"message":"no such model"}}"#.utf8)), .refused("no such model"))
expect(groq(200, answer("not json")), .badReply)
expect(groq(200, answer("{", finish: "length")), .tooLong)

expect(updated.entries[0].theyWroteLast, true)
expect(updated.entries[0].insights, [SectorPoint(sector: "Finance", point: "Rates rose.")])
expect(updated.entries[0].relation, .connected)
expect(updated.entries[0].groups?["industry"], "Technology")
expect(updated.entries[0].myMessages, ["Hello Ana"])

// Sent invitations page, read on this Mac
let sentPage = PageParser.entries(kind: .connections, pageTitle: "Sent | LinkedIn", lines: [
    L("Ana Example", 0.25, 0.25), L("Head of Testing", 0.25, 0.27), L("Sent 3 days ago", 0.25, 0.30), L("Withdraw", 0.6, 0.27)])
expect(sentPage.map(\.name), ["Ana Example"])
expect(sentPage.map(\.relation), [.requested])

// People across captures
func shot(_ day: Double, _ kind: CaptureKind, _ url: String = "", _ entries: [Entry]) -> Capture {
    Capture(id: UUID(), capturedAt: Date(timeIntervalSince1970: day * 86400), url: "https://www.linkedin.com" + url,
            pageTitle: "", kind: kind, note: "", imageFile: "", entries: entries, lines: [])
}
func who(_ name: String, _ relation: Relation? = nil, wrote: [String] = [], industry: String = "") -> Entry {
    var e = Entry(name: name, headline: "H")
    e.relation = relation; e.myMessages = wrote; e.groups = ["industry": industry]
    return e
}
let history = [
    shot(3, .connections, "", [who("ana  exámple", .connected)]),
    shot(1, .connections, "", [who("Ana Example", .requested, wrote: ["Hi Ana, great talk!"], industry: "Technology"), who("Bo Sample", .requested)]),
    shot(2, .message, "", [who("Ana Example", wrote: ["Hi Ana,  great talk!", "Thanks"]), who("Me Myself", wrote: ["x"])]),
    shot(4, .post, "", [who("Post Author", .connected)]),
    shot(5, .profile, "/in/cy-one/", [who("Cy Same", .requested)]),
    shot(6, .profile, "/in/cy-two/", [who("Cy Same", .connected)])
]
let list = People.build(from: history, myName: "me myself")
expect(list.map(\.name), ["Ana Example", "Bo Sample", "Cy Same", "Cy Same"])
expect(list.map(\.relation), [.connected, .requested, .requested, .connected])
expect(list[0].messages.map(\.text), ["Hi Ana, great talk!", "Thanks"])
expect(list[0].industry, "Technology")
expect(Set(list.map(\.id)).count, 4)

var edit = PersonEdit()
edit.groups = ["industry": "Finance", "label": "Friends"]
edit.relation = .requested
edit.relationSetAt = Date(timeIntervalSince1970: 2 * 86400)
edit.messages = ["By hand"]
let corrected = People.build(from: history, edits: ["ana example": edit])[0]
expect([corrected.industry, corrected.label], ["Finance", "Friends"])
expect(corrected.relation, .connected) // the later capture wins
expect(corrected.messages.count, 3)

// Stages and next steps
func day(_ n: Double) -> Date { Date(timeIntervalSince1970: n * 86400) }
expect(list.map(\.stage), [.messaged, .requested, .requested, .accepted])
expect(list[0].nextStep, NextStep(text: "No reply seen: check, then follow up", due: day(9)))
expect(list[1].nextStep, NextStep(text: "Check whether they accepted", due: day(8)))
expect(list[3].nextStep, NextStep(text: "Say hello and ask for a meeting", due: day(6)))
func ana(_ change: (inout PersonEdit) -> Void) -> Person {
    var e = PersonEdit()
    change(&e)
    return People.build(from: history, edits: ["ana example": e], myName: "me myself")[0]
}
expect(ana { $0.followUpAt = day(20) }.nextStep?.due, day(20))
expect(ana { $0.meetingAt = day(30) }.stage, .booked)
expect(ana { $0.meetingAt = day(30); $0.met = true }.nextStep?.text, "Write down what you learned")
let told = ana { $0.meetingAt = day(30); $0.met = true; $0.notes = [PersonNote(text: "Hiring is slow", sector: "Finance", date: day(31))] }
expect(told.nextStep, nil)
var reply = who("Bo Sample")
reply.theyWroteLast = true
expect(People.build(from: history + [shot(9, .message, "", [reply])])[1].nextStep?.text, "Reply to them")

// Sector points
var founder = who("Di Founder")
founder.groups = ["title": "Founder or CEO"]
founder.when = "2d"
founder.insights = [SectorPoint(sector: "Energy", point: "Battery prices fell 10%."), SectorPoint(sector: "", point: "Unsorted")]
let said = Insights.build(from: [shot(40, .post, "", [founder]), shot(41, .post, "", [founder])], people: [told])
expect(said.map(\.sector), ["Energy", Insights.noSector, "Finance"]) // repeats dropped
expect(said.map(\.who), ["Di Founder", "Di Founder", "Ana Example"])
expect(said[0].title, "Founder or CEO")
expect(GroqWriter.summary(sector: "Energy", sources: GroqWriter.sources(said)).user.contains("[1] Battery prices fell 10%. (Di Founder, post (2d old"), true)
expect(GroqWriter.draft(for: told, goal: "Meet", myName: "", insights: said).user.contains("- Hiring is slow"), true)
let oldEdit = #"{"groups":{},"messages":["x"]}"#
expect(try JSONDecoder().decode(PersonEdit.self, from: Data(oldEdit.utf8)).messages, ["x"])

// Corrections are saved, and entries from before this feature still open
let peopleFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
var withEdits = try Library(folder: peopleFolder)
try withEdits.edit("ana example") { $0.groups["label"] = "Friends" }
expect(try Library(folder: peopleFolder).edits["ana example"]?.groups["label"], "Friends")
try? FileManager.default.removeItem(at: peopleFolder)
let old = #"{"id":"11111111-2222-3333-4444-555555555555","name":"Ana","headline":"","detail":"","when":"","degree":""}"#
expect(try JSONDecoder().decode(Entry.self, from: Data(old.utf8)).name, "Ana")

// JD lines: pasted from any page, split, matched to a saved job, kept once
expect(JDLines.split("• Own the test plan\n\n  - Lead 3-5 testers\r\n• own the test plan\n3+ years of Swift"), ["Own the test plan", "Lead 3-5 testers", "3+ years of Swift"])
let lineFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let lineInbox = Inbox(folder: lineFolder.appendingPathComponent("Inbox"))
let jobPage = "https://www.naukri.com/job-listings-sample-1"
var lineLibrary = try Library(folder: lineFolder)
var sampleJob = Capture(id: UUID(), capturedAt: day(1), url: jobPage, pageTitle: "Sample", kind: .job, note: "", imageFile: "x.png", entries: [], lines: [])
sampleJob.job = Job(message: ["title": "Sample Tester", "company": "Sample Ltd", "description": "Made up"])
try Data([1]).write(to: lineFolder.appendingPathComponent("x"))
try lineLibrary.add(sampleJob, imageAt: lineFolder.appendingPathComponent("x"))
try lineInbox.receive(["url": jobPage + "?src=a", "title": "T", "lines": "One\nTwo"], now: day(2))
try lineInbox.receive(["url": jobPage + "?src=b", "title": "T", "lines": "two\nThree"], now: day(3))
try lineInbox.receive(["url": "https://careers.example.com/1", "title": "Other role", "lines": "Four"], now: day(4))
expect(lineInbox.pending().count, 0)
for item in lineInbox.pendingLines() { try lineLibrary.add(item); lineInbox.remove(item) }
expect(lineInbox.pendingLines().count, 0)
let lineGroups = JDLines.groups(try Library(folder: lineFolder).lines)
expect(lineGroups.map(\.copyText), ["Other role\n- Four", "Sample Tester, Sample Ltd\n- One\n- Two\n- Three"])
expect(lineGroups[1].id, JDLines.page(jobPage))
expect(JDLines.groups(lineLibrary.lines, matching: "tester thr").map { $0.lines.map(\.text) }, [["Three"]])
expect(JDLines.page("https://www.linkedin.com/jobs/search/?currentJobId=7&x=1") == JDLines.page("https://www.linkedin.com/jobs/search/?currentJobId=8"), false)
do { try lineInbox.receive(["url": "", "lines": " \n"]); expect("saved", "refused") } catch { expect(error as? LinkLogError, .noLines) }
try? FileManager.default.removeItem(at: lineFolder)

// Company and role lists
let listFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
var listLibrary = try Library(folder: listFolder)
try listLibrary.add("Zed Ltd\nAcme, Inc", to: .companies)
try listLibrary.add("acme, inc\nMid Co", to: .companies)
try listLibrary.add("QA Lead", to: .roles)
try listLibrary.remove("Zed Ltd", from: .companies)
expect(try Library(folder: listFolder).lists, [.companies: ["Acme, Inc", "Mid Co"], .roles: ["QA Lead"]])
try? FileManager.default.removeItem(at: listFolder)

// People search: made-up results in Serper's format
expect(PeopleFinder.shortName("Sample Labs (India) Pvt. Ltd."), "Sample Labs")
expect(PeopleFinder.queries(company: "Confidential"), [])
expect(PeopleFinder.queries(company: "Sample Labs Ltd")[0].hasPrefix(#"site:linkedin.com/in "Sample Labs" ("#), true)
let results = """
{"organic":[
{"title":"Ana-Mary Example - Talent Acquisition Lead - Sample Labs | LinkedIn","link":"https://in.linkedin.com/in/ana-example?trk=x","snippet":"Hiring"},
{"title":"Bo Sample – CTO at Sample Labs","link":"https://www.linkedin.com/in/bo-sample/","snippet":""},
{"title":"Cy Person - Tester - Sample Labs","link":"https://www.linkedin.com/in/cy","snippet":"Tester"},
{"title":"Di Other - Director - Sample Labsmith","link":"https://www.linkedin.com/in/di","snippet":""},
{"title":"Sample Labs","link":"https://www.linkedin.com/company/sample","snippet":"Director"},
{"title":"Ed Fake - CEO - Sample Labs","link":"https://linkedin.com.evil.example/in/ed","snippet":""}]}
"""
let foundPeople = try PeopleFinder.contacts(status: 200, data: Data(results.utf8), company: "Sample Labs Pvt Ltd")
expect(foundPeople, [
    Contact(name: "Ana-Mary Example", headline: "Talent Acquisition Lead, Sample Labs", url: "https://www.linkedin.com/in/ana-example", group: .hr),
    Contact(name: "Bo Sample", headline: "CTO at Sample Labs", url: "https://www.linkedin.com/in/bo-sample", group: .senior)])
expect(PeopleFinder.merge([foundPeople, foundPeople]).count, 2)
for (status, wanted) in [(403, SearchError.badKey), (429, .busy), (400, .failed("No credits"))] {
    do { _ = try PeopleFinder.contacts(status: status, data: Data(#"{"message":"No credits"}"#.utf8), company: "x"); expect("read", "refused") }
    catch { expect(error as? SearchError, wanted) }
}

print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
