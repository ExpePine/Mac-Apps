import SwiftUI
import AppKit

/// Symbols added in Tools → Symbols are also written to your "stocklist" Google Sheet, through a small Apps Script
/// web app you deploy in that sheet (its URL is kept in the Keychain). The script adds missing symbols to column A
/// and sorts the rows A→Z.
@MainActor final class StocklistSync: ObservableObject {
    static let shared = StocklistSync()
    static let account = "stocklistURL"
    @Published var status: String?
    @Published private(set) var url = Keychain.get(StocklistSync.account)

    var isSet: Bool { URL(string: url)?.scheme == "https" }
    func setURL(_ s: String) { let v = s.trimmingCharacters(in: .whitespacesAndNewlines); Keychain.set(v, for: Self.account); url = v }

    /// "TCS, INFY NSE:M&M" → ["TCS", "INFY", "M&M"]
    static func symbols(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",; \n\t")).map { SymbolBook.clean($0) }.filter { !$0.isEmpty }
    }

    func send(_ syms: [String]) {
        guard isSet, !syms.isEmpty, let u = URL(string: url) else { return }
        status = "Stocklist sheet: sending \(syms.joined(separator: ", "))…"
        Task {
            var req = URLRequest(url: u, timeoutInterval: 30)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["symbols": syms])
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let added = j["added"] as? [String] ?? [], skipped = j["skipped"] as? [String] ?? []
                    status = "Stocklist sheet: " + (added.isEmpty ? "nothing new" : "added \(added.joined(separator: ", ")) and sorted A→Z")
                        + (skipped.isEmpty ? "" : " · already there: \(skipped.joined(separator: ", "))")
                } else {
                    status = "⚠ Stocklist sheet didn't answer as expected (HTTP \(code)) — check the web app is deployed with access “Anyone”"
                }
            } catch {
                status = "⚠ Stocklist sheet: \(error.localizedDescription)"
            }
        }
    }

    static let script = """
    // Stock Screener → stocklist: adds new symbols to column A and sorts the rows A→Z.
    const SHEET = 'stocklist';   // the tab's name (the first tab is used if there's no tab with this name)
    const HEADER_ROWS = 1;       // rows above the symbols (0 if the symbols start in A1)

    function doPost(e) {
      const ss = SpreadsheetApp.getActiveSpreadsheet();
      const sh = ss.getSheetByName(SHEET) || ss.getSheets()[0];
      const lock = LockService.getScriptLock();
      lock.waitLock(20000);
      try {
        const want = (JSON.parse(e.postData.contents).symbols || [])
          .map(s => String(s).trim().toUpperCase()).filter(s => s);
        const last = sh.getLastRow();
        const have = new Set(last > HEADER_ROWS
          ? sh.getRange(HEADER_ROWS + 1, 1, last - HEADER_ROWS, 1).getValues().map(r => String(r[0]).trim().toUpperCase())
          : []);
        const add = [...new Set(want)].filter(s => !have.has(s));
        if (add.length) sh.getRange(last + 1, 1, add.length, 1).setValues(add.map(s => [s]));
        const n = sh.getLastRow() - HEADER_ROWS;
        if (n > 1) sh.getRange(HEADER_ROWS + 1, 1, n, sh.getLastColumn()).sort(1);   // whole rows, by column A
        return ContentService.createTextOutput(JSON.stringify({ added: add, skipped: want.filter(s => have.has(s)) }))
          .setMimeType(ContentService.MimeType.JSON);
      } finally {
        lock.releaseLock();
      }
    }
    """
}

/// The "Stocklist sheet" button in Tools → Symbols: set-up steps, the script to paste and the web-app URL.
struct StocklistSetupButton: View {
    @ObservedObject private var s = StocklistSync.shared
    @State private var open = false
    @State private var draft = ""

    var body: some View {
        Button { draft = s.url; open = true } label: {
            Label(s.isSet ? "Stocklist sheet ✓" : "Stocklist sheet…", systemImage: s.isSet ? "checkmark.icloud" : "icloud.and.arrow.up")
        }
        .help(s.isSet ? "Added symbols are also written to your stocklist Google Sheet (column A, sorted A→Z)" : "Also write added symbols to your stocklist Google Sheet")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Write added symbols to the stocklist Google Sheet").font(.headline)
                Text("""
                1. Open the stocklist sheet → Extensions → Apps Script.
                2. Replace the code with the script below (Copy script), set SHEET / HEADER_ROWS if needed, and save.
                3. Deploy → New deployment → type: Web app · Execute as: Me · Who has access: Anyone → Deploy, and allow access.
                4. Copy the Web app URL (…/exec) and paste it here.
                """).font(.caption).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Copy script") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(StocklistSync.script, forType: .string)
                    }
                    Spacer()
                }
                TextField("https://script.google.com/macros/s/…/exec", text: $draft).textFieldStyle(.roundedBorder).frame(width: 460)
                Text("Kept in the Keychain. Anyone with this URL could add rows to the sheet, so keep it private.")
                    .font(.caption2).foregroundStyle(.secondary)
                HStack {
                    if s.isSet { Button("Stop syncing", role: .destructive) { s.setURL(""); draft = "" } }
                    Spacer()
                    Button("Save") { s.setURL(draft); open = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
    }
}
