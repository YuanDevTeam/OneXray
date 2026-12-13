import Foundation
import XCTest

/// Drives the policy like PathChangeMonitor: callbacks feed `update`, timers call
/// `tick` with the path as it reads at that moment.
private struct PathHarness {
    var policy = PathChangePolicy()
    var path: PathSnapshot?
    var previous: [[PathSnapshot]] = []

    /// A path callback.
    mutating func callback(_ snapshot: PathSnapshot?, at now: Double) {
        path = snapshot
        policy.update(snapshot, now: now)
    }

    /// A wake report, or the first path callback after the sleep.
    @discardableResult
    mutating func woke(after slept: Double, at now: Double) -> Bool {
        policy.woke(after: slept, now: now)
    }

    /// Runs every due timer up to `until` and returns the reset times.
    mutating func run(until: Double) -> [Double] {
        var resets: [Double] = []
        while let due = policy.nextDue, due <= until {
            if let old = policy.tick(now: due, current: path) {
                resets.append(due)
                previous.append(old)
            }
        }
        return resets
    }
}

final class PathChangePolicyTests: XCTestCase {
    private let wifi = PathSnapshot(interface: "wifi:en0", ipv4: ["192.168.1.20"], gateways: ["192.168.1.1"])
    private let otherWifi = PathSnapshot(interface: "wifi:en0", ipv4: ["172.16.5.9"], gateways: ["172.16.5.1"])
    private let cellular = PathSnapshot(interface: "cellular:pdp_ip0", ipv4: ["198.51.100.7"], gateways: [])

    private func harness(starting snapshot: PathSnapshot?) -> PathHarness {
        var harness = PathHarness()
        harness.callback(snapshot, at: 0)
        return harness
    }

    func testFirstPathIsTheBaseline() {
        let h = harness(starting: wifi)
        XCTAssertNil(h.policy.nextDue)
        XCTAssertEqual(h.policy.baseline, wifi)
    }

