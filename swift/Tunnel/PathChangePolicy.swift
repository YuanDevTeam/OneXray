import Foundation

/// The physical network the Core's outbound connections are opened on.
/// DNS servers, the tunnel interface and IPv6 privacy addresses are left out:
/// they change without breaking existing outbound sockets.
struct PathSnapshot: Equatable, Sendable {
    var interface: String
    var ipv4: [String]
    var gateways: [String]
    /// Global IPv6 /64 prefixes, kept only on IPv6-only networks, where they are the
    /// only sign of a new attachment. On dual-stack networks IPv4 identifies the
    /// network, and a late IPv6 address would only cause a second reset.
    var ipv6Prefixes: [String]

    init(interface: String, ipv4: [String], gateways: [String], ipv6Prefixes: [String] = []) {
        self.interface = interface
        self.ipv4 = Array(Set(ipv4)).sorted()
        self.gateways = Array(Set(gateways)).sorted()
        let ipv6Only = self.ipv4.allSatisfy(Self.isXlatClient)
        self.ipv6Prefixes = ipv6Only ? Array(Set(ipv6Prefixes)).sorted() : []
    }

    /// 192.0.0.0/29 is the 464XLAT client address, not a network of its own.
    private static func isXlatClient(_ address: String) -> Bool {
        let octets = address.split(separator: ".").compactMap { UInt8($0) }
        return octets.count == 4 && octets[0] == 192 && octets[1] == 0 && octets[2] == 0 && octets[3] < 8
    }

    /// The /64 prefix of a global unicast IPv6 address (2000::/3). Link-local,
    /// unique-local (including the tunnel's fc00::/7) and other scopes return nil.
    static func globalPrefix64(_ address: [UInt8]) -> String? {
        guard address.count == 16, address[0] & 0xE0 == 0x20 else { return nil }
        let groups = stride(from: 0, to: 8, by: 2).map {
            String(UInt16(address[$0]) << 8 | UInt16(address[$0 + 1]), radix: 16)
        }
        return groups.joined(separator: ":") + "::/64"
    }
}

/// Decides when a physical path change requires resetting Core's outbound
/// connections. Pure and clock-driven so it can be tested without Network.framework.
/// Times are seconds on a monotonic clock that keeps counting while the device sleeps.
///
/// iOS reports no error on sockets left on the previous interface, so Xray keeps
/// reusing them until its own timeouts fire. Closing them makes Core dial again.
///
/// A sleep stalls the connections in the same way without any path change: a peer
/// that sent data while the device slept waits for its backed-off retransmission
/// timer before it sends anything again, so a connection that still acknowledges
/// Core's data can stay silent for up to a minute after the wake.
struct PathChangePolicy: Sendable {
    struct Tunables: Sendable {
        /// Wait for the system to finish moving routes after the last change of a burst.
        var settleDelay = 1.5
        /// Slow flapping cannot postpone the reset beyond this.
        var maxBurst = 8.0
        /// Later resets are deferred, never dropped. A reset keeps nothing in memory,
        /// so this only stops a flapping path from closing connections all the time.
        var minInterval = 5.0
        /// A shorter sleep is ignored. A peer's retransmission arrives within about
        /// the time the device slept, so such connections recover by themselves.
        var minSleep = 10.0
    }

    let tunables: Tunables
    /// The path of the last reset, or of the start; nil while offline.
    private(set) var baseline: PathSnapshot?
    /// Paths other than the baseline that settled while a reset was deferred, so Core
    /// may have connections on them. A path that was current for less than the settle
    /// delay inside a burst is not recorded.
    private var strayed: [PathSnapshot] = []
    private var latest: PathSnapshot?
    /// The device slept since the last reset and the connections could not be closed
    /// at the wake, so those on every earlier path, the current one included, may be
    /// stalled.
    private var staleAfterSleep = false
    /// The time of a reset at a wake, while the path read at that moment has not yet
    /// lasted for the settle delay.
    private var wakeReset: Double?
    private var seeded = false
    private var burstStart: Double?
    private var settleDue: Double?
    private var deferredUntil: Double?
    private var lastReset: Double?

    init(_ tunables: Tunables = Tunables()) {
        self.tunables = tunables
    }

    var nextDue: Double? {
        [settleDue, deferredUntil].compactMap { $0 }.min()
    }

