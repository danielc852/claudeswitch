import Cocoa
import Carbon
import CryptoKit

let home = FileManager.default.homeDirectoryForCurrentUser
let activeFile = home.appendingPathComponent(".claude_active")
let ticketsFile = home.appendingPathComponent(".claude_tickets")

// Ticket counts you keep yourself, one "<account> <count>" per line (the server doesn't show them to Claude Code).
// The app takes one off each time it sees a reset being used.
func readTickets() -> [String: Int] {
    let text = (try? String(contentsOf: ticketsFile, encoding: .utf8)) ?? ""
    var out: [String: Int] = [:]
    for line in text.split(separator: "\n") {
        let f = line.split(separator: " ")
        if f.count == 2, let n = Int(f[1]) { out[String(f[0])] = n }
    }
    return out
}

func writeTickets(_ t: [String: Int]) {
    let text = t.keys.sorted().map { "\($0) \(t[$0]!)" }.joined(separator: "\n") + "\n"
    try? text.write(to: ticketsFile, atomically: true, encoding: .utf8)
}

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

func configDir(_ a: String) -> String { home.path + (a == "main" ? "/.claude" : "/.claude_" + a) }

// MARK: - Usage

// Claude Code stores each config folder's login in the Keychain. The default folder uses
// "Claude Code-credentials"; any other folder adds the first 8 hex chars of sha256(folder path).
func keychainService(_ a: String) -> String {
    if a == "main" { return "Claude Code-credentials" }
    let hex = SHA256.hash(data: Data(configDir(a).utf8)).map { String(format: "%02x", $0) }.joined()
    return "Claude Code-credentials-" + hex.prefix(8)
}

