// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct ReplySwipeTests {
    /// Pulled in `direction`, or against it when negative.
    private func pulled(
        _ points: CGFloat, _ direction: ReplySwipeDirection = .leftToRight
    ) -> ReplySwipe {
        var swipe = ReplySwipe()
        swipe.move(to: direction == .leftToRight ? points : -points, direction: direction)
        return swipe
    }

    @Test(arguments: [
        (CGPoint(x: 300, y: 0), true), (CGPoint(x: 300, y: 190), true),
        (CGPoint(x: 300, y: -190), true),
        // Scrolling, also when it is slanted.
        (CGPoint(x: 300, y: 210), false), (CGPoint(x: 300, y: -210), false),
        (CGPoint(x: 0, y: 500), false),
        // The other way.
        (CGPoint(x: -300, y: 0), false), (CGPoint.zero, false),
    ])
    func onlyAPullInItsDirectionBegins(velocity: CGPoint, begins: Bool) {
        let mirrored = CGPoint(x: -velocity.x, y: velocity.y)
        #expect(ReplySwipe.begins(velocity: velocity, direction: .leftToRight) == begins)
        #expect(ReplySwipe.begins(velocity: mirrored, direction: .rightToLeft) == begins)
    }

    /// `x` is from the edge where the system goes back: left, or right in right-to-left languages.
    @Test(arguments: [false, true])
    func backEdgeStaysWithTheSystem(isRightToLeft: Bool) {
        let back: ReplySwipeDirection = isRightToLeft ? .rightToLeft : .leftToRight
        let other: ReplySwipeDirection = isRightToLeft ? .leftToRight : .rightToLeft
        func accepts(_ x: CGFloat, _ direction: ReplySwipeDirection) -> Bool {
            ReplySwipe.accepts(
                touchAt: isRightToLeft ? 1_000 - x : x, in: 1_000, direction: direction,
                isRightToLeft: isRightToLeft)
        }
        for x: CGFloat in [-1, 0, 12, 32] { #expect(!accepts(x, back) && accepts(x, other)) }
        for x: CGFloat in [33, 200, 900] { #expect(accepts(x, back) && accepts(x, other)) }
        #expect(ReplySwipe.sharesBack(back, isRightToLeft: isRightToLeft))
        #expect(!ReplySwipe.sharesBack(other, isRightToLeft: isRightToLeft))
    }

    @Test(arguments: ReplySwipeDirection.allCases)
    func messageFollowsTheFingerThenResists(direction: ReplySwipeDirection) {
        func offset(_ points: CGFloat) -> CGFloat { pulled(points, direction).offset }
        #expect(offset(0) == 0 && offset(30) == 30 && offset(56) == 56)
        let further = [60, 80, 120, 400, 4_000].map(offset)
        #expect(further == further.sorted() && Set(further).count == further.count)
        #expect(further.allSatisfy { $0 > 56 && $0 < 80 })
        #expect(offset(-40) == 0, "It never moves the other way")
    }

    @Test func messageMovesWithTheFinger() {
        #expect(ReplySwipeDirection.leftToRight.sign == 1)
        #expect(ReplySwipeDirection.rightToLeft.sign == -1)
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
        swipe.move(to: 40, direction: .leftToRight)
        let answersAfterPullingBack = swipe.release()
        #expect(!answersAfterPullingBack && swipe == ReplySwipe())
        swipe.move(to: 90, direction: .leftToRight)
        swipe.cancel()
        let answersAfterCancel = swipe.release()
        #expect(!answersAfterCancel && swipe == ReplySwipe())
    }
}
