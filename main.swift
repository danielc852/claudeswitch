import Cocoa
import Carbon

let home = FileManager.default.homeDirectoryForCurrentUser
let activeFile = home.appendingPathComponent(".claude_active")

// Accounts: "main" (~/.claude) plus every ~/.claude_<name> folder.
func listAccounts() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
    let extra = names.filter { n in
        var isDir: ObjCBool = false
        return n.hasPrefix(".claude_") &&
            FileManager.default.fileExists(atPath: home.appendingPathComponent(n).path, isDirectory: &isDir) && isDir.boolValue
    }.map { String($0.dropFirst(".claude_".count)) }.sorted()
    return ["main"] + extra
}

func readActive() -> String {
    let s = (try? String(contentsOf: activeFile, encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return listAccounts().contains(s) ? s : "main"
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        item.menu = menu
        refresh()
        registerHotKey()
    }

    // Global shortcut ⌃⌥C pops the menu open from any app (Carbon hot keys need no Accessibility permission).
    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            let me = Unmanaged<App>.fromOpaque(ctx!).takeUnretainedValue()
            DispatchQueue.main.async { me.item.button?.performClick(nil) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x434C5357), id: 1), GetApplicationEventTarget(), 0, &ref)
    }

    // Rebuild each time the menu opens, so a `cs` change in Terminal shows up too.
    func menuWillOpen(_ m: NSMenu) { refresh() }

    func refresh() {
        let active = readActive()
        item.button?.title = "✳︎ \(active)"
        menu.removeAllItems()
        let header = NSMenuItem(title: "Claude Code 帳戶  (⌃⌥C)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (i, a) in listAccounts().enumerated() {
            let mi = NSMenuItem(title: a, action: #selector(pick(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            mi.target = self
            mi.keyEquivalentModifierMask = []  // while the menu is open, just press 1 / 2 / 3
            mi.state = a == active ? .on : .off
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let note = NSMenuItem(title: "轉完要開新 claude session 先生效", action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func pick(_ sender: NSMenuItem) {
        try? (sender.title + "\n").write(to: activeFile, atomically: true, encoding: .utf8)
        refresh()
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
