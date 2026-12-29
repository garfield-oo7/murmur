import AppKit
import Carbon.HIToolbox
import Testing
@testable import MurmurKit

@MainActor struct ShortcutTests {
    @Test func globeIsOptInAndLimitedToHoldToTalk() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let encoded = try JSONEncoder().encode(Shortcut.globe)
        for command in ShortcutCommand.allCases where command != .hold {
            defaults.set(encoded, forKey: command.key)
            #expect(!Shortcut.globe.allowed(for: command))
        }
        let normal = HotkeyManager(defaults: defaults)
        #expect(normal.shortcut == .default)
        for command in ShortcutCommand.allCases where command != .hold {
            #expect(normal.binding(for: command) == nil)
        }
        defaults.set(encoded, forKey: ShortcutCommand.hold.key)
        let optedIn = HotkeyManager(defaults: defaults)
        #expect(optedIn.shortcut == .globe)
        #expect(optedIn.displayName == "fn / Globe")
        #expect(!Shortcut(keyCode: UInt32(kVK_Function), flags: .option).allowed(for: .hold))
    }

    @Test func onlyAStandaloneGlobePressStartsDictation() {
        let fn = UInt16(kVK_Function)
        #expect(HotkeyManager.globeEvent(keyCode: fn, flags: [.function, .capsLock]) == .press)
        #expect(HotkeyManager.globeEvent(keyCode: fn, flags: [.function, .command]) == nil)
        #expect(HotkeyManager.globeEvent(keyCode: UInt16(kVK_Shift), flags: [.function, .shift]) == nil)
        #expect(HotkeyManager.globeEvent(keyCode: UInt16(kVK_LeftArrow), flags: .function) == nil)
        #expect(HotkeyManager.globeEvent(keyCode: fn, flags: .option) == .release)
        #expect(HotkeyManager.globeEvent(keyCode: fn, flags: []) == .release)
    }

    @Test func protectEditingAndSwitchingApps() {
        for code in [kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_A, kVK_ANSI_X, kVK_ANSI_Z] {
            for flags: NSEvent.ModifierFlags in [.command, .control, [.command, .shift]] {
                #expect(Shortcut(keyCode: UInt32(code), flags: flags).restriction != nil)
            }
        }
        for flags: NSEvent.ModifierFlags in [.command, .option, [.command, .shift]] {
            #expect(Shortcut(keyCode: UInt32(kVK_Tab), flags: flags).restriction != nil)
        }
        #expect(Shortcut(keyCode: UInt32(kVK_ANSI_S), flags: .shift).restriction != nil)
        #expect(Shortcut(keyCode: UInt32(kVK_Escape), flags: .option).restriction != nil)
        #expect(Shortcut(keyCode: UInt32(kVK_Delete), flags: .control).restriction != nil)
        #expect(Shortcut.default.restriction == nil)
        #expect(Shortcut(keyCode: UInt32(kVK_F6), flags: []).restriction == nil)
        #expect(Shortcut(keyCode: UInt32(kVK_ANSI_V), flags: [.command, .option]).restriction == nil)
    }

    @Test func optionalCommandsDoNotTakeKeysByDefault() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = HotkeyManager(defaults: defaults)
        #expect(keys.binding(for: .hold) == .default)
        for command in ShortcutCommand.allCases where command != .hold {
            #expect(keys.binding(for: command) == nil)
            #expect(!keys.change(to: .default, for: command))
        }
        #expect(!keys.change(to: nil, for: .hold))
        #expect(!keys.change(to: Shortcut(keyCode: UInt32(kVK_ANSI_V), flags: .command), for: .paste))
        #expect(!keys.isRegistered)
    }

    @Test func previousHoldShortcutLoadsAndDuplicateSettingsDoNotRegister() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hold = Shortcut(keyCode: UInt32(kVK_ANSI_U), flags: [.control, .option])
        let data = try JSONEncoder().encode(hold)
        defaults.set(data, forKey: "hotkey")
        defaults.set(data, forKey: ShortcutCommand.toggle.key)
        let paste = Shortcut(keyCode: UInt32(kVK_ANSI_B), flags: [.control, .option])
        defaults.set(try JSONEncoder().encode(paste), forKey: ShortcutCommand.paste.key)
        let keys = HotkeyManager(defaults: defaults)
        #expect(keys.shortcut == hold)
        #expect(keys.binding(for: .toggle) == nil)
        #expect(keys.binding(for: .paste) == paste)
        #expect(!keys.isRegistered)
    }
}
