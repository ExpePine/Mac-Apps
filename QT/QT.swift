// QT — Quick Thinker
// A menu bar app that flashes short prompt cards (10 by default, 5-20 adjustable).
// You get 3 seconds per card by default (1-10 adjustable) to type your first thought.

import AppKit
import SwiftUI

// MARK: - Prompt bank (each prompt is 15 words or fewer)

let promptBank: [String] = [
    "What is one thing you could finish today?",
    "Name a fear you could face this week.",
    "What would make tomorrow easier?",
    "One word that describes your mood right now.",
    "Who should you thank this week?",
    "What are you avoiding?",
    "Describe your perfect morning in a few words.",
    "What problem keeps coming back?",
    "If you had one extra hour, what would you do?",
    "What did you learn yesterday?",
    "Name something small that made you smile recently.",
    "What is the next tiny step on your biggest goal?",
    "What would you do if you could not fail?",
    "What is draining your energy lately?",
    "Pick one habit to drop.",
    "Pick one habit to start.",
    "What does success look like this month?",
    "What would your future self tell you?",
    "Name one thing you can let go of.",
    "What question should you be asking?",
    "Who inspires you, and why?",
    "What is something you want to learn?",
    "What decision are you postponing?",
    "Name a skill you are proud of.",
    "What is the simplest solution to your current problem?",
    "What would you tell a friend in your situation?",
    "What is one thing to remove from your schedule?",
    "Where do you want to be in one year?",
    "What is the most important thing right now?",
    "What are you grateful for today?",
    "What story are you telling yourself?",
    "Name an idea you have not shared yet.",
    "What can you automate or delegate?",
    "What would make this week a win?",
    "First word that comes to mind: ocean.",
    "First word that comes to mind: fire.",
    "First word that comes to mind: home.",
    "First word that comes to mind: money.",
    "First word that comes to mind: time.",
    "Invent a name for a new color.",
    "A use for a paperclip, other than paper.",
    "What would you build with unlimited money?",
    "Describe today using a weather word.",
    "What rule would you break if nobody noticed?",
    "What is something you changed your mind about?",
    "Name one risk worth taking.",
    "What does rest mean to you?",
    "What is one boundary you need to set?",
    "Finish the sentence: I am at my best when...",
    "Finish the sentence: I wish I had more...",
    "Finish the sentence: The real problem is...",
    "What would you do differently starting tomorrow?",
    "What is your biggest distraction?",
    "Name a book, film, or song you need right now.",
    "What would make you proud tonight?",
    "One thing your body needs today.",
    "What conversation do you need to have?",
    "What is working well right now?",
    "Combine two random objects into an invention.",
    "What would a ten-year-old suggest here?",
]

// MARK: - Session model

struct CardResult: Codable, Identifiable {
    var id = UUID()
    let prompt: String
    let answer: String
}

enum Phase {
    case idle
    case running
    case finished
}

final class QuickThinkerSession: ObservableObject {
    static let cardRange = 5...20
    static let secondsRange = 1...10

    // User-adjustable, remembered between launches.
    @Published var cardCount: Int {
        didSet { UserDefaults.standard.set(cardCount, forKey: "cardCount") }
    }
    @Published var secondsPerCard: Int {
        didSet { UserDefaults.standard.set(secondsPerCard, forKey: "secondsPerCard") }
    }

    init() {
        let d = UserDefaults.standard
        let c = d.integer(forKey: "cardCount")
        let sec = d.integer(forKey: "secondsPerCard")
        cardCount = Self.cardRange.contains(c) ? c : 10
        secondsPerCard = Self.secondsRange.contains(sec) ? sec : 3
    }

    @Published var phase: Phase = .idle
    @Published var cards: [String] = []
    @Published var index: Int = 0
    @Published var answer: String = ""
    @Published var elapsed: Double = 0          // seconds into the current card
    @Published var results: [CardResult] = []

    private var timer: Timer?
    private var cardStart = Date()

    var currentPrompt: String { cards.indices.contains(index) ? cards[index] : "" }

    func start() {
        cards = Array(promptBank.shuffled().prefix(cardCount))
        results = []
        index = 0
        phase = .running
        beginCard()
    }

    func reset() {
        timer?.invalidate()
        phase = .idle
        answer = ""
        elapsed = 0
    }

    private func beginCard() {
        answer = ""
        elapsed = 0
        cardStart = Date()
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let limit = Double(secondsPerCard)
        elapsed = min(Date().timeIntervalSince(cardStart), limit)
        if elapsed >= limit {
            advance()
        }
    }

