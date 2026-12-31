import Testing
import Foundation
import AppKit
@testable import CliporaCore

@Suite("Capture policy: exclusions, privacy switches, self-write loop")
struct PrivacyPolicyTests {

    private func evaluate(_ snapshot: ClipboardSnapshot,
                          source: CaptureSource,
                          prefs: Preferences = Preferences(),
                          now: Date = TestSupport.date(100),
                          previous: Date? = nil,
                          lastOwnWrite: Int? = nil,
                          limits: CaptureLimits = .default) -> CaptureOutcome {
        var config = ClipboardCaptureConfig(preferences: prefs, limits: limits)
        config.previousChangeAt = previous
        config.lastOwnWriteChangeCount = lastOwnWrite
        return ClipboardCapture.evaluate(snapshot: snapshot, source: source, config: config, now: now)
    }

    @Test("excluded apps are not captured; removing the exclusion restores capture (E-17)")
    func excludedApps() throws {
        var prefs = Preferences()
        let textEdit = ExcludedApp(name: "TextEdit", bundleID: "com.apple.TextEdit")

        prefs.excludeApps = ExcludedApp.defaults(onePasswordInstalled: true)
        let fromOnePassword = evaluate(TestSupport.textSnapshot("secret note"), source: TestSupport.source("1Password", bundle: "com.1password.1password"), prefs: prefs)
        #expect(fromOnePassword.clip == nil)
        #expect(fromOnePassword.rejection == .excludedApp("1Password"))

        let fromKeychain = evaluate(TestSupport.textSnapshot("secret"), source: TestSupport.source("钥匙串访问", bundle: "com.apple.keychainaccess"), prefs: prefs)
        #expect(fromKeychain.clip == nil)
        #expect(fromKeychain.rejection == .excludedApp("钥匙串访问"))

        // Apple's Passwords app, on the default list and still recognized once taken off it.
        prefs.excludeApps = ExcludedApp.defaults(onePasswordInstalled: false, hasPasswordsApp: true)
        let passwords = TestSupport.source("Passwords", bundle: "com.apple.Passwords")
        #expect(evaluate(TestSupport.textSnapshot("secret"), source: passwords, prefs: prefs).rejection == .excludedApp("Passwords"))
        prefs.excludeApps = []
        #expect(evaluate(TestSupport.textSnapshot("secret"), source: passwords, prefs: prefs).rejection == .passwordManagerSource("Passwords"))
        let menuBar = TestSupport.source("Passwords", bundle: "com.apple.Passwords.MenuBarExtra")
        #expect(evaluate(TestSupport.textSnapshot("secret"), source: menuBar, prefs: prefs).rejection == .passwordManagerSource("Passwords"))

        // TextEdit not excluded by default → captured
        let allowed = evaluate(TestSupport.textSnapshot("normal text"), source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"), prefs: prefs)
        #expect(allowed.didCapture)

        // Add TextEdit to excludeApps → skipped (name or bundle id)
        prefs.excludeApps.append(textEdit)
        let blockedByBundle = evaluate(TestSupport.textSnapshot("normal text"), source: TestSupport.source("任意名称", bundle: "com.apple.TextEdit"), prefs: prefs)
        #expect(blockedByBundle.clip == nil)
        #expect(blockedByBundle.rejection == .excludedApp("任意名称"))
        let blockedByName = evaluate(TestSupport.textSnapshot("normal text"), source: TestSupport.source("TextEdit", bundle: nil), prefs: prefs)
        #expect(blockedByName.clip == nil)

        // Remove → captured again
        prefs.excludeApps.removeAll { $0.name == "TextEdit" }
        let restored = evaluate(TestSupport.textSnapshot("normal text"), source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"), prefs: prefs)
        #expect(restored.didCapture)
    }

    @Test("ignorePasswords blocks concealed marker, password types and password managers; off restores capture (E-18 / AC-47)")
    func ignorePasswords() throws {
        var prefs = Preferences()
        #expect(prefs.ignorePasswords == true)

        // ConcealedType marker
        let concealed = TestSupport.textSnapshot("hunter2-secret", extra: [(PasteboardMarkers.concealed, Data("1".utf8))])
        let concealedOutcome = evaluate(concealed, source: TestSupport.source(), prefs: prefs)
        #expect(concealedOutcome.clip == nil)
        #expect(concealedOutcome.rejection == .concealedContent)

        // .password-like type
        let passwordType = TestSupport.textSnapshot("hunter2-secret", extra: [(PasteboardMarkers.password, Data("1".utf8))])
        let passwordOutcome = evaluate(passwordType, source: TestSupport.source(), prefs: prefs)
        #expect(passwordOutcome.clip == nil)
        #expect(passwordOutcome.rejection == .passwordType("org.nspasteboard.password"))

        // Another password-manager style type containing "password"
        let customPasswordType = TestSupport.textSnapshot("hunter2-secret", extra: [(NSPasteboard.PasteboardType("com.example.password"), Data("1".utf8))])
        #expect(evaluate(customPasswordType, source: TestSupport.source(), prefs: prefs).rejection == .passwordType("com.example.password"))

        prefs.excludeApps = ExcludedApp.defaults(onePasswordInstalled: true)
        let fromManager = evaluate(TestSupport.textSnapshot("plain looking"), source: TestSupport.source("1Password", bundle: "com.1password.1password"), prefs: prefs)
        #expect(fromManager.rejection == .excludedApp("1Password")) // excluded list takes precedence

        prefs.excludeApps.removeAll()
        let fromManager2 = evaluate(TestSupport.textSnapshot("plain looking"), source: TestSupport.source("Bitwarden", bundle: "com.bitwarden.desktop"), prefs: prefs)
        #expect(fromManager2.rejection == .passwordManagerSource("Bitwarden"))
        let fromManager3 = evaluate(TestSupport.textSnapshot("plain looking"), source: TestSupport.source("未知", bundle: "com.1password.1password"), prefs: prefs)
        #expect(fromManager3.rejection == .passwordManagerSource("未知"))

        // Switch off: except excluded apps, everything is captured as normal
        prefs.ignorePasswords = false
        let offConcealed = evaluate(concealed, source: TestSupport.source(), prefs: prefs)
        #expect(offConcealed.didCapture)
        let offPasswordType = evaluate(passwordType, source: TestSupport.source(), prefs: prefs)
        #expect(offPasswordType.didCapture)
        let offManager = evaluate(TestSupport.textSnapshot("plain looking"), source: TestSupport.source("Bitwarden", bundle: "com.bitwarden.desktop"), prefs: prefs)
        #expect(offManager.didCapture)

        // Excluded apps still apply when the switch is off
        var excluded = Preferences()
        excluded.ignorePasswords = false
        excluded.excludeApps.append(ExcludedApp(name: "TextEdit", bundleID: "com.apple.TextEdit"))
        let stillExcluded = evaluate(TestSupport.textSnapshot("hi"), source: TestSupport.source(), prefs: excluded)
        #expect(stillExcluded.rejection == .excludedApp("TextEdit"))
    }

    @Test("password heuristic: random-looking tokens from browsers are filtered; normal text is kept (conservative)")
    func passwordHeuristic() throws {
        var prefs = Preferences()
        let safari = TestSupport.source("Safari", bundle: "com.apple.Safari")
        let token = "Xk9#mP2$vL7@qR"
        let random = evaluate(TestSupport.textSnapshot(token), source: safari, prefs: prefs)
        #expect(random.clip == nil)
        #expect(random.rejection == .passwordHeuristic)
        #expect(random.logs.contains { $0.contains("不保证") })

        let sentence = evaluate(TestSupport.textSnapshot("这是一段普通的笔记，不是密码。Hello world 123"), source: safari, prefs: prefs)
        #expect(sentence.didCapture)

        let email = evaluate(TestSupport.textSnapshot("Name@Example.com"), source: safari, prefs: prefs)
        #expect(email.didCapture)

        // Non-browser source is not heuristically filtered
        let terminal = evaluate(TestSupport.textSnapshot(token), source: TestSupport.source("终端", bundle: "com.apple.Terminal"), prefs: prefs)
        #expect(terminal.didCapture)

        // Switch off disables heuristic
        prefs.ignorePasswords = false
        let off = evaluate(TestSupport.textSnapshot(token), source: safari, prefs: prefs)
        #expect(off.didCapture)

        // URLs (link kind) are never treated as passwords
        let link = evaluate(TestSupport.textSnapshot("https://example.com/aB3#xY9@zQ2"), source: safari, prefs: prefs)
        #expect(link.clip?.kind == .link)

        // Direct heuristic checks
        let config = ClipboardCaptureConfig(preferences: Preferences())
        #expect(PasswordHeuristic.looksLikePassword("Xk9#mP2$vL7@qR", sourceBundleID: "com.apple.Safari", sourceName: "Safari", config: config))
        #expect(!PasswordHeuristic.looksLikePassword("short1A!", sourceBundleID: "com.apple.Safari", sourceName: "Safari", config: config))
        #expect(!PasswordHeuristic.looksLikePassword("alllowercaseletters123", sourceBundleID: "com.apple.Safari", sourceName: "Safari", config: config))
        #expect(!PasswordHeuristic.looksLikePassword("Xk9#mP2$vL7@qR", sourceBundleID: "com.apple.Terminal", sourceName: "终端", config: config))
    }

    @Test("ignoreAutoGenerated default off saves markers; on blocks markers and rapid writes (E-19 / AC-48)")
    func ignoreAutoGenerated() throws {
        var prefs = Preferences()
        #expect(prefs.ignoreAutoGenerated == false)

        let autoMarked = TestSupport.textSnapshot("auto generated 1", extra: [(PasteboardMarkers.autoGenerated, Data("1".utf8))])
        let transient = TestSupport.textSnapshot("auto generated 2", extra: [(PasteboardMarkers.transient, Data("1".utf8))])

        // Off (default): marker items saved as normal
        #expect(evaluate(autoMarked, source: TestSupport.source(), prefs: prefs).didCapture)
        #expect(evaluate(transient, source: TestSupport.source(), prefs: prefs).didCapture)
        // Rapid writes also saved when off
        let rapidOff = evaluate(TestSupport.textSnapshot("rapid"), source: TestSupport.source(), prefs: prefs, now: TestSupport.date(100), previous: TestSupport.date(99.9))
        #expect(rapidOff.didCapture)

        // On: markers blocked
        prefs.ignoreAutoGenerated = true
        let blockedAuto = evaluate(autoMarked, source: TestSupport.source(), prefs: prefs)
        #expect(blockedAuto.clip == nil)
        #expect(blockedAuto.rejection == .autoGeneratedMarker("org.nspasteboard.AutoGeneratedType"))
        let blockedTransient = evaluate(transient, source: TestSupport.source(), prefs: prefs)
        #expect(blockedTransient.clip == nil)
        #expect(blockedTransient.rejection == .autoGeneratedMarker("org.nspasteboard.TransientType"))

        // On: rapid successive write (< 0.5s) blocked; normal gap saved
        let rapid = evaluate(TestSupport.textSnapshot("rapid 1"), source: TestSupport.source(), prefs: prefs, now: TestSupport.date(100), previous: TestSupport.date(99.9))
        #expect(rapid.clip == nil)
        guard case .rapidSuccessiveWrite(let interval)? = rapid.rejection else {
            Issue.record("expected rapidSuccessiveWrite, got \(String(describing: rapid.rejection))")
            return
        }
        #expect(abs(interval - 0.1) < 0.0001)
        let atThreshold = evaluate(TestSupport.textSnapshot("edge"), source: TestSupport.source(), prefs: prefs, now: TestSupport.date(100), previous: TestSupport.date(99.5))
        #expect(atThreshold.didCapture) // exactly 0.5s is not < 0.5s
        let normal = evaluate(TestSupport.textSnapshot("normal human copy"), source: TestSupport.source(), prefs: prefs, now: TestSupport.date(100), previous: TestSupport.date(98))
        #expect(normal.didCapture)

        // Simulated 5 rapid auto writes at 100ms: only writes whose interval < 0.5s are ignored
        var savedCount = 0
        var previous: Date? = nil
        for i in 0..<5 {
            let now = TestSupport.date(200 + Double(i) * 0.1)
            let outcome = evaluate(TestSupport.textSnapshot("auto \(i)"), source: TestSupport.source(), prefs: prefs, now: now, previous: previous)
            if outcome.didCapture { savedCount += 1 }
            previous = now
        }
        #expect(savedCount == 1) // first write after a quiet gap is saved; the four rapid followers are ignored

        // Off again: markers and rapid writes saved again
        prefs.ignoreAutoGenerated = false
        #expect(evaluate(autoMarked, source: TestSupport.source(), prefs: prefs).didCapture)
        #expect(evaluate(TestSupport.textSnapshot("rapid"), source: TestSupport.source(), prefs: prefs, now: TestSupport.date(100), previous: TestSupport.date(99.9)).didCapture)
    }

    @Test("self writes are skipped via marker type and changeCount tracker only; source while own app is frontmost is the last external app (E-5)")
    func selfWriteLoop() {
        // CaptureSource.isOwnApp is no longer a self-write signal: attribution relies only on real
        // signals (own-write marker or recorded changeCount). The monitor never emits isOwnApp=true;
        // while Clipora is frontmost a change from an external process is attributed to the
        // last external app and captured normally.
        let legacyOwnFlag = evaluate(TestSupport.textSnapshot("from external while own app frontmost"),
                                     source: TestSupport.source("Clipora", bundle: "io.github.duoyuli.clipora", own: true))
        #expect(legacyOwnFlag.didCapture)

        // Source resolved to the last external app (TextEdit) while own app was frontmost → captured.
        let externalWhileOwnFront = ClipboardEvent(
            snapshot: TestSupport.textSnapshot("external while own frontmost", changeCount: 41),
            source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"),
            changeCount: 41, isOwnWrite: false)
        let captured = ClipboardCapture.evaluate(event: externalWhileOwnFront, preferences: Preferences())
        #expect(captured.didCapture)
        #expect(captured.clip?.sourceName == "TextEdit")

        // Marker type left by PasteboardWriter is still .ownWrite, regardless of the source label.
        let marked = TestSupport.textSnapshot("marked", extra: [(PasteboardMarkers.ownWrite, Data("1".utf8))])
        let markedOutcome = evaluate(marked, source: TestSupport.source())
        #expect(markedOutcome.clip == nil)
        #expect(markedOutcome.rejection == .ownWrite)
        let markedWithOwnFlag = evaluate(TestSupport.textSnapshot("marked", extra: [(PasteboardMarkers.ownWrite, Data("1".utf8))]),
                                         source: TestSupport.source("Clipora", bundle: "io.github.duoyuli.clipora", own: true))
        #expect(markedWithOwnFlag.rejection == .ownWrite)

        // changeCount tracker
        let tracker = OwnWriteTracker()
        let snapshot = TestSupport.textSnapshot("same content", changeCount: 42)
        #expect(!tracker.isOwnWrite(snapshot: snapshot))
        tracker.recordWrite(changeCount: 42)
        #expect(tracker.isOwnWrite(snapshot: snapshot))
        let skipped = evaluate(snapshot, source: TestSupport.source(), lastOwnWrite: 42)
        #expect(skipped.clip == nil)
        #expect(skipped.rejection == .ownWrite)
        // A later external change (different changeCount) is captured
        let later = TestSupport.textSnapshot("external", changeCount: 43)
        #expect(!tracker.isOwnWrite(snapshot: later))
        #expect(evaluate(later, source: TestSupport.source(), lastOwnWrite: 42).didCapture)
        tracker.reset()
        #expect(!tracker.isOwnWrite(snapshot: snapshot))
    }

    @Test("policy precedence: own write > excluded > password > auto-generated > parse")
    func policyOrder() {
        var prefs = Preferences()
        prefs.excludeApps.append(ExcludedApp(name: "TextEdit", bundleID: "com.apple.TextEdit"))
        prefs.ignoreAutoGenerated = true
        // Own write on excluded app source still reported as ownWrite first
        let own = evaluate(TestSupport.textSnapshot("x", extra: [(PasteboardMarkers.ownWrite, Data("1".utf8))]),
                           source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"), prefs: prefs)
        #expect(own.rejection == .ownWrite)
        // Excluded app with concealed marker → excluded wins
        let excluded = evaluate(TestSupport.textSnapshot("x", extra: [(PasteboardMarkers.concealed, Data("1".utf8))]),
                                source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"), prefs: prefs)
        #expect(excluded.rejection == .excludedApp("TextEdit"))
        // Concealed beats auto-generated
        let concealed = evaluate(TestSupport.textSnapshot("x", extra: [(PasteboardMarkers.concealed, Data("1".utf8)), (PasteboardMarkers.autoGenerated, Data("1".utf8))]),
                                 source: TestSupport.source("备忘录", bundle: "com.apple.Notes"), prefs: prefs)
        #expect(concealed.rejection == .concealedContent)

        // Empty content reason comes from the parser
        let empty = evaluate(ClipboardSnapshot(types: [.string], data: [.string: Data()]), source: TestSupport.source("备忘录", bundle: "com.apple.Notes"), prefs: prefs)
        #expect(empty.rejection == .emptyContent)
        let unknown = evaluate(TestSupport.snapshot([(NSPasteboard.PasteboardType("com.example.unknown"), Data("x".utf8))]), source: TestSupport.source("备忘录", bundle: "com.apple.Notes"), prefs: prefs)
        #expect(unknown.rejection == .unrecognizedContent)
    }

    @Test("ClipParserFacade and ClipboardEvent evaluation integrate with T5-shaped events")
    func facadeAndEvent() throws {
        let now = TestSupport.date(500)
        let event = ClipboardEvent(snapshot: TestSupport.textSnapshot("event text", changeCount: 7), source: TestSupport.source("备忘录", bundle: "com.apple.Notes"),
                                   changeCount: 7, timestamp: now, previousChangeAt: TestSupport.date(499), isOwnWrite: false)
        let parser = ClipParserFacade()
        let outcome = parser.evaluate(event, preferences: Preferences())
        let clip = try #require(outcome.clip)
        #expect(clip.plainText == "event text")
        #expect(clip.createdAt == now)

        // Direct facade/event evaluation: event.isOwnWrite (from monitor's real signals) is skipped
        // even when the source is the last external app; own-write marker on excluded app is .ownWrite.
        let ownEvent = ClipboardEvent(snapshot: TestSupport.textSnapshot("ignored", changeCount: 8),
                                      source: TestSupport.source("TextEdit", bundle: "com.apple.TextEdit"),
                                      changeCount: 8, timestamp: now, isOwnWrite: true)
        #expect(parser.evaluate(ownEvent, preferences: Preferences()).rejection == .ownWrite)
        #expect(ClipboardCapture.evaluate(event: ownEvent, preferences: Preferences()).rejection == .ownWrite)

        // Direct parse facade returns clip for link too
        let parsed = parser.parse(snapshot: TestSupport.textSnapshot("https://example.com/doc"), source: TestSupport.source())
        #expect(parsed.clip?.kind == .link)
        #expect(parsed.clip?.title == "doc")
    }
}
