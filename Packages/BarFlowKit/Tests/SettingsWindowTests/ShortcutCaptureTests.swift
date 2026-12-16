import AppShell
import Carbon
import Testing
@testable import SettingsWindow

@Suite struct ShortcutCaptureTests {
    @Test func shelfRequiresAModifierAndRecordsPhysicalKeys() {
        var capture = ShortcutCapture(kind: .shelf)
        let code = UInt16(kVK_ANSI_S)
        #expect(capture.keyDown(code, modifiers: []) == .waiting)
        #expect(capture.flagsChanged(.command) == .waiting)
        #expect(capture.keyDown(code, modifiers: [.command, .shift]) ==
                    .recorded(.shelf(Shortcut(keyCode: code, modifiers: [.command, .shift]))))
    }

    @Test func switcherRecordsTheFullChordOnFirstRelease() {
        var capture = ShortcutCapture(kind: .switcher)
        #expect(capture.flagsChanged([]) == .waiting)
        #expect(capture.flagsChanged(.control) == .waiting)
        #expect(capture.flagsChanged([.option, .control]) == .waiting)
        #expect(capture.keyDown(UInt16(kVK_ANSI_S), modifiers: [.option, .control]) == .waiting)
        #expect(capture.flagsChanged(.option) == .recorded(.switcher([.control, .option])))
    }

    @Test func escapeCancelsEitherRecorder() {
        for kind in [ShortcutCapture.Kind.shelf, .switcher] {
            var capture = ShortcutCapture(kind: kind)
            #expect(capture.flagsChanged(.shift) == .waiting)
            #expect(capture.keyDown(UInt16(kVK_Escape), modifiers: .shift) == .cancelled)
        }
    }
}

extension ShortcutCaptureTests {
    @Test func menuKeysRespectKeyboardLayoutAndSpecialKeys() {
        func equivalent(_ code: Int, translation: String? = nil) -> String {
            Shortcut(keyCode: UInt16(code), modifiers: [.control, .option]).menuKey { translation }
        }
        #expect(equivalent(kVK_ANSI_Y, translation: "Z") == "z")
        #expect(equivalent(kVK_ANSI_Y, translation: "YZ").isEmpty)
        #expect(equivalent(kVK_ANSI_Y).isEmpty)
        #expect(equivalent(kVK_Space) == " ")
        #expect(equivalent(kVK_LeftArrow) == "\u{f702}")
        #expect(equivalent(kVK_Return) == "\r")
        #expect(equivalent(kVK_F1) == "\u{f704}")
        #expect(equivalent(kVK_F20) == "\u{f717}")
    }
}