    /// Saves the current answer and moves on. Called when time runs out or Return is pressed.
    func advance() {
        guard phase == .running else { return }
        results.append(CardResult(prompt: currentPrompt,
                                  answer: answer.trimmingCharacters(in: .whitespacesAndNewlines)))
        if index + 1 < cards.count {
            index += 1
            beginCard()
        } else {
            timer?.invalidate()
            phase = .finished
            History.save(results)
        }
    }

    var summaryText: String {
        results.enumerated().map { i, r in
            "\(i + 1). \(r.prompt)\n   → \(r.answer.isEmpty ? "(no answer)" : r.answer)"
        }.joined(separator: "\n")
    }
}

// MARK: - History (saved to ~/Library/Application Support/QT/history.jsonl)

enum History {
    struct Entry: Codable {
        let date: Date
        let results: [CardResult]
    }

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("QT", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.jsonl")
    }

    static func save(_ results: [CardResult]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(Entry(date: Date(), results: results)) else { return }
        data.append(0x0A)
        let url = fileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Views

/// Three segments, one per second. Each segment fills smoothly during its second.
struct SecondsProgressBar: View {
    let elapsed: Double
    let total: Int

    var body: some View {
        HStack(spacing: total > 6 ? 2 : 4) {
            ForEach(0..<total, id: \.self) { i in
                let fill = max(0, min(1, elapsed - Double(i)))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule()
                            .fill(barColor)
                            .frame(width: geo.size.width * fill)
                    }
                }
                .frame(height: 8)
            }
        }
    }

    private var barColor: Color {
        let fraction = elapsed / Double(max(total, 1))
        switch fraction {
        case ..<(1.0 / 3.0): return .green
        case ..<(2.0 / 3.0): return .orange
        default: return .red
        }
    }
}

struct CardDots: View {
    let current: Int
    let total: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<total, id: \.self) { i in
                Circle()
                    .fill(i < current ? Color.accentColor : (i == current ? Color.primary : Color.primary.opacity(0.2)))
                    .frame(width: 6, height: 6)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var session: QuickThinkerSession
    @FocusState private var answerFocused: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            switch session.phase {
            case .idle: idleView
            case .running: runningView
            case .finished: finishedView
            }
        }
        .padding(18)
        .frame(width: 340)
    }

    private var idleView: some View {
        VStack(spacing: 12) {
            Image(systemName: "bolt.circle.fill")
                .font(.system(size: 36))
                .foregroundColor(.accentColor)
            Text("Quick Thinker").font(.title2).bold()
            Text("Type the first thing that comes to mind.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .font(.callout)
            VStack(spacing: 6) {
                Stepper(value: $session.cardCount, in: QuickThinkerSession.cardRange) {
                    Text("Cards: \(session.cardCount)")
                }
                Stepper(value: $session.secondsPerCard, in: QuickThinkerSession.secondsRange) {
                    Text("Seconds per card: \(session.secondsPerCard)")
                }
                Text("Total: \(session.cardCount * session.secondsPerCard) seconds")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            Button("Start") { session.start() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            HStack {
                Button("History") { NSWorkspace.shared.activateFileViewerSelecting([History.fileURL]) }
                Spacer()
                Button("Quit QT") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }

    private var runningView: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Card \(session.index + 1) of \(session.cards.count)")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                CardDots(current: session.index, total: session.cards.count)
            }

            Text(session.currentPrompt)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 64)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
                .id(session.index)
                .transition(.opacity)

            SecondsProgressBar(elapsed: session.elapsed, total: session.secondsPerCard)

            TextField("Type fast…", text: $session.answer)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15))
                .focused($answerFocused)
                .onSubmit { session.advance() }
        }
        .onAppear { focusSoon() }
        .onChange(of: session.index) { _ in focusSoon() }
    }

    private var finishedView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Done! Your \(session.results.count * session.secondsPerCard) seconds:").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(session.results.enumerated()), id: \.element.id) { i, r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(i + 1). \(r.prompt)").font(.caption).foregroundColor(.secondary)
                            Text(r.answer.isEmpty ? "(no answer)" : r.answer)
                                .font(.body)
                                .foregroundColor(r.answer.isEmpty ? .secondary : .primary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            HStack {
                Button(copied ? "Copied" : "Copy all") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.summaryText, forType: .string)
                    copied = true
                }
                Spacer()
                Button("Again") { copied = false; session.start() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func focusSoon() {
        DispatchQueue.main.async { answerFocused = true }
    }
}

// MARK: - App delegate (menu bar item + popover)

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let session = QuickThinkerSession()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "bolt.circle", accessibilityDescription: "Quick Thinker") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "QT"
            }
            button.toolTip = "Quick Thinker"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: ContentView(session: session))
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // Closing the popover mid-round cancels the round.
    func popoverDidClose(_ notification: Notification) {
        if session.phase == .running { session.reset() }
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
