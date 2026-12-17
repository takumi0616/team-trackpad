import Foundation
import Testing
@testable import ControlCore

/// Mac のパスワードを打つ頼み（2026-12-15）。記号・コロン・空白を含んでも崩れずに行き来する
@Suite struct SecureTypeTests {
    @Test func roundTrip() {
        for pw in ["abc123", "a:b;c=d", "p@ss w0rd!", "\"'`$\\"] {
            let c = PairingCommand.secureType(pw)
            #expect(c.hasPrefix(PairingCommand.secureTypePrefix))
            #expect(!c.contains(pw) || pw.count < 3)
            #expect(PairingCommand.parseSecureType(c) == pw)
        }
    }
    @Test func otherCommandsAreNotSecureType() {
        #expect(PairingCommand.parseSecureType(PairingCommand.setLogin) == nil)
        #expect(PairingCommand.parseSecureType(PairingCommand.statusPrefix + "ax=1") == nil)
        #expect(PairingCommand.parseSecureType(PairingCommand.secureTypeResultPrefix + "ok") == nil)
        #expect(PairingCommand.parseSecureType(PairingCommand.secureTypePrefix + "%%%") == nil)
    }
    @Test func typableASCII() {
        #expect("Abc-123_!@#".allSatisfy { KeyMap.typingKeysym($0) != nil })
        #expect(!"パス".allSatisfy { KeyMap.typingKeysym($0) != nil })
    }
}
