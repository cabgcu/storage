import AppKit
import Carbon
import CoreGraphics
import Foundation
import OpenDirectory
import Security

// MARK: - Password storage (login keychain)

enum PasswordStore {
    private static let service = "local.faceunlock"

    private static func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(_ password: String, account: String) throws {
        SecItemDelete(baseQuery(account) as CFDictionary)
        var item = baseQuery(account)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrLabel as String] = "FaceUnlock login password"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw CLIError("Could not save to Keychain (error \(status)).") }
    }

    /// Never shows a Keychain prompt: at the lock screen nobody could answer it.
    static func load(account: String) throws -> String {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw CLIError("Could not read the saved password from Keychain (error \(status)). Run `faceunlock set-password` with the installed app.")
        }
        return password
    }

    static func delete(account: String) -> Bool {
        SecItemDelete(baseQuery(account) as CFDictionary) == errSecSuccess
    }
}

enum PasswordCheck {
    case correct, wrong, unknown
}

/// Checks a password against the local account, so we never save a wrong one.
func checkLoginPassword(_ password: String, user: String) -> PasswordCheck {
    guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
          let record = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) else {
        return .unknown
    }
    return (try? record.verifyPassword(password)) != nil ? .correct : .wrong
}

// MARK: - Screen state and typing

/// Accessibility (what System Settings shows) or the narrower "post events" grant.
func canType() -> Bool {
    AXIsProcessTrusted() || CGPreflightPostEventAccess()
}

func requestTypingPermission() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
    _ = CGRequestPostEventAccess()
}

func screenIsLocked() -> Bool {
    guard let info = CGSessionCopyCurrentDictionary() as NSDictionary? as? [String: Any] else { return false }
    return (info["CGSSessionScreenIsLocked"] as? Bool) ?? false
}

/// Types text by pressing the real keys for each character on the current
/// keyboard layout (with Shift/Option as needed). Secure password fields can
/// ignore synthetic "unicode string" events, so those are only a last resort.
enum KeyTyper {
    private static let shiftKeyCode: CGKeyCode = 56
    private static let optionKeyCode: CGKeyCode = 58

