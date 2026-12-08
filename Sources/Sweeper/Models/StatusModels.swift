import Foundation

/// The parts of `mo status --json` (and each `--watch` NDJSON line) the
/// dashboard shows. Every field is optional so a newer or older Mole that adds
/// or drops one still decodes.
struct StatusSnapshot: Decodable {
    struct Hardware: Decodable {
        let model: String?
        let cpuModel: String?
        let totalRam: String?
        let diskSize: String?
        let osVersion: String?
        let refreshRate: String?
    }

    struct CPU: Decodable {
        let usage: Double?
        let perCore: [Double]?
        let perCoreEstimated: Bool?
        let coreTypes: [String]?
        let load1: Double?
        let load5: Double?
        let load15: Double?
        let coreCount: Double?
        let logicalCpu: Double?
        let pCoreCount: Double?
        let eCoreCount: Double?
    }

    struct GPU: Decodable {
        let name: String?
        let usage: Double?
        let coreCount: Double?
        /// MiB.
        let memoryUsed: Double?
    }

    struct SwapApp: Decodable, Identifiable {
        let name: String?
        /// Bytes macOS compressed or swapped out of this app.
        let compressed: Double?

        var id: String { name ?? "" }
    }

    struct Memory: Decodable {
        let used: Double?
        let total: Double?
        let available: Double?
        let usedPercent: Double?
        let swapUsed: Double?
        let swapTotal: Double?
        let cached: Double?
        let pressure: String?
        let swapApps: [SwapApp]?
    }

    struct Disk: Decodable, Identifiable {
        let mount: String?
        let device: String?
        let used: Double?
        let total: Double?
        let usedPercent: Double?
        let fstype: String?
        let external: Bool?
        let smartStatus: String?
        let purgeable: Double?

        var id: String { (mount ?? "") + (device ?? "") }
    }

    /// MB/s. A one-shot `--json` has no previous sample and reports 0.
    struct DiskIO: Decodable {
        let readRate: Double?
        let writeRate: Double?
    }

    struct Network: Decodable, Identifiable {
        let name: String?
        let rxRateMbs: Double?
        let txRateMbs: Double?
        let ip: String?

        var id: String { name ?? UUID().uuidString }
    }

    struct Proxy: Decodable {
        let enabled: Bool?
        /// "TUN" for a VPN-style tunnel, otherwise the proxy kind (HTTP, SOCKS…).
        let type: String?
        let host: String?
    }

    struct Battery: Decodable {
        let percent: Double?
        let status: String?
        let timeLeft: String?
        let health: String?
        let cycleCount: Double?
        let capacity: Double?
    }

    struct Fan: Decodable, Identifiable {
        let name: String?
        let rpm: Double?
        let maxRpm: Double?

        var id: String { name ?? UUID().uuidString }
    }

    /// A USB-C or MagSafe port: "in" charges the Mac, "out" powers a device.
    struct Port: Decodable, Identifiable {
        let name: String?
        let connected: Bool?
        let direction: String?
        let voltage: Double?
        let current: Double?
        let power: Double?
        let contractVoltage: Double?
        let maxPower: Double?

        var id: String { name ?? UUID().uuidString }
    }

    struct Thermal: Decodable {
        let cpuTemp: Double?
        let cpuMaxTemp: Double?
        let gpuTemp: Double?
        let batteryTemp: Double?
        let fanSpeed: Double?
        let fanCount: Double?
        let systemPower: Double?
        let adapterPower: Double?
        let batteryPower: Double?
        let fans: [Fan]?
        let ports: [Port]?
    }

    struct Process: Decodable, Identifiable {
        let pid: Int
        let name: String?
        let cpu: Double?
        let memory: Double?
        let memoryBytes: Double?

        var id: Int { pid }
    }

    /// A process that stayed above the CPU threshold for the watch window.
    /// Only a long-running `--watch` sees one; a one-shot snapshot cannot.
    struct ProcessAlert: Decodable, Identifiable {
        let pid: Int?
        let name: String?
        let cpu: Double?
        let threshold: Double?
        let window: String?
        let status: String?

        var id: String { "\(pid ?? 0)-\(name ?? "")" }
    }

