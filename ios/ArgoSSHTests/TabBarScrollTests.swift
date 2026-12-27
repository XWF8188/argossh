import XCTest
@testable import ArgoSSH

final class TabBarScrollTests: XCTestCase {

    private func decide(expanded: Bool, anchor: Double?, offset: Double,
                        distance: Double = 500, scrollable: Bool = true,
                        user: Bool = true) -> TabBarScrollLogic.Decision {
        TabBarScrollLogic.decide(expanded: expanded, anchor: anchor,
                                 offset: offset, distanceFromBottom: distance,
                                 scrollable: scrollable, userScrolling: user)
    }

    func testScrollUpCollapsesAfterThreshold() {
        // 上划累计未达阈值不缩，anchor 保持极值
        var d = decide(expanded: true, anchor: 100, offset: 140)
        XCTAssertTrue(d.expanded)
        XCTAssertEqual(d.anchor, 100)
        // 累计达 56 缩长条
        d = decide(expanded: true, anchor: 100, offset: 156)
        XCTAssertFalse(d.expanded)
        XCTAssertEqual(d.anchor, 156)
    }

    func testScrollDownExpandsAfterSmallerThreshold() {
        var d = decide(expanded: false, anchor: 300, offset: 280)
        XCTAssertFalse(d.expanded)
        XCTAssertEqual(d.anchor, 300)
        d = decide(expanded: false, anchor: 300, offset: 272)
        XCTAssertTrue(d.expanded)
    }

    func testReachBottomOrTopExpands() {
        // 划到底恢复（即使刚上划缩起）
        XCTAssertTrue(decide(expanded: false, anchor: 300, offset: 900,
                             distance: 2).expanded)
        // 划到顶恢复
        XCTAssertTrue(decide(expanded: false, anchor: 300, offset: 0).expanded)
    }

    func testDirectionReversalResetsAnchor() {
        // 展开时下滑，anchor 跟到最低点，之后上划从最低点累计
        let d = decide(expanded: true, anchor: 200, offset: 150)
        XCTAssertTrue(d.expanded)
        XCTAssertEqual(d.anchor, 150)
        // 缩起时继续上划，anchor 跟到最高点
        let c = decide(expanded: false, anchor: 200, offset: 260)
        XCTAssertFalse(c.expanded)
        XCTAssertEqual(c.anchor, 260)
    }

    func testNonUserScrollAndShortContentNeverFlip() {
        // 程序/布局滚动只同步 anchor
        let d = decide(expanded: true, anchor: 0, offset: 500, user: false)
        XCTAssertTrue(d.expanded)
        XCTAssertEqual(d.anchor, 500)
        // 内容不满一屏不翻转
        let s = decide(expanded: true, anchor: 0, offset: 100,
                       distance: -50, scrollable: false)
        XCTAssertTrue(s.expanded)
    }

    func testSensorFlipsOncePerTransition() {
        let sensor = TabBarScrollSensor()
        var flips: [Bool] = []
        sensor.onFlip = { flips.append($0) }
        sensor.phaseChanged(userScrolling: true)
        sensor.sample(offset: 100, distanceFromBottom: 500, scrollable: true)
        sensor.sample(offset: 200, distanceFromBottom: 400, scrollable: true)
        sensor.sample(offset: 260, distanceFromBottom: 340, scrollable: true)
        XCTAssertEqual(flips, [false])
        XCTAssertFalse(sensor.expanded)
        // 划到底恢复
        sensor.sample(offset: 900, distanceFromBottom: 0, scrollable: true)
        XCTAssertEqual(flips, [false, true])
        // reset 后状态同步、anchor 清空
        sensor.reset(expanded: false)
        XCTAssertFalse(sensor.expanded)
        sensor.phaseChanged(userScrolling: true)
        sensor.sample(offset: 500, distanceFromBottom: 400, scrollable: true)
        XCTAssertEqual(flips, [false, true])
    }
}
