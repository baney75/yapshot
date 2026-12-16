import Foundation

/// Everything a user can configure. It lives in a plain JSON file, ~/.config/yapshot/config.json,
/// so people and agents can edit it directly; the app reloads it as soon as it changes, and the
/// Settings window writes the same file.
public struct Settings: Equatable {
    public var saveFolder: URL
    public var copyOnCapture: Bool
    public var showMenuBarIcon: Bool
    /// Global shortcuts by action (see `actions`). Empty means off.
    public var shortcuts: [String: String]
    /// Extra global shortcuts that run a shell command, e.g. ["cmd+shift+a": "~/bin/open-terminal"].
    public var commandHotkeys: [String: String]
    /// Editor tool keys, by tool name ("arrow": "a"). Missing tools keep their default letter.
    public var toolKeys: [String: String]
    /// "stable" or "nightly"; nil follows the channel this build came from (docs/updates.md).
    public var updateChannel: String?
    /// Look for updates on GitHub once a day. Off means Yapshot makes no network request at all.
    public var checkForUpdates = true
    /// With two or more screenshots copied lately, ⌘V shows a menu to choose which one to paste.
    public var choosePaste = false
    /// Lets programs on this Mac (the `yapshot` command, coding agents) take screenshots and start or
    /// stop recordings without a click. Off by default.
    public var agentControl = false
    /// Extra folders to read an app's log files from while it is recorded (⇧⌘D), by bundle ID or app
    /// name: ["com.t3tools.t3code": ["~/.t3/userdata/logs"]].
    public var appLogs: [String: [String]] = [:]
    /// Where voice notes are saved, with their `.meta` sidecars.
    public var voiceFolder: URL = Settings.defaultVoiceFolder
    public var voiceQuality: VoiceQuality = .aac
    /// Record two channels. Off suits the built-in microphone.
    public var voiceStereo = false

