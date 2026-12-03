@testable import Clio
import XCTest

final class ChatSignalNetworkTests: XCTestCase {
    func testWaitingSignalMovesAlongTheLinkAndChargesTheNodeOnArrival() throws {
        let first = ChatSignalNetwork.frame(.waiting, time: 0.09)
        let second = ChatSignalNetwork.frame(.waiting, time: 0.24)
        let signal = try XCTUnwrap(first.trails.first)
        let travelled = try XCTUnwrap(second.trails.first)
        XCTAssertTrue(signal.moving)
        XCTAssertGreaterThan(travelled.head.x, signal.head.x)
        XCTAssertGreaterThan(travelled.head.y, signal.head.y)
        XCTAssertEqual(second.charge[3], 0)
        XCTAssertEqual(ChatSignalNetwork.frame(.waiting, time: 0.34).charge[3], 0.84, accuracy: 0.001)
    }

    func testSearchSignalBranchesTowardsBothOutputs() {
        let frame = ChatSignalNetwork.frame(.branching, time: 0.51)
        let crossing = ChatSignalNetwork.nodes[3]
        let outgoing = frame.trails.filter { $0.moving && $0.head.x > crossing.x }
        XCTAssertTrue(outgoing.contains { $0.head.y < crossing.y })
        XCTAssertTrue(outgoing.contains { $0.head.y > crossing.y && $0.head.y < ChatSignalNetwork.nodes[6].y })
    }

    func testStaticModesHaveNoTravellingSignal() {
        for mode in ChatSignalNetwork.Mode.allCases {
            let frame = ChatSignalNetwork.frame(mode, time: nil)
            XCTAssertTrue(frame.trails.isEmpty)
            XCTAssertTrue(frame.charge.contains { $0 > 0 })
        }
        let approval = ChatSignalNetwork.frame(.approval, time: 0.5)
        XCTAssertTrue(approval.trails.isEmpty)
        XCTAssertEqual(approval.charge.indices.filter { approval.charge[$0] > 0 }, [3])
    }
}
