// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct MessageSwipeTests {
    private let both = MessageSwipeWays(
        replyDirection: .leftToRight, canReply: true, canReact: true)
    private let left = CGPoint(x: -300, y: 0)
    private let right = CGPoint(x: 300, y: 0)

    @Test func quickReactionIsPulledRightToLeftByDefault() {
        let ways = MessageSwipeWays(
            replyDirection: AppearanceOptions().replySwipeDirection, canReply: true, canReact: true)
        #expect(ways.reply == .leftToRight && ways.react == .rightToLeft)
    }

    @Test(arguments: ReplySwipeDirection.allCases)
    func theTwoNeverShareADirection(reply: ReplySwipeDirection) {
        let ways = MessageSwipeWays(replyDirection: reply, canReply: true, canReact: true)
        #expect(ways.reply == reply && ways.react == reply.opposite && ways.reply != ways.react)
        let alone = MessageSwipeWays(replyDirection: reply, canReply: false, canReact: true)
        #expect(alone.reply == nil && alone.react == reply.opposite, "It does not move over")
        let all: Set<MessageSwipeAction> = [.reply, .react]
        let forReply = CGPoint(x: 300 * reply.sign, y: 0)
        #expect(ways.action(velocity: forReply, among: all) == .reply)
        #expect(ways.action(velocity: CGPoint(x: -forReply.x, y: 0), among: all) == .react)
        #expect(alone.action(velocity: forReply, among: all) == nil)
    }

    @Test func scrollingAndForbiddenActionsStartNothing() {
        #expect(both.action(velocity: CGPoint(x: -300, y: 210), among: [.reply, .react]) == nil)
        #expect(both.action(velocity: left, among: [.reply]) == nil)
        #expect(both.action(velocity: right, among: [.react]) == nil)
        let none = MessageSwipeWays(replyDirection: .leftToRight, canReply: false, canReact: false)
        #expect(none.isEmpty && !both.isEmpty)
        #expect(none.action(velocity: left, among: [.reply, .react]) == nil)
    }

    /// The edge belongs to the system for the one that moves like going back, and only for that.
    @Test(arguments: [false, true], ReplySwipeDirection.allCases)
    func edgeKeepsOnlyTheOtherAction(isRightToLeft: Bool, reply: ReplySwipeDirection) {
        let ways = MessageSwipeWays(replyDirection: reply, canReply: true, canReact: true)
        let back: ReplySwipeDirection = isRightToLeft ? .rightToLeft : .leftToRight
        let other: MessageSwipeAction = reply == back ? .react : .reply
        func actions(_ x: CGFloat) -> Set<MessageSwipeAction> {
            ways.actions(
                touchAt: isRightToLeft ? 400 - x : x, in: 400, isRightToLeft: isRightToLeft)
        }
        #expect(actions(10) == [other] && actions(200) == [.reply, .react])
        #expect(!ways.sharesBack(actions(10), isRightToLeft: isRightToLeft))
        #expect(ways.sharesBack(actions(200), isRightToLeft: isRightToLeft))
    }

    @Test func messageFollowsTheFingerToTheLeftAndReacts() {
        var swipe = MessageSwipe()
        swipe.move(to: -80)
        #expect(swipe.isAtRest, "Nothing has begun")
        swipe.begin(.react, both)
        swipe.move(to: -30)
        #expect(swipe.offset == -30 && !swipe.isArmed && !swipe.isMarkOnTheLeft)
        swipe.move(to: 30)
        #expect(swipe.offset == 0, "It never moves the other way")
        swipe.move(to: -56)
        #expect(swipe.isArmed && swipe.progress == 1)
        let action = swipe.release()
        #expect(action == .react && swipe.isAtRest)
        #expect(!swipe.isMarkOnTheLeft, "The mark fades out where it is")
        let again = swipe.release()
        #expect(again == nil)
    }

    @Test func replyStillGoesTheOtherWay() {
        var swipe = MessageSwipe()
        swipe.begin(.reply, both)
        swipe.move(to: 60)
        #expect(swipe.offset > 56 && swipe.isMarkOnTheLeft)
        let action = swipe.release()
        #expect(action == .reply)
    }

    @Test func pullingBackOrLosingTheTouchDoesNothing() {
        var swipe = MessageSwipe()
        swipe.begin(.react, both)
        swipe.move(to: -90)
        swipe.move(to: -40)
        let early = swipe.release()
        #expect(early == nil)
        swipe.begin(.react, both)
        swipe.move(to: -90)
        swipe.cancel()
        let lost = swipe.release()
        #expect(lost == nil)
        swipe.begin(
            .react, MessageSwipeWays(replyDirection: .leftToRight, canReply: true, canReact: false))
        swipe.move(to: -90)
        #expect(swipe.isAtRest, "The message does not allow it")
    }
}