    /// Feeds one path callback. `snapshot` is nil when no physical path is usable.
    /// The first callback, taken before Core starts, becomes the baseline.
    mutating func update(_ snapshot: PathSnapshot?, now: Double) {
        guard seeded else {
            seeded = true
            latest = snapshot
            baseline = snapshot
            return
        }
        // With a reset after a sleep pending, or no baseline after a reset at a wake,
        // and nothing scheduled, a repeated callback still starts the settle delay.
        let undecided = staleAfterSleep || (baseline == nil && snapshot != nil)
        guard snapshot != latest || (undecided && settleDue == nil) else { return }
        if let reset = wakeReset, snapshot != baseline || now - reset >= tunables.settleDelay {
            wakeReset = nil
            // The path read at the wake was replaced before it settled, as when the
            // link drops right after the wake. Like any path that was current for less
            // than the settle delay it carries no connection, so the path that settles
            // next is adopted without another reset.
            if now - reset < tunables.settleDelay { baseline = nil }
        }
        latest = snapshot
        guard snapshot != nil else {
            // Nothing to reconnect onto; the burst restarts once a path returns.
            burstStart = nil
            settleDue = nil
            return
        }
        let start = burstStart ?? now
        burstStart = start
        settleDue = min(now + tunables.settleDelay, start + tunables.maxBurst)
    }

    enum Wake: Equatable, Sendable {
        /// Too short a sleep, or no path callback yet, so Core has no connection.
        case ignored
        /// Close every connection now.
        case resetNow
        /// `tick` decides once a path is usable and has settled.
        case pending
    }

    /// Feeds a wake after `slept` seconds of sleep. `current` is the path read at this
    /// moment and `armed` tells whether Core runs, so that a reset can be made.
    ///
    /// Every connection that is open at the wake was open across the sleep, so after
    /// `minSleep` or longer all of them are closed at once, on any path and without
    /// one: a connection Core opens after this is not caught by a later reset. The
    /// path logic then starts from the path read now.
    ///
    /// When the reset cannot be made now, the connections stay marked as stale and
    /// `tick` resets them after the settle delay of a change.
    mutating func woke(after slept: Double, now: Double, current: PathSnapshot?, armed: Bool = true) -> Wake {
        guard seeded, slept >= tunables.minSleep else { return .ignored }
        let tooSoon = lastReset.map { now - $0 < tunables.minInterval } ?? false
        guard armed, !tooSoon else {
            staleAfterSleep = true
            // Offline: the settle delay starts with the path that returns.
            guard let latest else { return .pending }
            // If a path change started before the sleep, connections opened on it
            // before sleep are stale too and must not be kept after waking.
            if latest != baseline, !strayed.contains(latest) {
                strayed.append(latest)
            }
            burstStart = now
            settleDue = now + tunables.settleDelay
            return .pending
        }
        lastReset = now
        baseline = current
        strayed = []
        staleAfterSleep = false
        burstStart = nil
        settleDue = nil
        deferredUntil = nil
        wakeReset = current == nil ? nil : now
        if let current {
            // Later callbacks are changes from the path read now, not from the one
            // before the sleep, so a return to that one is noticed.
            latest = current
        } else if latest != nil {
            // The path could not be read although no callback has reported it gone.
            // Look again after the settle delay in case none follows.
            burstStart = now
            settleDue = now + tunables.settleDelay
        }
        return .resetNow
    }

    /// Returns the earlier paths that connections may still be open on when they
    /// should be reset now, and nil otherwise. `current` is the path read at this
    /// moment, so addresses assigned after the last callback are included.
    /// Spurious calls are harmless.
    mutating func tick(now: Double, current: PathSnapshot?) -> [PathSnapshot]? {
        guard let due = nextDue, now >= due else { return nil }
        if let settle = settleDue, now >= settle {
            settleDue = nil
            burstStart = nil
        }
        if let deferred = deferredUntil, now >= deferred {
            deferredUntil = nil
        }
        // A burst still settling decides when it ends, under the same limit.
        guard settleDue == nil, let current else { return nil }
        guard let baseline else {
            // The Core started offline, or every connection was closed at a wake
            // without a lasting path, so no connection can be left on an old path.
            self.baseline = current
            staleAfterSleep = false
            return nil
        }
        // A return to the baseline still resets when connections were opened on a
        // path in between, because that path may be gone. After a sleep the
        // connections on the current path are as old as the others.
        let earlier = [baseline] + strayed
        let previous = staleAfterSleep ? earlier : earlier.filter { $0 != current }
        guard !previous.isEmpty else { return nil }
        if let last = lastReset, now - last < tunables.minInterval {
            deferredUntil = last + tunables.minInterval
            if current != baseline, !strayed.contains(current) { strayed.append(current) }
            return nil
        }
        lastReset = now
        self.baseline = current
        strayed = []
        staleAfterSleep = false
        wakeReset = nil
        return previous
    }

    /// Local addresses whose connections survive the reset, or nil to close every
    /// connection. After a move to another interface, connections already opened on
    /// the current one are kept. When an earlier path used the same interface, or
    /// shares an IPv4 address with the current one (such as the 464XLAT address), an
    /// old connection can have a local address that is still configured, so all
    /// connections are closed.
    static func keepLocalAddrs(previous: [PathSnapshot], current: PathSnapshot, addresses: [String]) -> [String]? {
        guard !addresses.isEmpty, !previous.isEmpty,
              previous.allSatisfy({ $0.interface != current.interface && Set($0.ipv4).isDisjoint(with: current.ipv4) })
        else { return nil }
        return addresses
    }
}