// Read via /usr/bin/security: Claude Code writes the item with that tool, so it is already trusted
// and no Keychain prompt appears. Read-only: we never refresh a token, since that would sign Claude Code out.
func readToken(_ a: String) -> (token: String?, expires: Date?) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", keychainService(a), "-w"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (nil, nil) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let o = j["claudeAiOauth"] as? [String: Any],
          let t = o["accessToken"] as? String else { return (nil, nil) }
    return (t, (o["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) })
}

struct Limit { let label: String; let percent: Double; let resets: Date? }

struct Usage {
    var limits: [Limit] = []
    var error: String?
    var tickets: Int?        // usable limit resets; nil = the server would not say from here
    var ticketEnds: Date?    // earliest expiry among them
    var stale = false        // rate limited (HTTP 429): these are the last good numbers
    var asOf: Date?          // when these numbers were recorded, if not just now (Codex)
    var session: Double? { limits.first { $0.label == "5h" }?.percent }
    var week: Double? { limits.first { $0.label == "Week" }?.percent }
}

func parseDate(_ v: Any?) -> Date? {
    guard var s = v as? String else { return nil }
    // Strip microseconds; ISO8601DateFormatter does not take 6 fractional digits reliably.
    if let dot = s.firstIndex(of: "."), let tz = s[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
        s.removeSubrange(dot..<tz)
    }
    return ISO8601DateFormatter().date(from: s)
}

// /api/oauth/usage is the undocumented endpoint behind Claude Code's /usage. Prefer its "limits"
// list (includes per-model weekly limits); fall back to the older five_hour / seven_day fields.
func parseLimits(_ j: [String: Any]) -> [Limit] {
    if let ls = j["limits"] as? [[String: Any]], !ls.isEmpty {
        return ls.compactMap { l in
            guard let pct = (l["percent_precise"] as? Double) ?? (l["percent"] as? Double) else { return nil }
            let kind = l["kind"] as? String ?? "?"
            var label = kind == "session" ? "5h" : kind == "weekly_all" ? "Week" : kind
            if let sc = l["scope"] as? [String: Any], let m = sc["model"] as? [String: Any],
               let n = m["display_name"] as? String { label = n }
            return Limit(label: label, percent: pct, resets: parseDate(l["resets_at"]))
        }
    }
    return [("five_hour", "5h"), ("seven_day", "Week"), ("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")]
        .compactMap { k, label in
            guard let o = j[k] as? [String: Any], let p = o["utilization"] as? Double else { return nil }
            return Limit(label: label, percent: p, resets: parseDate(o["resets_at"]))
        }
}

// Limit resets ("Reset for free" on claude.ai) come in the usage reply's code-named cedar_ember field,
// asked for with ?cedar_ember=1, the way Claude Code checks. Read-only: using one is a separate request.
func parseTickets(_ j: [String: Any]) -> (Int?, Date?) {
    guard let c = j["cedar_ember"] as? [String: Any] else { return (nil, nil) }
    let usable = ((c["grants"] as? [[String: Any]]) ?? []).filter {
        ($0["resets_left"] as? Int ?? 0) > 0 && !($0["paused"] as? Bool ?? false)
    }
    if usable.isEmpty {
        // "surface": the server does not show resets to this kind of client, so "none" would be a guess.
        let hidden = (c["eligible"] as? Bool) == false && ["surface", "unavailable"].contains(c["ineligible_reason"] as? String ?? "")
        return (hidden ? nil : 0, nil)
    }
    return (usable.reduce(0) { $0 + ($1["resets_left"] as? Int ?? 0) }, usable.compactMap { parseDate($0["ends_at"]) }.min())
}

// A limit reset shows up as usage falling sharply while that limit's scheduled reset is still ahead.
// A drop at or after the scheduled time is just the normal reset. Returns the most specific limit that fell
// (a Fable reset also refills 5h, so a model limit wins over Week, and Week over 5h).
func detectTicketUse(prev: [Limit], now new: [Limit], at t: Date = Date()) -> String? {
    let fell = new.compactMap { n -> String? in
        guard let p = prev.first(where: { $0.label == n.label }), let due = p.resets,
              due.timeIntervalSince(t) > 60, p.percent - n.percent >= 10 else { return nil }
        return n.label
    }
    return fell.first { $0 != "5h" && $0 != "Week" } ?? fell.first { $0 == "Week" } ?? fell.first
}

// MARK: - Codex

// Codex writes the plan's rate-limit status into each session log (a "rate_limits" object), so the
// newest log gives the latest numbers without any login or network request. They are only as fresh
// as the last Codex session.
let codexKey = "codex"
let codexSessions = (ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
    ?? home.appendingPathComponent(".codex")).appendingPathComponent("sessions")

func findKey(_ key: String, in o: Any) -> Any? {
    if let d = o as? [String: Any] {
        if let v = d[key] { return v }
        for v in d.values { if let r = findKey(key, in: v) { return r } }
    } else if let a = o as? [Any] {
        for v in a { if let r = findKey(key, in: v) { return r } }
    }
    return nil
}

func readCodex() -> Usage? {
    let keys: [URLResourceKey] = [.contentModificationDateKey]
    guard let e = FileManager.default.enumerator(at: codexSessions, includingPropertiesForKeys: keys,
                                                  options: [.skipsHiddenFiles]) else { return nil }
    var files: [(URL, Date)] = []
    for case let u as URL in e where u.pathExtension == "jsonl" {
        if let d = try? u.resourceValues(forKeys: Set(keys)).contentModificationDate { files.append((u, d)) }
    }
    for (u, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(10) {
        guard let h = try? FileHandle(forReadingFrom: u) else { continue }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 2_000_000 ? size - 2_000_000 : 0)  // the latest event is near the end
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        try? h.close()
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                  let rl = findKey("rate_limits", in: j) as? [String: Any] else { continue }
            let at = parseDate((j as? [String: Any])?["timestamp"]) ?? Date()
            var limits: [Limit] = []
            for k in ["primary", "secondary"] {
                guard let w = rl[k] as? [String: Any], let p = w["used_percent"] as? Double else { continue }
                let label = (w["window_minutes"] as? Double ?? 0) <= 360 ? "5h" : "Week"  // 300 min vs 10080 min
                var reset = (w["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                    ?? (w["resets_in_seconds"] as? Double).map { at.addingTimeInterval($0) }
                var pct = p
                if let r = reset, r <= Date() { pct = 0; reset = nil }  // that window has rolled over since
                limits.append(Limit(label: label, percent: pct, resets: reset))
            }
            if !limits.isEmpty { return Usage(limits: limits, asOf: at) }
        }
    }
    return nil
}

func apiGet(_ path: String, _ token: String, _ done: @escaping ([String: Any]?, Int) -> Void) {
    var r = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/" + path)!)
    r.timeoutInterval = 15
    r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    r.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    URLSession.shared.dataTask(with: r) { d, resp, _ in
        done(d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] },
             (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }.resume()
}

// Compact duration: 23m, 2h40m, 1d10h.
func fmtDur(_ secs: TimeInterval) -> String {
    let t = Int(max(secs, 0)), h = t / 3600, m = t % 3600 / 60
    return h >= 24 ? "\(h / 24)d\(h % 24)h" : h > 0 ? "\(h)h\(String(format: "%02d", m))m" : "\(max(m, 1))m"
}

func fmtPct(_ p: Double) -> String { "\(Int(p.rounded()))%" }

func color(_ p: Double?) -> NSColor {
    guard let p else { return .labelColor }
    return p >= 90 ? .systemRed : p >= 70 ? .systemOrange : .labelColor
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var usage: [String: Usage] = [:]
    var rows: [String: NSMenuItem] = [:]
    var tableHeader: NSMenuItem?
    var bestItem: NSMenuItem?
    var menuOpen = false
    var lastFetch = Date.distantPast
    // After an HTTP 429, leave that account alone until `until`; the wait doubles on each repeat, up to 4h.
    var backoff: [String: (until: Date, wait: TimeInterval)] = [:]
    var resetTimer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false  // the codex row has no action but should not look greyed out
        item.menu = menu
        refresh()
        registerHotKey()
        fetchAll()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.fetchAll() }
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
    func menuWillOpen(_ m: NSMenu) {
        menuOpen = true
        refresh()
        fetchCodex()
        if Date().timeIntervalSince(lastFetch) > 3600 { fetchAll() }
    }

    func menuDidClose(_ m: NSMenu) { menuOpen = false }

    // Checks each account at most hourly. `force` (the Refresh usage item) ignores the 429 back-off.
    func fetchAll(force: Bool = false) {
        lastFetch = Date()
        fetchCodex()
        for a in listAccounts() {
            if !force, let b = backoff[a], b.until > Date() { continue }
            DispatchQueue.global().async {
                let (token, expires) = readToken(a)
                guard let token else {
                    return self.store(a, Usage(error: "not logged in"))
                }
                if let expires, expires < Date() {
                    return self.store(a, Usage(error: "login expired"))
                }
                apiGet("usage?cedar_ember=1&skip_spend=1", token) { j, code in
                    if code == 429 { return self.rateLimited(a) }
                    if let j, code == 200 {
                        DispatchQueue.main.async { self.backoff[a] = nil }
                        let (n, ends) = parseTickets(j)
                        self.store(a, Usage(limits: parseLimits(j), tickets: n, ticketEnds: ends))
                    } else {
                        self.store(a, Usage(error: code == 401 ? "login expired" : "error \(code)"))
                    }
                }
            }
        }
    }

    // HTTP 429: keep showing the last good numbers, marked stale, and back off before asking again.
    func rateLimited(_ a: String) {
        DispatchQueue.main.async {
            let wait = min((self.backoff[a]?.wait ?? 1800) * 2, 4 * 3600)
            self.backoff[a] = (Date().addingTimeInterval(wait), wait)
            if var prev = self.usage[a], !prev.limits.isEmpty, prev.error == nil {
                prev.stale = true
                self.usage[a] = prev
                self.updateRows()
            } else {
                self.store(a, Usage(error: "rate limited"))
            }
        }
    }

    func fetchCodex() {
        guard FileManager.default.fileExists(atPath: codexSessions.path) else { return }
        DispatchQueue.global().async { self.store(codexKey, readCodex() ?? Usage(error: "no data")) }
    }

    func store(_ a: String, _ u: Usage) {
        DispatchQueue.main.async {
            var u = u
            let prev = self.usage[a]
            if u.error == nil, let prev, !prev.limits.isEmpty,
               detectTicketUse(prev: prev.limits, now: u.limits) != nil {
                var t = readTickets()
                if let n = t[a], n > 0 { t[a] = n - 1; writeTickets(t) }
            }
            // A failed fetch keeps the last good numbers to compare against next time.
            if u.error != nil, let prev, prev.error == nil { u.limits = prev.limits }
            self.usage[a] = u
            self.updateRows()
            self.scheduleResetCheck()
        }
    }

    // Re-check usage just after the next quota reset on any account, so a freed-up account shows at once.
    func scheduleResetCheck() {
        let next = usage.values.flatMap { $0.limits.compactMap { $0.resets } }.filter { $0 > Date() }.min()
        guard let next else { return }
        let when = next.addingTimeInterval(30)
        if let t = resetTimer, t.isValid, t.fireDate <= when { return }
        resetTimer?.invalidate()
        resetTimer = Timer.scheduledTimer(withTimeInterval: when.timeIntervalSinceNow, repeats: false) { [weak self] _ in
            self?.resetTimer = nil
            self?.fetchAll()
        }
    }

    // Account with the most room: lowest session %, then lowest weekly %.
    func freest() -> String? {
        usage.filter { $0.value.error == nil && $0.value.session != nil && listAccounts().contains($0.key) }
            .min { ($0.value.session!, $0.value.week ?? 0) < ($1.value.session!, $1.value.week ?? 0) }?.key
    }

    func refresh() {
        let active = readActive()
        menu.removeAllItems()
        rows = [:]
        let header = NSMenuItem(title: "Claude Code 帳戶  (⌃⌥C)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let th = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        th.isEnabled = false
        menu.addItem(th)
        tableHeader = th
        for (i, a) in listAccounts().enumerated() {
            let mi = NSMenuItem(title: a, action: #selector(pick(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            mi.target = self
            mi.representedObject = a
            mi.keyEquivalentModifierMask = []  // while the menu is open, just press 1 / 2 / 3
            mi.state = a == active ? .on : .off
            menu.addItem(mi)
            rows[a] = mi
        }
        if FileManager.default.fileExists(atPath: codexSessions.path) {
            menu.addItem(.separator())
            let ch = NSMenuItem(title: "Codex", action: nil, keyEquivalent: "")
            ch.isEnabled = false
            menu.addItem(ch)
            let cx = NSMenuItem(title: codexKey, action: nil, keyEquivalent: "")
            menu.addItem(cx)
            rows[codexKey] = cx
        }
        menu.addItem(.separator())
        let best = NSMenuItem(title: "", action: #selector(pick(_:)), keyEquivalent: "0")
        best.target = self
        best.keyEquivalentModifierMask = []
        menu.addItem(best)
        bestItem = best
        let reload = NSMenuItem(title: "Refresh usage", action: #selector(reloadUsage), keyEquivalent: "r")
        reload.target = self
        reload.keyEquivalentModifierMask = []
        menu.addItem(reload)
        menu.addItem(.separator())
        let note = NSMenuItem(title: "轉完要開新 claude session 先生效", action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        updateRows()
    }

    // Fill in usage on the existing items, so results arriving while the menu is open show up live.
    // Laid out as a monospaced table: one row per account, % used + time to reset for 5h and Week.
    func updateRows() {
        let active = readActive()
        let mono = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let monoBold = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let accounts = (listAccounts() + [codexKey]).filter { rows[$0] != nil }
        // Columns: the 5-hour session and the weekly limit.
        let cols = ["5h", "Week"]
        func cell(_ l: Limit?) -> String {
            guard let l else { return "—" }
            let reset = l.resets.map { $0 <= Date() ? " now" : " " + fmtDur($0.timeIntervalSinceNow) } ?? ""
            return fmtPct(l.percent) + reset
        }
        let nameW = max(7, accounts.map(\.count).max() ?? 0) + 2
        var colW = cols.map { $0.count }
        for a in accounts {
            for (i, c) in cols.enumerated() { colW[i] = max(colW[i], cell(usage[a]?.limits.first { $0.label == c }).count) }
        }
        // Reset-ticket cell: "1 (5d2h)" = one reset, expires in 5d2h; "0" = none; "n/a" = server won't say here.
        // The server's count when it shows one, otherwise the count kept in ~/.claude_tickets.
        let kept = readTickets()
        func tickets(_ a: String) -> Int? { usage[a]?.tickets ?? kept[a] }
        func ticketCell(_ a: String) -> String { tickets(a).map { "\($0)" } ?? "–" }
        func pad(_ t: String, _ w: Int) -> String { t.padding(toLength: w + 3, withPad: " ", startingAt: 0) }
        // An error row spans the 5h and Week columns; widen Week if a message needs more room.
        let errors = accounts.map { a in usage[a].map { $0.error } ?? "loading…" }.compactMap { $0 }
        let spanW = (colW.reduce(0, +) + 3 * (colW.count - 1))
        if let longest = errors.map(\.count).max(), longest > spanW { colW[colW.count - 1] += longest - spanW }

        let head = NSMutableAttributedString(string: pad("Account", nameW - 3),
                                             attributes: [.font: monoBold, .foregroundColor: NSColor.secondaryLabelColor])
        for (i, c) in cols.enumerated() {
            head.append(NSAttributedString(string: pad(c, colW[i]),
                                           attributes: [.font: monoBold, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        // Ticket symbol in the header's grey (an emoji can't take a colour; an SF Symbol can).
        let cfg = NSImage.SymbolConfiguration(pointSize: monoBold.pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor]))
        if let img = NSImage(systemSymbolName: "ticket", accessibilityDescription: "Limit resets")?.withSymbolConfiguration(cfg) {
            let att = NSTextAttachment()
            att.image = img
            att.bounds = CGRect(x: 0, y: (monoBold.capHeight - img.size.height) / 2, width: img.size.width, height: img.size.height)
            head.append(NSAttributedString(attachment: att))
        } else {
            head.append(NSAttributedString(string: "Reset", attributes: [.font: monoBold, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        tableHeader?.attributedTitle = head

        for a in accounts {
            guard let mi = rows[a] else { continue }
            let u = usage[a]
            let row = NSMutableAttributedString(string: pad(a, nameW - 3),
                                                attributes: [.font: a == active ? monoBold : mono])
            if let u, u.error == nil {
                for (i, c) in cols.enumerated() {
                    let l = u.limits.first { $0.label == c }
                    row.append(NSAttributedString(string: pad(cell(l), colW[i]),
                                                  attributes: [.font: mono, .foregroundColor: color(l?.percent)]))
                }
                row.append(NSAttributedString(string: ticketCell(a), attributes: [.font: mono,
                    .foregroundColor: (tickets(a) ?? 0) > 0 ? NSColor.systemGreen : NSColor.secondaryLabelColor]))
                if u.stale {
                    row.append(NSAttributedString(string: " · stale", attributes: [.font: mono,
                        .foregroundColor: NSColor.tertiaryLabelColor]))
                } else if let at = u.asOf, Date().timeIntervalSince(at) > 3600 {
                    row.append(NSAttributedString(string: " · " + fmtDur(Date().timeIntervalSince(at)) + " ago",
                                                  attributes: [.font: mono, .foregroundColor: NSColor.tertiaryLabelColor]))
                }
            } else {
                let span = colW.reduce(0, +) + 3 * (colW.count - 1)
                row.append(NSAttributedString(string: pad(u?.error ?? "loading…", span),
                                              attributes: [.font: mono, .foregroundColor: NSColor.secondaryLabelColor]))
            }
            if u == nil || u?.error != nil {  // the ticket count shows on every row, errors included
                row.append(NSAttributedString(string: ticketCell(a), attributes: [.font: mono,
                    .foregroundColor: (tickets(a) ?? 0) > 0 ? NSColor.systemGreen : NSColor.secondaryLabelColor]))
            }
            mi.attributedTitle = row
            mi.state = a == active && a != codexKey ? .on : .off
        }
        if let best = bestItem {
            if let f = freest(), let s = usage[f]?.session {
                best.title = f == active ? "Already on the freest account (\(fmtPct(s)))" : "Switch to freest: \(f) (5h \(fmtPct(s)))"
                best.representedObject = f
                best.isEnabled = f != active
            } else {
                best.title = "Switch to freest: checking…"
                best.isEnabled = false
            }
        }
        let s = usage[active]?.session
        let label = "✳︎ \(active)" + (s.map { " " + fmtPct($0) } ?? "")
        item.button?.attributedTitle = NSAttributedString(string: label, attributes: [.foregroundColor: color(s)])
    }

    @objc func reloadUsage() { fetchAll(force: true) }

    @objc func pick(_ sender: NSMenuItem) {
        guard let a = sender.representedObject as? String else { return }
        try? (a + "\n").write(to: activeFile, atomically: true, encoding: .utf8)
        refresh()
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
