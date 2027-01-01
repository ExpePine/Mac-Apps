import Foundation
// Runs with the Safari extension's own entitlements.
guard Store.state()["jobs"]?.contains("Program Manager") == true else { print("can't read the shared folder at", Store.folder.path); exit(1) }
do { try Store.save(["test": "{\"a\":1}"]) } catch { print("can't write:", error); exit(1) }
guard Store.state()["test"] == "{\"a\":1}" else { print("wrote it but can't read it back"); exit(1) }
try? FileManager.default.removeItem(at: Store.stateFolder.appendingPathComponent("test.json"))
// A capture, as the Capture button sends it. The app picks it up later in check-on-mac.sh.
let picture = "data:image/jpeg;base64," + String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).filter { !$0.isWhitespace }
do { try Store.receive(["url": "https://linkedin.com.evil.example/", "image": picture]); print("accepted another site"); exit(1) } catch {}
do { try Store.receive(["url": "https://www.linkedin.com/feed/", "title": "Feed | LinkedIn", "kind": "", "note": "Sample", "image": picture]) } catch { print("can't leave a capture:", error); exit(1) }
guard Store.waiting().count == 1 else { print("the capture isn't waiting"); exit(1) }
do { try Store.save(["../evil": "1"]); print("accepted a bad name"); exit(1) } catch {}
let home = Store.folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
if (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Downloads").path)) != nil { print("the sandbox is off"); exit(1) }