    static func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyMap = currentLayoutKeyMap()
        for character in text {
            if let (keyCode, flags) = keyMap[character] {
                press(keyCode, flags: flags, source: source)
            } else {
                typeUnicode(character, source: source)
            }
        }
    }

    /// Wakes the lock screen's password field and clears it. On a freshly woken
    /// Mac the first key press only reveals the field, so a password typed straight
    /// away would lose its first character.
    static func prepareField() {
        let source = CGEventSource(stateID: .hidSystemState)
        post(shiftKeyCode, down: true, flags: .maskShift, source: source)
        post(shiftKeyCode, down: false, flags: [], source: source)
        usleep(700_000)
        let aKey = currentLayoutKeyMap()["a"]?.0 ?? 0
        post(55, down: true, flags: .maskCommand, source: source)          // Command down
        post(aKey, down: true, flags: .maskCommand, source: source)        // Command-A: select all
        post(aKey, down: false, flags: .maskCommand, source: source)
        post(55, down: false, flags: [], source: source)                   // Command up
        press(0x33, flags: [], source: source)                             // Delete
        usleep(200_000)
    }

    static func pressReturn() {
        press(0x24, flags: [], source: CGEventSource(stateID: .hidSystemState))
    }

    /// Characters the current layout can type, mapped to key code + modifiers.
    static func currentLayoutKeyMap() -> [Character: (CGKeyCode, CGEventFlags)] {
        guard let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPointer = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return [:]
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        let modifierCombos: [(UInt32, CGEventFlags)] = [
            (0, []),
            (UInt32(shiftKey >> 8) & 0xFF, .maskShift),
            (UInt32(optionKey >> 8) & 0xFF, .maskAlternate),
            (UInt32((shiftKey | optionKey) >> 8) & 0xFF, [.maskShift, .maskAlternate]),
        ]
        var map: [Character: (CGKeyCode, CGEventFlags)] = [:]
        layoutData.withUnsafeBytes { raw in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for (modifiers, flags) in modifierCombos {
                for keyCode in 0..<128 {
                    var deadKeyState: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown),
                                                modifiers, UInt32(LMGetKbdType()),
                                                OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                                                &deadKeyState, chars.count, &length, &chars)
                    guard status == noErr, length == 1,
                          let character = String(utf16CodeUnits: chars, count: length).first,
                          map[character] == nil else { continue }
                    map[character] = (CGKeyCode(keyCode), flags)
                }
            }
        }
        return map
    }

    private static func post(_ keyCode: CGKeyCode, down: Bool, flags: CGEventFlags, source: CGEventSource?) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        usleep(15_000)
    }

    private static func press(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) {
        var held: CGEventFlags = []
        if flags.contains(.maskShift) { held.insert(.maskShift); post(shiftKeyCode, down: true, flags: held, source: source) }
        if flags.contains(.maskAlternate) { held.insert(.maskAlternate); post(optionKeyCode, down: true, flags: held, source: source) }
        post(keyCode, down: true, flags: held, source: source)
        post(keyCode, down: false, flags: held, source: source)
        if flags.contains(.maskAlternate) { held.remove(.maskAlternate); post(optionKeyCode, down: false, flags: held, source: source) }
        if flags.contains(.maskShift) { held.remove(.maskShift); post(shiftKeyCode, down: false, flags: held, source: source) }
    }

    private static func typeUnicode(_ character: Character, source: CGEventSource?) {
        var units = Array(String(character).utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}

private func stamp(_ message: String) {
    let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
    say("[\(time)] \(message)")
}

// MARK: - Commands

func setPassword() throws {
    let user = NSUserName()
    guard let raw = getpass("Mac login password for \(user): ") else { throw CLIError("No password entered.") }
    let password = String(cString: raw)
    guard !password.isEmpty else { throw CLIError("No password entered.") }

    switch checkLoginPassword(password, user: user) {
    case .correct: break
    case .wrong: throw CLIError("That isn't your login password. Nothing was saved.")
    case .unknown: say("warning: could not check the password with the system; saving it anyway.")
    }
    try PasswordStore.save(password, account: user)
    say("Saved to your login keychain (item \"FaceUnlock login password\").")
}

func forgetPassword() {
    say(PasswordStore.delete(account: NSUserName()) ? "Removed the saved password." : "No saved password found.")
}

/// Tests only the typing part: lock the screen, and it types your saved password.
func unlockTest() throws {
    let password = try PasswordStore.load(account: NSUserName())
    if !canType() {
        requestTypingPermission()
        throw CLIError("Allow your terminal app in System Settings > Privacy & Security > Accessibility, then run this again.")
    }
    say("Lock your screen now (Control-Command-Q). About 8 seconds after it locks, I'll type your password.")
    let start = Date()
    while !screenIsLocked() {
        guard Date().timeIntervalSince(start) < 60 else { throw CLIError("The screen didn't lock within 60 seconds.") }
        Thread.sleep(forTimeInterval: 0.5)
    }
    Thread.sleep(forTimeInterval: 8)
    guard screenIsLocked() else { throw CLIError("Screen was unlocked before the test ran.") }
    KeyTyper.prepareField()
    KeyTyper.type(password)
    KeyTyper.pressReturn()
    Thread.sleep(forTimeInterval: 4)
    say(screenIsLocked() ? "FAILED: the screen is still locked, so macOS ignored the typed keys."
                         : "SUCCESS: typing the password unlocked the screen.")
}

// MARK: - Background agent

final class UnlockAgent {
    private var options: Options
    private var isLocked = screenIsLocked()
    private var lockedAt: Date?
    private var scanTask: Task<Void, Never>?
    private var typingDisabled = false
    private let gracePeriod: TimeInterval = 10   // ignore wakes right after you lock on purpose
    private var observers: [NSObjectProtocol] = []
    private var displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    private var pollTimer: Timer?

    init(options: Options) {
        var o = options
        o.timeout = 20
        o.requireBlink = true
        self.options = o
    }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [unowned self] _ in
            self.isLocked = true
            self.lockedAt = Date()
            stamp("screen locked")
        })
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [unowned self] _ in
            self.isLocked = false
            self.typingDisabled = false
            self.scanTask?.cancel()
            stamp("screen unlocked")
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [unowned self] _ in
            self.trigger("display woke")
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [unowned self] _ in
            self.trigger("Mac woke from sleep")
        })
        // Backup for the notifications above: check once a second whether the
        // display went to sleep and came back.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
            guard asleep != self.displayAsleep else { return }
            self.displayAsleep = asleep
            if asleep {
                stamp("display went to sleep")
            } else {
                self.trigger("display woke (detected by polling)")
            }
        }
        stamp("agent running (screen \(isLocked ? "locked" : "unlocked"))")
    }

    private func trigger(_ reason: String) {
        guard isLocked || screenIsLocked() else {
            stamp("\(reason): screen is unlocked, nothing to do")
            return
        }
        isLocked = true
        guard scanTask == nil else {
            stamp("\(reason): already scanning")
            return
        }
        guard !typingDisabled else {
            stamp("\(reason): skipped, auto-unlock is paused until you unlock manually")
            return
        }
        if let lockedAt, Date().timeIntervalSince(lockedAt) < gracePeriod {
            stamp("\(reason): skipped, the screen was locked only seconds ago")
            return
        }
        stamp("\(reason): looking for your face")
        let options = self.options
        scanTask = Task.detached {
            let matched: Bool
            do {
                matched = try await verify(options)
            } catch {
                stamp("scan error: \(error)")
                matched = false
            }
            DispatchQueue.main.async { self.scanFinished(matched: matched) }
        }
    }

    private func scanFinished(matched: Bool) {
        scanTask = nil
        guard matched else {
            stamp("no match, type your password as usual")
            return
        }
        guard isLocked, screenIsLocked() else {
            stamp("matched, but the screen is no longer locked; not typing anything")
            return
        }
        guard canType() else {
            stamp("matched, but FaceUnlock is not allowed to type: turn it on in System Settings > Privacy & Security > Accessibility, then restart the agent")
            return
        }
        do {
            let password = try PasswordStore.load(account: NSUserName())
            KeyTyper.prepareField()
            KeyTyper.type(password)
            KeyTyper.pressReturn()
            stamp("matched, typed password")
        } catch {
            stamp("\(error)")
            return
        }
        // If we're still locked, the password was rejected or the keys were ignored.
        // Don't keep retrying: repeated wrong passwords can trigger an account lockout.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if self.isLocked && screenIsLocked() {
                self.typingDisabled = true
                stamp("still locked after typing; auto-unlock paused until you unlock manually. If you changed your Mac password, run set-password again.")
            }
        }
    }
}

func runAgent(_ options: Options) -> Never {
    stamp("permissions: accessibility \(AXIsProcessTrusted() ? "yes" : "no"), post events \(CGPreflightPostEventAccess() ? "yes" : "no")")
    if !canType() {
        requestTypingPermission()
        stamp("needs Accessibility permission: System Settings > Privacy & Security > Accessibility > FaceUnlock")
    }
    Task {
        let camera = await Camera.requestAccess()
        stamp(camera ? "camera access OK" : "needs Camera permission: System Settings > Privacy & Security > Camera > FaceUnlock")
    }
    do {
        _ = try PasswordStore.load(account: NSUserName())
        stamp("saved password found")
    } catch {
        stamp("\(error)")
    }
    if !FileManager.default.fileExists(atPath: options.store.path) {
        stamp("no face enrolled at \(options.store.path); run `faceunlock enroll`")
    }

    // Background tools don't always get workspace sleep/wake notifications
    // unless the app object exists.
    _ = NSApplication.shared

    let agent = UnlockAgent(options: options)
    agent.start()
    withExtendedLifetime(agent) {
        RunLoop.main.run()
    }
    exit(0)
}