    let collectedAt: String?
    let host: String?
    let platform: String?
    let uptime: String?
    let uptimeSeconds: Double?
    let procs: Double?
    let hardware: Hardware?
    let healthScore: Double?
    let healthScoreMsg: String?
    let cpu: CPU?
    let gpu: [GPU]?
    let memory: Memory?
    let disks: [Disk]?
    let diskIo: DiskIO?
    let trashSize: Double?
    let network: [Network]?
    let proxy: Proxy?
    let batteries: [Battery]?
    let thermal: Thermal?
    let topProcesses: [Process]?
    let processAlerts: [ProcessAlert]?
    let zombieCount: Double?

    static func decode(_ data: Data) throws -> StatusSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(StatusSnapshot.self, from: data)
    }
}

// MARK: - Derived values, matching how `mo status` draws them

extension StatusSnapshot {
    struct Cluster: Identifiable {
        let label: String
        let usage: Double
        var id: String { label }
    }

    /// Average usage of the efficiency and performance cores, E first. Empty
    /// unless every core's kind is known and both kinds exist (Apple silicon).
    var cpuClusters: [Cluster] {
        guard let types = cpu?.coreTypes, let perCore = cpu?.perCore,
              !types.isEmpty, types.count == perCore.count else { return [] }
        var sums: [String: Double] = [:]
        var counts: [String: Int] = [:]
        for (kind, value) in zip(types, perCore) {
            sums[kind, default: 0] += value
            counts[kind, default: 0] += 1
        }
        guard let e = counts["E"], let p = counts["P"], e > 0, p > 0 else { return [] }
        return [
            Cluster(label: "E-core", usage: sums["E", default: 0] / Double(e)),
            Cluster(label: "P-core", usage: sums["P", default: 0] / Double(p)),
        ]
    }

    /// Download and upload across every interface, in MB/s.
    var networkTotals: (rx: Double, tx: Double) {
        (network ?? []).reduce((0, 0)) { ($0.0 + ($1.rxRateMbs ?? 0), $0.1 + ($1.txRateMbs ?? 0)) }
    }

    /// The Mac's LAN address: en0 first, then any other non-link-local one.
    var primaryIP: String? {
        let withIP = (network ?? []).filter { !($0.ip ?? "").isEmpty }
        if let en0 = withIP.first(where: { $0.name == "en0" }) { return en0.ip }
        return (withIP.first { !($0.ip ?? "").hasPrefix("169.254.") } ?? withIP.first)?.ip
    }

    /// "Tunnel" for a VPN-style tunnel, "Proxy HTTP" and the like otherwise.
    var proxyLabel: String? {
        guard proxy?.enabled == true else { return nil }
        let type = proxy?.type ?? ""
        return type == "TUN" ? "Tunnel" : "Proxy \(type)".trimmingCharacters(in: .whitespaces)
    }

    var activeProcessAlerts: [ProcessAlert] {
        (processAlerts ?? []).filter { $0.status == "active" }
    }

    /// Fast first collections skip processes, temperatures and batteries.
    var isPartial: Bool {
        (topProcesses ?? []).isEmpty
    }
}

extension StatusSnapshot.Battery {
    /// True on mains power, whether or not it is charging.
    var onAC: Bool {
        let s = (status ?? "").lowercased()
        return s == "charging" || s == "charged" || s == "ac" || s.contains("ac attached")
    }

    /// Mole's own battery verdict: capacity below 60% needs service, below 80%
    /// or over 1000 cycles is fair. Nil when capacity is unknown.
    var condition: (label: String, level: Int)? {
        let cap = capacity ?? 0
        let cycles = cycleCount ?? 0
        if cap > 0 && cap < 60 { return ("Service Soon", 2) }
        if cycles > 1000 || (cap > 0 && cap < 80) { return ("Fair", 1) }
        if cap <= 0 { return nil }
        return ("Healthy", 0)
    }
}

extension StatusSnapshot.Thermal {
    /// The port charging the Mac with a live reading; the largest if several.
    var liveInputPort: StatusSnapshot.Port? {
        (ports ?? [])
            .filter { $0.connected == true && $0.direction == "in" && ($0.power ?? 0) > 0 }
            .max { ($0.power ?? 0) < ($1.power ?? 0) }
    }

    /// Connected ports, charging first, then those powering a device.
    var connectedPorts: [StatusSnapshot.Port] {
        func rank(_ p: StatusSnapshot.Port) -> Int {
            switch p.direction {
            case "in": 0
            case "out": 1
            default: 2
            }
        }
        return (ports ?? []).filter { $0.connected == true }
            .enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    var freePorts: [String] {
        (ports ?? []).filter { $0.connected != true }.compactMap(\.name)
    }
}
