import Foundation
import Testing
@testable import ControlCore

/// 何人かで 1 台の Mac を使う（Team Trackpad・2026-11-29）の取り決め
struct GroupTests {
    @Test func onlyStartingActionsClaimTheFloor() {
        #expect(GroupCommand.claimsFloor(.button(button: 0, down: true)))
        #expect(!GroupCommand.claimsFloor(.button(button: 0, down: false)))
        #expect(GroupCommand.claimsFloor(.key(keysym: 0x61, down: true)))
        #expect(!GroupCommand.claimsFloor(.key(keysym: 0x61, down: false)))
        #expect(GroupCommand.claimsFloor(.text("a")))
        #expect(GroupCommand.claimsFloor(.scrollT(dx: 0, dy: 1, t: 0, phase: ScrollPhase.began)))
        #expect(!GroupCommand.claimsFloor(.scrollT(dx: 0, dy: 1, t: 0, phase: ScrollPhase.changed)))
        #expect(!GroupCommand.claimsFloor(.moveT(dx: 3, dy: 1, t: 0)))
        #expect(!GroupCommand.claimsFloor(.move(dx: 3, dy: 1)))
        #expect(!GroupCommand.claimsFloor(.ping(id: 1)))
    }

    @Test func groupPayloadRoundTripsAndIsNotOneTime() {
        let key = Data(repeating: 7, count: 32)
        let p = PairingPayload(name: "Mac", key: key, addresses: [], port: 1).with(service: UUID().uuidString, group: true)
        let back = PairingPayload.decode(p.encoded())
        #expect(back?.isGroup == true)
        #expect(back?.isOneTime == false)
        #expect(back?.extras.isEmpty == true)
        // 前の形（group の欄なし）は参加の QR ではない
        let old = PairingPayload.decode(PairingPayload(name: "Mac", key: key, addresses: [], port: 1).encoded())
        #expect(old?.isGroup == false)
    }

    @Test func colorsAndNamesLineUp() {
        #expect(GroupCommand.colors.count == GroupCommand.colorNames.count)
        #expect(GroupCommand.colors.count >= GroupCommand.maxParticipants)
        #expect(Set(GroupCommand.colors).count == GroupCommand.colors.count)
    }
}