    // Always a directory URL, so it compares equal whether or not the folder exists yet.
    public static let defaultFolder = URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/Screenshots",
                                          isDirectory: true)
    public static let defaultVoiceFolder = URL(fileURLWithPath: NSHomeDirectory() + "/Music/Voice Notes", isDirectory: true)
    public static let defaultShortcut = "cmd+shift+s"
    public static let actions = ["captureRedact", "captureArea", "captureWindow", "captureScreen", "recordArea", "recordScreen", "recordApp",
                                 "voiceNote", "phonePhoto", "phoneVideo"]
    /// The record actions: pressed again while recording, any of them stops it.
    public static let recordActions: Set<String> = ["recordArea", "recordScreen", "recordApp"]
    public static let defaultShortcuts = ["captureRedact": "", "captureArea": defaultShortcut, "captureWindow": "",
                                          "captureScreen": "cmd+ctrl+shift+s", "recordArea": "cmd+shift+r",
                                          "recordScreen": "cmd+ctrl+shift+r", "recordApp": "cmd+shift+d",
                                          "voiceNote": "cmd+shift+m", "phonePhoto": "cmd+ctrl+y",
                                          "phoneVideo": "cmd+ctrl+v"]
    /// The 0.14.0 shortcut pair where voice notes briefly took ⇧⌘R from recordArea.
    static let legacyV14RecordAreaShortcut = "cmd+option+shift+r"
    static let legacyV14VoiceNoteShortcut = "cmd+shift+r"
    public static let channels = ["stable", "nightly"]
    public static let configURL = URL(fileURLWithPath: NSHomeDirectory() + "/.config/yapshot/config.json")
    public static let legacyBundleID = "com.baney.snapmark"

    /// Carry over preferences once. Permission prompts belong to the new signed app.
    public static func adoptLegacyDefaults(into defaults: UserDefaults = .standard,
                                           from domain: String = legacyBundleID) {
        let marker = "adoptedLegacyDefaults"
        guard !defaults.bool(forKey: marker) else { return }
        if let old = defaults.persistentDomain(forName: domain) {
            let keys = ["saveFolder", "copyOnCapture", "showMenuBarIcon", "captureShortcut",
                        "captureHotkeyEnabled", "commandHotkeys", "onboarded",
                        "recorderShortcutRestoreDone", "reportedTakenShortcuts", "loginItemMoveWanted"]
            for key in keys where defaults.object(forKey: key) == nil {
                if let value = old[key] { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: marker)
    }

    /// Earlier config locations, newest first.
    public static let legacyConfigURLs = ["shotate", "snapmark"].map {
        URL(fileURLWithPath: NSHomeDirectory() + "/.config/\($0)/config.json")
    }

    /// Copies the config from an older name into place the first time Yapshot runs, so shortcuts and
    /// folders carry over. The newest old file wins and is left where it was. Returns true when it copied.
    @discardableResult
    public static func adoptLegacyConfig(from olds: [URL] = legacyConfigURLs, to new: URL = configURL) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: new.path), let old = olds.first(where: { fm.fileExists(atPath: $0.path) }) else { return false }
        do {
            try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: old, to: new)
            return true
        } catch {
            return false
        }
    }

    public init(saveFolder: URL = Settings.defaultFolder, copyOnCapture: Bool = true, showMenuBarIcon: Bool = true,
                shortcuts: [String: String] = Settings.defaultShortcuts, commandHotkeys: [String: String] = [:],
                toolKeys: [String: String] = [:]) {
        self.saveFolder = saveFolder
        self.copyOnCapture = copyOnCapture
        self.showMenuBarIcon = showMenuBarIcon
        self.shortcuts = shortcuts
        self.commandHotkeys = commandHotkeys
        self.toolKeys = toolKeys
    }

    /// The area-capture shortcut, or nil when it is turned off.
    public var captureShortcut: Shortcut? { shortcuts["captureArea"].flatMap(Shortcut.init) }

    public func shortcut(_ action: String) -> Shortcut? { shortcuts[action].flatMap(Shortcut.init) }

    // MARK: Tool keys

    /// The single key that picks a tool in the editor.
    public func key(for tool: Tool) -> String { resolvedToolKeys[tool] ?? tool.rawValue }

    public func tool(forKey k: String) -> Tool? { resolvedToolKeys.first { $0.value == k }?.key }

    static func isToolKey(_ k: String) -> Bool { k.count == 1 && k.first!.isLetter && k.first!.isASCII }

    /// Tools added after people already had config files. A file that doesn't mention one predates
    /// it, so a key the person chose wins over its default, and the new tool takes a free letter.
    static let lateTools: Set<Tool> = [.pen, .line]

    /// Every tool's key, guaranteed unique so every tool stays reachable. A custom key is dropped
    /// (the tool keeps its default) when it isn't a letter, when an earlier tool already claimed it,
    /// or when it is the default of a tool that has no custom key (unless that tool is newer than the
    /// file, see `lateTools`). Dropping one custom key can expose another clash, so this repeats until
    /// nothing changes.
    public var resolvedToolKeys: [Tool: String] {
        var custom: [Tool: String] = [:]
        for t in Tool.allCases {
            if let k = toolKeys[t.title.lowercased()]?.lowercased(), Settings.isToolKey(k), k != t.rawValue { custom[t] = k }
        }
        let yields = Set(Settings.lateTools.filter { toolKeys[$0.title.lowercased()] == nil })
        var changed = true
        while changed {
            changed = false
            var claimed: Set<String> = []
            for t in Tool.allCases {
                guard let k = custom[t] else { continue }
                let stealsDefault = Tool.allCases.contains { $0 != t && custom[$0] == nil && !yields.contains($0) && $0.rawValue == k }
                if claimed.contains(k) || stealsDefault { custom[t] = nil; changed = true } else { claimed.insert(k) }
            }
        }
        var keys = Dictionary(uniqueKeysWithValues: Tool.allCases.map { ($0, custom[$0] ?? $0.rawValue) })
        for t in Tool.allCases where yields.contains(t) && custom[t] == nil && custom.values.contains(t.rawValue) {
            let used = Set(keys.values)
            keys[t] = "abcdefghijklmnopqrstuvwxyz".map(String.init).first { !used.contains($0) }
        }
        return keys
    }

    /// Spells out every tool key, the way the file stores them, so memory and disk compare equal.
    public mutating func normalize() {
        toolKeys = Dictionary(uniqueKeysWithValues: resolvedToolKeys.map { ($0.key.title.lowercased(), $0.value) })
    }

    // MARK: File

    /// Reads a config file. Missing keys keep their defaults and unknown keys are ignored, so a
    /// hand-edited file with only one setting in it works. Throws when the JSON itself is broken.
    public static func load(from url: URL = Settings.configURL) throws -> Settings {
        try loadReporting(from: url).settings
    }

    /// `load`, and whether this load migrated the 0.14.0 shortcut pair back (only with `migrate`,
    /// and only when `recordArea` is still ⌥⇧⌘R and `voiceNote` is still ⇧⌘R). The caller then
    /// writes those two keys with `writeVoiceNoteShortcuts` and stops passing `migrate`, so a later
    /// hand edit is never overridden.
    public static func loadReporting(from url: URL = Settings.configURL,
                                     migrate: Bool = true) throws -> (settings: Settings, migrated: Bool) {
        let data = try Data(contentsOf: url)
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt,
                             userInfo: [NSLocalizedDescriptionKey: "The config file must be a JSON object."])
        }
        var s = Settings()
        if let path = o["saveFolder"] as? String, !path.isEmpty {
            s.saveFolder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let b = o["copyOnCapture"] as? Bool { s.copyOnCapture = b }
        if let b = o["showMenuBarIcon"] as? Bool { s.showMenuBarIcon = b }
        if let m = o["shortcuts"] as? [String: String] {
            for a in actions { if let v = m[a] { s.shortcuts[a] = Shortcut(v) != nil ? v.lowercased() : "" } }
        }
        if let m = o["commands"] as? [String: String] { s.commandHotkeys = m.filter { Shortcut($0.key) != nil } }
        let written = Set((o["shortcuts"] as? [String: Any] ?? [:]).keys)
        let migrated = migrate ? s.restoreRecorderShortcut(written: written) : false
        s.yieldNewDefaults(written: written)
        if let m = o["toolKeys"] as? [String: String] { s.toolKeys = m.mapValues { $0.lowercased() } }
        if let c = (o["updateChannel"] as? String)?.lowercased(), Settings.channels.contains(c) { s.updateChannel = c }
        if let b = o["checkForUpdates"] as? Bool { s.checkForUpdates = b }
        if let b = o["choosePaste"] as? Bool { s.choosePaste = b }
        if let b = o["agentControl"] as? Bool { s.agentControl = b }
        if let m = o["appLogs"] as? [String: Any] {
            s.appLogs = m.compactMapValues { ($0 as? [String]) ?? ($0 as? String).map { [$0] } }
        }
        if let path = o["voiceFolder"] as? String, !path.isEmpty {
            s.voiceFolder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let q = (o["voiceQuality"] as? String).flatMap({ VoiceQuality(rawValue: $0.lowercased()) }) { s.voiceQuality = q }
        if let b = o["voiceStereo"] as? Bool { s.voiceStereo = b }
        return (s, migrated)
    }

    /// Writes only `shortcuts.recordArea` and `shortcuts.voiceNote` into the file and keeps every other
    /// key exactly as it was, including entries this build can't read.
    public func writeVoiceNoteShortcuts(to url: URL = Settings.configURL) throws {
        guard var o = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt,
                             userInfo: [NSLocalizedDescriptionKey: "The config file must be a JSON object."])
        }
        var keys = o["shortcuts"] as? [String: Any] ?? [:]
        keys["recordArea"] = shortcuts["recordArea"] ?? ""
        keys["voiceNote"] = shortcuts["voiceNote"] ?? ""
        o["shortcuts"] = keys
        let data = try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    /// The file as Yapshot writes it: every setting spelled out, with a pointer to the docs.
    public func json() -> Data {
        let home = NSHomeDirectory()
        func tilde(_ u: URL) -> String { u.path.hasPrefix(home + "/") ? "~" + u.path.dropFirst(home.count) : u.path }
        var tools: [String: String] = [:]
        for (t, k) in resolvedToolKeys { tools[t.title.lowercased()] = k }
        var o: [String: Any] = [
            "_help": "Yapshot settings. Edit and save; Yapshot reloads right away. "
                + "Docs: https://github.com/baney75/yapshot#configuration",
            "saveFolder": tilde(saveFolder),
            "copyOnCapture": copyOnCapture,
            "showMenuBarIcon": showMenuBarIcon,
            "shortcuts": shortcuts,
            "commands": commandHotkeys,
            "toolKeys": tools,
            "checkForUpdates": checkForUpdates,
            "choosePaste": choosePaste,
            "agentControl": agentControl,
            "appLogs": appLogs,
            "voiceFolder": tilde(voiceFolder),
            "voiceQuality": voiceQuality.rawValue,
            "voiceStereo": voiceStereo,
        ]
        if let updateChannel { o["updateChannel"] = updateChannel }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            ?? Data()
    }

    public func save(to url: URL = Settings.configURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try json().write(to: url, options: .atomic)
    }

    /// Settings from before the config file existed.
    public static func migrated(from d: UserDefaults) -> Settings {
        var s = Settings()
        if let path = d.string(forKey: "saveFolder"), !path.isEmpty {
            s.saveFolder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if d.object(forKey: "copyOnCapture") != nil { s.copyOnCapture = d.bool(forKey: "copyOnCapture") }
        if d.object(forKey: "showMenuBarIcon") != nil { s.showMenuBarIcon = d.bool(forKey: "showMenuBarIcon") }
        if let k = d.string(forKey: "captureShortcut"), Shortcut(k) != nil { s.shortcuts["captureArea"] = k }
        if d.object(forKey: "captureHotkeyEnabled") != nil, !d.bool(forKey: "captureHotkeyEnabled") {
            s.shortcuts["captureArea"] = ""
        }
        s.commandHotkeys = d.dictionary(forKey: "commandHotkeys") as? [String: String] ?? [:]
        s.yieldNewDefaults(written: ["captureArea"])
        return s
    }

    /// In 0.14.0, voice notes briefly took ⇧⌘R and moved area recording to ⌥⇧⌘R. A config file that
    /// still has that exact 0.14.0 pair (`recordArea` = ⌥⇧⌘R and `voiceNote` = ⇧⌘R) migrates once
    /// back to `recordArea` = ⇧⌘R and `voiceNote` = ⇧⌘M. Any customized shortcut stays untouched,
    /// and neither key steals a shortcut already used by another action or command.
    @discardableResult
    mutating func restoreRecorderShortcut(written: Set<String>) -> Bool {
        guard written.contains("recordArea"), written.contains("voiceNote"),
              shortcut("recordArea") == Shortcut(Settings.legacyV14RecordAreaShortcut),
              shortcut("voiceNote") == Shortcut(Settings.legacyV14VoiceNoteShortcut),
              let recDefault = Settings.defaultShortcuts["recordArea"], let recTarget = Shortcut(recDefault),
              let micDefault = Settings.defaultShortcuts["voiceNote"], let micTarget = Shortcut(micDefault)
        else { return false }
        let recTaken = Settings.actions.contains {
            $0 != "recordArea" && $0 != "voiceNote" && written.contains($0) && shortcut($0) == recTarget
        } || commandHotkeys.keys.contains { Shortcut($0) == recTarget }
        let micTaken = Settings.actions.contains {
            $0 != "recordArea" && $0 != "voiceNote" && written.contains($0) && shortcut($0) == micTarget
        } || commandHotkeys.keys.contains { Shortcut($0) == micTarget }
        if !recTaken { shortcuts["recordArea"] = recDefault }
        shortcuts["voiceNote"] = micTaken ? "" : micDefault
        return true
    }

    /// An action the saved settings don't mention (`written` lists those they do) gets its default
    /// keys only if they aren't already used for something else, so an upgrade never takes over
    /// someone's own shortcut.
    mutating func yieldNewDefaults(written: Set<String>) {
        for a in Settings.actions where !written.contains(a) {
            guard let mine = shortcut(a) else { continue }
            let taken = Settings.actions.contains { $0 != a && written.contains($0) && shortcut($0) == mine }
                || commandHotkeys.keys.contains { Shortcut($0) == mine }
            if taken { shortcuts[a] = "" }
        }
    }

    /// "Yapshot 2026-10-10 at 14.03.22.png" in the save folder; adds " 2", " 3" on a clash.
    public func newCaptureURL(date: Date = Date()) -> URL { newURL("Yapshot", "png", date) }

    /// "Yapshot Recording 2026-10-10 at 14.03.22.mp4" in the save folder; adds " 2", " 3" on a clash.
    public func newRecordingURL(date: Date = Date()) -> URL { newURL("Yapshot Recording", "mp4", date) }

    public func newPhoneVideoURL() -> URL { newURL("Yapshot iPhone", "mov", Date()) }

    /// "Voice Note 2026-10-10 at 14.03.22.m4a" in the voice notes folder; adds " 2", " 3" on a clash.
    public func newVoiceNoteURL(date: Date = Date()) -> URL { newURL("Voice Note", voiceQuality.ext, date, in: voiceFolder) }

    private func newURL(_ name: String, _ ext: String, _ date: Date, in folder: URL? = nil) -> URL {
        let saveFolder = folder ?? saveFolder
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(name) \(f.string(from: date))"
        var url = saveFolder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = saveFolder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }
}

