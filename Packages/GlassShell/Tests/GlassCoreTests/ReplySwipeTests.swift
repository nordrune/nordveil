// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct ReplySwipeTests {
    private func pulled(_ points: CGFloat) -> ReplySwipe {
        var swipe = ReplySwipe()
        swipe.move(to: -points)
        return swipe
    }

    @Test(arguments: [
        (CGPoint(x: -300, y: 0), true), (CGPoint(x: -300, y: 190), true),
        (CGPoint(x: -300, y: -190), true),
        // Scrolling, also when it is slanted.
        (CGPoint(x: -300, y: 210), false), (CGPoint(x: -300, y: -210), false),
        (CGPoint(x: 0, y: 500), false),
        // Going back to the chat list.
        (CGPoint(x: 300, y: 0), false), (CGPoint.zero, false),
    ])
    func onlyAPullToTheLeftBegins(velocity: CGPoint, begins: Bool) {
        #expect(ReplySwipe.begins(velocity: velocity) == begins)
    }

    @Test func messageFollowsTheFingerThenResists() {
        #expect(pulled(0).offset == 0 && pulled(30).offset == 30 && pulled(56).offset == 56)
        let further = [60, 80, 120, 400, 4_000].map { pulled($0).offset }
        #expect(further == further.sorted() && Set(further).count == further.count)
        #expect(further.allSatisfy { $0 > 56 && $0 < 80 })
        #expect(pulled(-40).offset == 0, "It never moves to the right")
    }

    @Test func markIsCompleteWhenLettingGoIsEnough() {
        #expect(pulled(0).progress == 0 && pulled(28).progress == 0.5)
        #expect(pulled(55).progress < 1 && !pulled(55).isArmed)
        #expect(pulled(56).progress == 1 && pulled(56).isArmed)
        #expect(pulled(300).progress == 1)
    }

    @Test func lettingGoAnswersOnceAndRests() {
        var swipe = pulled(56)
        let answers = swipe.release()
        #expect(answers && swipe == ReplySwipe())
        let answersAgain = swipe.release()
        #expect(!answersAgain)
    }

    @Test func pullingBackOrLosingTheTouchAnswersNothing() {
        var swipe = pulled(90)
        swipe.move(to: -40)
        let answersAfterPullingBack = swipe.release()
        #expect(!answersAfterPullingBack && swipe == ReplySwipe())
        swipe.move(to: -90)
        swipe.cancel()
        let answersAfterCancel = swipe.release()
        #expect(!answersAfterCancel && swipe == ReplySwipe())
    }
}