    func testInterfaceChangeResetsAfterSettling() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertNil(h.policy.tick(now: 11.4, current: cellular))
        XCTAssertEqual(h.run(until: 60), [11.5])
        XCTAssertEqual(h.previous, [[wifi]])
        XCTAssertEqual(h.policy.baseline, cellular)
    }

    func testDuplicateCallbacksDoNotDelayTheReset() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        h.callback(cellular, at: 11)
        XCTAssertEqual(h.run(until: 60), [11.5])
    }

    func testFlappingIsCappedByTheBurstLimit() {
        var h = harness(starting: wifi)
        var resets: [Double] = []
        for step in 0..<20 {
            h.callback(step.isMultiple(of: 2) ? cellular : wifi, at: 10 + Double(step))
            resets += h.run(until: 10 + Double(step) + 0.9)
        }
        // Each burst is decided at most 8 s after it began, although changes continue.
        XCTAssertEqual(resets, [18, 27])
        XCTAssertEqual(h.previous, [[wifi], [cellular]])
        XCTAssertEqual(h.run(until: 100), [])
        XCTAssertEqual(h.policy.baseline, wifi)
    }

    func testReturnToTheSameNetworkWithinTheBurstDoesNotReset() {
        var h = harness(starting: wifi)
        h.callback(nil, at: 10)
        h.callback(cellular, at: 10.3)
        h.callback(wifi, at: 10.8)
        XCTAssertEqual(h.run(until: 60), [])
        XCTAssertEqual(h.policy.baseline, wifi)
    }

    func testOfflinePeriodWaitsForTheNextUsablePath() {
        var h = harness(starting: wifi)
        h.callback(nil, at: 10)
        XCTAssertNil(h.policy.nextDue)
        h.callback(cellular, at: 40)
        // The settle delay counts from the path that returned, not from going offline.
        XCTAssertEqual(h.run(until: 100), [41.5])
    }

    func testOfflineThenTheSameNetworkDoesNotReset() {
        var h = harness(starting: wifi)
        h.callback(nil, at: 10)
        h.callback(wifi, at: 40)
        XCTAssertEqual(h.run(until: 100), [])
    }

    func testStartingOfflineAdoptsTheFirstPathWithoutReset() {
        var h = harness(starting: nil)
        h.callback(wifi, at: 5)
        XCTAssertEqual(h.run(until: 60), [])
        XCTAssertEqual(h.policy.baseline, wifi)
        h.callback(cellular, at: 70)
        XCTAssertEqual(h.run(until: 100), [71.5])
    }

    func testAddressOrGatewayChangeOnTheSameInterfaceResets() {
        var h = harness(starting: wifi)
        h.callback(PathSnapshot(interface: "wifi:en0", ipv4: ["192.168.1.21"], gateways: ["192.168.1.1"]), at: 10)
        XCTAssertEqual(h.run(until: 20), [11.5])
        h.callback(PathSnapshot(interface: "wifi:en0", ipv4: ["192.168.1.21"], gateways: ["192.168.1.254"]), at: 40)
        XCTAssertEqual(h.run(until: 60), [41.5])
    }

    func testPathIsReadAgainWhenItSettles() {
        var h = harness(starting: cellular)
        // The join is reported before DHCP finishes; the address arrives before the settle timer.
        let joining = PathSnapshot(interface: "wifi:en0", ipv4: [], gateways: [])
        h.callback(joining, at: 10)
        h.path = wifi
        XCTAssertEqual(h.run(until: 12), [11.5])
        XCTAssertEqual(h.policy.baseline, wifi)
        // The callback for the address is a change from `joining`, but not from the baseline.
        h.callback(wifi, at: 12)
        XCTAssertEqual(h.run(until: 60), [])
    }

    func testIPv6OnlyReattachWithANewPrefixResets() {
        let attached = PathSnapshot(interface: "cellular:pdp_ip0", ipv4: ["192.0.0.2"], gateways: [],
                                    ipv6Prefixes: ["2001:db8:1:1::/64"])
        let reattached = PathSnapshot(interface: "cellular:pdp_ip0", ipv4: ["192.0.0.2"], gateways: [],
                                      ipv6Prefixes: ["2001:db8:2:7::/64"])
        var h = harness(starting: attached)
        h.callback(nil, at: 10)
        h.callback(reattached, at: 30)
        XCTAssertEqual(h.run(until: 60), [31.5])
    }

    func testOnly464XlatAddressesCountAsIPv6Only() {
        let prefixes = ["2001:db8:1:1::/64"]
        for xlat in ["192.0.0.1", "192.0.0.2", "192.0.0.7"] {
            XCTAssertEqual(PathSnapshot(interface: "cellular:pdp_ip0", ipv4: [xlat], gateways: [],
                                        ipv6Prefixes: prefixes).ipv6Prefixes, prefixes, xlat)
        }
        for other in ["192.0.0.8", "192.0.0.100", "192.0.1.2", "10.192.0.0"] {
            XCTAssertEqual(PathSnapshot(interface: "cellular:pdp_ip0", ipv4: [other], gateways: [],
                                        ipv6Prefixes: prefixes).ipv6Prefixes, [], other)
        }
        XCTAssertEqual(PathSnapshot(interface: "cellular:pdp_ip0", ipv4: [], gateways: [],
                                    ipv6Prefixes: prefixes).ipv6Prefixes, prefixes)
    }

    func testIPv6PrefixesAreIgnoredOnDualStackNetworks() {
        let before = PathSnapshot(interface: "wifi:en0", ipv4: ["192.168.1.20"], gateways: ["192.168.1.1"],
                                  ipv6Prefixes: ["2001:db8:1:1::/64"])
        let after = PathSnapshot(interface: "wifi:en0", ipv4: ["192.168.1.20"], gateways: ["192.168.1.1"],
                                 ipv6Prefixes: ["2001:db8:1:1::/64", "2001:db8:9:9::/64"])
        XCTAssertEqual(before, after)
        XCTAssertEqual(before, wifi)
    }

    func testOnlyGlobalIPv6AddressesGiveAPrefix() {
        func address(_ head: [UInt8]) -> [UInt8] { head + [UInt8](repeating: 0xab, count: 16 - head.count) }
        XCTAssertEqual(PathSnapshot.globalPrefix64(address([0x20, 0x01, 0x0d, 0xb8, 0x00, 0x00, 0x00, 0x01])),
                       "2001:db8:0:1::/64")
        XCTAssertEqual(PathSnapshot.globalPrefix64(address([0x3f, 0xff, 0x12, 0x34, 0xab, 0xcd, 0x00, 0x0f])),
                       "3fff:1234:abcd:f::/64")
        XCTAssertNil(PathSnapshot.globalPrefix64(address([0xfe, 0x80])))   // link-local
        XCTAssertNil(PathSnapshot.globalPrefix64(address([0xfd, 0x12])))   // unique-local
        XCTAssertNil(PathSnapshot.globalPrefix64(address([0xfc, 0x00])))   // the tunnel's fc00::1
        XCTAssertNil(PathSnapshot.globalPrefix64(address([0x00, 0x00])))   // unspecified / mapped
        XCTAssertNil(PathSnapshot.globalPrefix64([0x20, 0x01]))              // malformed length
    }

    func testResetsTooCloseTogetherAreDeferredNotDropped() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertEqual(h.run(until: 12), [11.5])
        h.callback(wifi, at: 13)
        XCTAssertEqual(h.run(until: 60), [16.5])
        XCTAssertEqual(h.previous.last, [cellular])
        XCTAssertEqual(h.policy.baseline, wifi)
    }

    func testDeferredResetStillRunsWhenThePathReturned() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertEqual(h.run(until: 12), [11.5])
        // Wi-Fi settles at 13.5, too early for a reset; Core dials on it until 14.
        h.callback(wifi, at: 12)
        XCTAssertEqual(h.run(until: 13.9), [])
        h.callback(cellular, at: 14)
        XCTAssertEqual(h.run(until: 60), [16.5])
        XCTAssertEqual(h.previous.last, [wifi])
        XCTAssertEqual(h.policy.baseline, cellular)
        XCTAssertNil(h.policy.nextDue)
    }

    func testPathThatNeverSettledLeavesNothingToReset() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertEqual(h.run(until: 12), [11.5])
        h.callback(wifi, at: 12)
        h.callback(cellular, at: 12.5)
        XCTAssertEqual(h.run(until: 60), [])
        XCTAssertNil(h.policy.nextDue)
    }

    func testDeferredResetWaitsForABurstThatIsStillSettling() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertEqual(h.run(until: 12), [11.5])
        h.callback(wifi, at: 12)
        XCTAssertEqual(h.run(until: 15.9), [])
        // Deferred until 16.5, but another change at 16.0 settles at 17.5.
        h.callback(otherWifi, at: 16)
        XCTAssertEqual(h.run(until: 60), [17.5])
        // Core also dialed on `wifi`, which settled while the reset was deferred.
        XCTAssertEqual(h.previous.last, [cellular, wifi])
        XCTAssertEqual(h.policy.baseline, otherWifi)
    }

    func testWakeAfterALongSleepResetsOnTheSameNetwork() {
        var h = harness(starting: wifi)
        XCTAssertTrue(h.woke(after: 200, at: 300))
        XCTAssertEqual(h.run(until: 400), [301.5])
        // The path is its own earlier path, so no local address can be kept.
        XCTAssertEqual(h.previous, [[wifi]])
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [wifi], current: wifi, addresses: ["192.168.1.20"]))
        XCTAssertEqual(h.policy.baseline, wifi)
        // One reset per sleep: the same network after an offline period is left alone again.
        h.callback(nil, at: 500)
        h.callback(wifi, at: 530)
        XCTAssertEqual(h.run(until: 600), [])
    }

    func testShortSleepIsIgnored() {
        var h = harness(starting: wifi)
        XCTAssertFalse(h.woke(after: 9.9, at: 300))
        XCTAssertNil(h.policy.nextDue)
        // The link drops and returns around the wake.
        h.callback(nil, at: 300.1)
        h.callback(wifi, at: 300.5)
        XCTAssertEqual(h.run(until: 400), [])
    }

    func testWakeWaitsForThePathToReturn() {
        var h = harness(starting: wifi)
        // The link is already down when the wake is reported.
        h.callback(nil, at: 300)
        XCTAssertTrue(h.woke(after: 200, at: 300.1))
        XCTAssertNil(h.policy.nextDue)
        h.callback(wifi, at: 300.5)
        XCTAssertEqual(h.run(until: 400), [302])

        // The wake is reported first, then the link drops and returns.
        h.woke(after: 200, at: 700)
        h.callback(nil, at: 700.1)
        XCTAssertNil(h.policy.nextDue)
        h.callback(wifi, at: 700.5)
        XCTAssertEqual(h.run(until: 800), [702])
        XCTAssertEqual(h.previous, [[wifi], [wifi]])
    }

    func testWakeIsDecidedOnARepeatedCallbackWhenThePathWasUnreadable() {
        var h = harness(starting: wifi)
        h.woke(after: 200, at: 300)
        // No usable path when the settle timer fires, and no callback for the drop.
        h.path = nil
        XCTAssertEqual(h.run(until: 302), [])
        XCTAssertNil(h.policy.nextDue)
        h.callback(wifi, at: 303)
        XCTAssertEqual(h.run(until: 400), [304.5])
    }

    func testWakeOntoAnotherNetworkResetsOnce() {
        var h = harness(starting: wifi)
        h.woke(after: 200, at: 300)
        h.callback(cellular, at: 300.2)
        XCTAssertEqual(h.run(until: 400), [301.7])
        // Connections on the new interface were opened after the wake.
        XCTAssertEqual(h.previous, [[wifi]])
        XCTAssertEqual(h.policy.baseline, cellular)
    }

    func testWakeDuringPendingSettleCoalescesIntoOneFullReset() {
        var h = harness(starting: wifi)
        // A path change starts settling right before a long sleep.
        h.callback(cellular, at: 10)
        // On wake, drain() accounts for sleep before tick() runs.
        XCTAssertTrue(h.woke(after: 200, at: 211.5))
        // The wake starts a fresh post-wake settle delay rather than expiring against the pre-sleep burstStart.
        XCTAssertEqual(h.run(until: 212.9), [])
        XCTAssertEqual(h.run(until: 260), [213.0])
        // Both the pre-sleep baseline and the unsettled pre-sleep path are stale, so no address is kept.
        XCTAssertEqual(h.previous, [[wifi, cellular]])
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [wifi, cellular], current: cellular,
                                                     addresses: ["198.51.100.7"]))
        XCTAssertEqual(h.policy.baseline, cellular)
        XCTAssertNil(h.policy.nextDue)
    }

    func testWakeResetIsDeferredByTheResetInterval() {
        var h = harness(starting: wifi)
        h.callback(cellular, at: 10)
        XCTAssertEqual(h.run(until: 12), [11.5])
        h.woke(after: 200, at: 12)
        XCTAssertEqual(h.run(until: 16.4), [])
        XCTAssertEqual(h.run(until: 60), [16.5])
        XCTAssertEqual(h.previous.last, [cellular])
        XCTAssertNil(h.policy.nextDue)
    }

    func testWakeBeforeAnyConnectionDoesNotReset() {
        // Before the first path callback Core has not started.
        var early = PathHarness()
        XCTAssertFalse(early.woke(after: 200, at: 1))
        early.callback(wifi, at: 2)
        XCTAssertEqual(early.run(until: 60), [])

        // Core started offline: the first usable path is adopted, with or without a sleep.
        var offline = harness(starting: nil)
        XCTAssertTrue(offline.woke(after: 200, at: 300))
        offline.callback(wifi, at: 301)
        XCTAssertEqual(offline.run(until: 400), [])
        XCTAssertEqual(offline.policy.baseline, wifi)
        offline.callback(nil, at: 500)
        offline.callback(wifi, at: 530)
        XCTAssertEqual(offline.run(until: 600), [])
    }

    func testConnectionsOnTheNewInterfaceAreKept() {
        let addresses = ["198.51.100.7", "2001:db8:5::7", "fe80::1"]
        XCTAssertEqual(PathChangePolicy.keepLocalAddrs(previous: [wifi], current: cellular, addresses: addresses),
                       addresses)
        XCTAssertEqual(PathChangePolicy.keepLocalAddrs(previous: [cellular], current: wifi, addresses: ["192.168.1.20"]),
                       ["192.168.1.20"])
        XCTAssertEqual(PathChangePolicy.keepLocalAddrs(previous: [wifi, otherWifi], current: cellular,
                                                       addresses: addresses), addresses)
    }

    func testEveryConnectionIsClosedWhenLocalAddressesCannotTellPathsApart() {
        // The same interface may still carry an address of the previous network.
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [wifi], current: otherWifi, addresses: ["172.16.5.9"]))
        // So can a path Core dialed on while a reset was deferred.
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [cellular, otherWifi], current: wifi,
                                                     addresses: ["192.168.1.20"]))
        // A shared IPv4 address, here the 464XLAT one, is on both paths.
        let xlatWifi = PathSnapshot(interface: "wifi:en0", ipv4: ["192.0.0.2"], gateways: [])
        let xlatCellular = PathSnapshot(interface: "cellular:pdp_ip0", ipv4: ["192.0.0.2"], gateways: [])
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [xlatCellular], current: xlatWifi,
                                                     addresses: ["192.0.0.2", "2001:db8:5::7"]))
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [wifi], current: cellular, addresses: []))
        XCTAssertNil(PathChangePolicy.keepLocalAddrs(previous: [], current: cellular, addresses: ["198.51.100.7"]))
    }
}

@main
enum PathChangePolicyTestRunner {
    static func main() {
        let suite = PathChangePolicyTests.defaultTestSuite
        suite.run()
        guard let result = suite.testRun, result.executionCount > 0,
              result.totalFailureCount == 0 else { exit(1) }
    }
}
