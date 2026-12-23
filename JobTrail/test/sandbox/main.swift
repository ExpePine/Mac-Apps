import Foundation
// Runs with the Safari extension's own entitlements.
guard Store.state()["jobs"]?.contains("Program Manager") == true else { print("can't read the shared folder at", Store.folder.path); exit(1) }
do { try Store.save(["test": "{\"a\":1}"]) } catch { print("can't write:", error); exit(1) }
guard Store.state()["test"] == "{\"a\":1}" else { print("wrote it but can't read it back"); exit(1) }
try? FileManager.default.removeItem(at: Store.stateFolder.appendingPathComponent("test.json"))
do { try Store.save(["../evil": "1"]); print("accepted a bad name"); exit(1) } catch {}
let home = Store.folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
if (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Downloads").path)) != nil { print("the sandbox is off"); exit(1) }
