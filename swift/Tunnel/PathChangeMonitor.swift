import Darwin
import Foundation
import Network

/// Watches the extension's own default path, which bypasses the tunnel. Start it
/// before Core so its first path is the one Core dials on; once armed, it calls
/// `onReset` on its private queue after the physical network has settled on a
/// different interface, address or gateway, or on macOS at once when the device
/// wakes from a sleep that stalls the connections on any path. The argument lists
/// the local addresses whose connections to keep, or is nil to close all of them.
final class PathChangeMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "net.yuandev.onexray.tunnel.path")
    // Everything below is confined to `queue`.
    private var policy: PathChangePolicy
    private var path: NWPath?
    private var onReset: (@Sendable ([String]?) -> Void)?
    private var timer: DispatchSourceTimer?
    private var cancelled = false
    #if os(macOS)
    // Readings of a clock that counts sleep and of one that does not. The gap
    // between them grows by the time the device slept.
    private var clocks = PathChangeMonitor.readClocks()
    private var sleepCheck: DispatchSourceTimer?
    /// Seconds of uptime between looks at the clocks.
    private static let sleepCheckInterval = 2
    #endif

    init(policy: PathChangePolicy = PathChangePolicy()) {
        self.policy = policy
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in self?.handle(path) }
        monitor.start(queue: queue)
        #if os(macOS)
        queue.async { self.startSleepCheck() }
        #endif
    }

    #if os(macOS)
    /// On AC power a Mac keeps its Wi-Fi link through a sleep, so no path callback
    /// follows the wake. The timer runs on uptime: it fires within one interval of
    /// waking and is the only notice of the sleep that needs nothing from the system.
    private func startSleepCheck() {
        guard !cancelled, sleepCheck == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = DispatchTimeInterval.seconds(Self.sleepCheckInterval)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self, !self.cancelled, self.accountForSleep() else { return }
            self.drain()
        }
        timer.resume()
        sleepCheck = timer
    }
    #endif

    /// Changes seen before arming are kept and decided once Core runs.
    func arm(onReset: @escaping @Sendable ([String]?) -> Void) {
        queue.async {
            guard !self.cancelled else { return }
            self.onReset = onReset
            self.drain()
        }
    }

    /// The system reported a wake. The periodic check and any path callback notice
    /// the sleep as well, so a wake that is not reported delays the reset by at most
    /// one check interval. The sleep counts on macOS only.
    func noteWake() {
        queue.async {
            guard !self.cancelled else { return }
            self.accountForSleep()
            self.drain()
        }
    }

    func cancel() {
        monitor.cancel()
        queue.async {
            self.cancelled = true
            self.onReset = nil
            self.timer?.cancel()
            self.timer = nil
            #if os(macOS)
            self.sleepCheck?.cancel()
            self.sleepCheck = nil
            #endif
        }
    }

    /// Keeps counting while the device sleeps, so the reset interval is a wall-time limit.
    private static func now() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
    }

    #if os(macOS)
    private static func readClocks() -> (continuous: Double, awake: Double) {
        (Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9,
         Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9)
    }
    #endif

    /// Passes the sleep since the last call to the policy and returns whether it
    /// counts. After a sleep long enough to stall the connections it closes all of
    /// them at once when Core runs, before Core can open new ones that a later
    /// reset would catch; otherwise the policy decides at the next tick. Each call
    /// starts a new measurement, so sleeps too short to matter do not add up between
    /// calls. The stall was measured on a Mac, which receives nothing while it
    /// sleeps, with or without its Wi-Fi link. It was not looked for on iOS, where a
    /// reset on every wake would cut long-lived flows.
    @discardableResult
    private func accountForSleep() -> Bool {
        #if os(macOS)
        let reading = Self.readClocks()
        let slept = (reading.continuous - clocks.continuous) - (reading.awake - clocks.awake)
        clocks = reading
        guard slept >= policy.tunables.minSleep else { return false }
        let current = path == nil ? nil : Self.read(monitor.currentPath)?.snapshot
        switch policy.woke(after: slept, now: Self.now(), current: current, armed: onReset != nil) {
        case .ignored:
            return false
        case .pending:
            YGLog("woke after \(Int(slept)) s of sleep")
        case .resetNow:
            YGLog("woke after \(Int(slept)) s of sleep, resetting connections")
            onReset?(nil)
        }
        return true
        #else
        return false
        #endif
    }

    private func handle(_ path: NWPath) {
        guard !cancelled else { return }
        accountForSleep()
        self.path = path
        let snapshot = Self.read(path)?.snapshot
        YGLog("path update \(path.status) \(snapshot?.interface ?? "offline")")
        policy.update(snapshot, now: Self.now())
        drain()
    }

    private func drain() {
        guard !cancelled, let onReset else { return }
        accountForSleep()
        // After the first callback, read the monitor's current path so the gateways and
        // interface order are as fresh as the addresses read from getifaddrs().
        let current = path == nil ? nil : Self.read(monitor.currentPath)
        if let previous = policy.tick(now: Self.now(), current: current?.snapshot), let current {
            let keep = PathChangePolicy.keepLocalAddrs(
                previous: previous, current: current.snapshot, addresses: current.addresses)
            YGLog("path changed, resetting connections, keeping \(keep?.count ?? 0) addresses")
            onReset(keep)
        }
        timer?.cancel()
        timer = nil
        guard let due = policy.nextDue else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Uptime timers pause during sleep and ignore clock changes; waking at most every
        // 5 s of uptime lets drain() catch a deadline that passed while the device slept.
        timer.schedule(deadline: .now() + min(max(0, due - Self.now()), 5), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        self.timer = timer
    }

    /// The tunnel interface is `.other` and is skipped; `availableInterfaces` is in
    /// preference order, so the first physical one carries the Core's connections.
    /// `addresses` lists every address of that interface.
    static func read(_ path: NWPath) -> (snapshot: PathSnapshot, addresses: [String])? {
        let physical: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet]
        guard path.status == .satisfied,
              let interface = path.availableInterfaces.first(where: { physical.contains($0.type) }) else {
            return nil
        }
        let gateways = path.gateways.compactMap { endpoint -> String? in
            guard case let .hostPort(host, _) = endpoint, case let .ipv4(address) = host else { return nil }
            return "\(address)"
        }
        let addresses = addresses(of: interface.name)
        let snapshot = PathSnapshot(
            interface: "\(interface.type):\(interface.name)",
            ipv4: addresses.ipv4,
            gateways: gateways,
            ipv6Prefixes: addresses.ipv6Prefixes
        )
        return (snapshot, addresses.ipv4 + addresses.ipv6)
    }

    /// IPv4 and IPv6 addresses of one interface, and its global unicast IPv6 /64 prefixes.
    private static func addresses(of name: String) -> (ipv4: [String], ipv6: [String], ipv6Prefixes: [String]) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return ([], [], []) }
        defer { freeifaddrs(head) }
        var ipv4: [String] = []
        var ipv6: [String] = []
        var prefixes: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr,
                  String(cString: entry.pointee.ifa_name) == name else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if family == AF_INET {
                ipv4.append(text)
                continue
            }
            // Zones are dropped; libXray compares addresses without them.
            ipv6.append(String(text.prefix { $0 != "%" }))
            let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
            }
            if let prefix = PathSnapshot.globalPrefix64(bytes) { prefixes.append(prefix) }
        }
        return (ipv4, ipv6, prefixes)
    }
}
