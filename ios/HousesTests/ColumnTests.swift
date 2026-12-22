// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import Houses

final class ColumnTests: XCTestCase {
    let closed = CGSize(width: 466, height: 678)

    func testTheDuoClosedHasItsColumnOnTheRightBelowTheClockAndIsland() {
        let c = Column.of(size: closed, left: 0, right: 84, occluded: [
            CGRect(x: 382, y: 0, width: 84, height: 174), CGRect(x: 399.67, y: 29.33, width: 37, height: 37),
        ])
        XCTAssertEqual(c, Column(side: .right, width: 84, top: 174))
    }

    func testAPhoneOnItsSideHasInsetsAtBothEndsAndNoColumn() {
        XCTAssertNil(Column.of(size: CGSize(width: 844, height: 390), left: 59, right: 59, occluded: []))
    }

    func testAPhoneHeldTallHasNoColumn() {
        XCTAssertNil(Column.of(size: CGSize(width: 390, height: 844), left: 0, right: 0, occluded: []))
    }

    func testSomethingCoveredOutsideTheColumnDoesNotMoveTheBar() {
        let c = Column.of(size: closed, left: 0, right: 84, occluded: [CGRect(x: 100, y: 0, width: 80, height: 300)])
        XCTAssertEqual(c?.top, 0)
    }

    func testTheColumnOnTheLeft() {
        let c = Column.of(size: closed, left: 84, right: 0, occluded: [CGRect(x: 0, y: 0, width: 84, height: 174)])
        XCTAssertEqual(c, Column(side: .left, width: 84, top: 174))
    }

    func testThePageIsToldOrToldThereIsNone() {
        XCTAssertEqual(Column.script(Column(side: .right, width: 84, top: 174)),
                       "window.shellColumn={side:'right',width:84,top:174};dispatchEvent(new CustomEvent('shell:column',{detail:window.shellColumn}))")
        XCTAssertTrue(Column.script(nil).hasPrefix("window.shellColumn=null;"))
    }
}