/// Parses "cmd+shift+a" style shortcuts into a key and modifier set.
public struct Shortcut: Equatable, Hashable {
    public enum Modifier: String, CaseIterable { case cmd, shift, option, control }
    public let key: String
    public let modifiers: Set<Modifier>

    public init?(_ text: String) {
        var mods = Set<Modifier>()
        var key: String?
        for raw in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch raw {
            case "cmd", "command", "⌘": mods.insert(.cmd)
            case "shift", "⇧": mods.insert(.shift)
            case "opt", "option", "alt", "⌥": mods.insert(.option)
            case "ctrl", "control", "⌃": mods.insert(.control)
            default:
                guard key == nil, Shortcut.supportedKeys.contains(raw) else { return nil }
                key = raw
            }
        }
        guard let k = key, !mods.isEmpty else { return nil }
        self.key = k
        self.modifiers = mods
    }

    /// How macOS menus show it: "⌃⌥⇧⌘S".
    public var displayString: String {
        let glyphs: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.cmd, "⌘")]
        let named = ["space": "Space", "return": "↩", "escape": "⎋", "tab": "⇥"]
        return glyphs.filter { modifiers.contains($0.0) }.map(\.1).joined() + (named[key] ?? key.uppercased())
    }

    /// Keys a global shortcut can use: letters, digits, and a few named keys.
    public static let supportedKeys: Set<String> = Set("abcdefghijklmnopqrstuvwxyz0123456789".map(String.init))
        .union(["space", "return", "escape", "tab", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10",
                "f11", "f12"])
}
