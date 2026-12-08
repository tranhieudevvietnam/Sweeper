import Foundation
@testable import Sweeper
import Testing

/// One `mo status --watch` line, trimmed, in the shape Mole 1.70 prints on an
/// M1 Pro on mains power with a tunnel up.
private let watchLine = #"""
{"host":"Mac.local","uptime":"1h 47m","uptime_seconds":6462,"procs":852,
"cpu":{"usage":53.1,"per_core":[100,100,40,42,41,40,43,41,42,41],"per_core_estimated":false,
"load1":49.59,"load5":45.19,"load15":42.1,"core_count":10,"logical_cpu":10,"p_core_count":8,"e_core_count":2,
"core_types":["E","E","P","P","P","P","P","P","P","P"]},
"gpu":[{"name":"Apple M1 Pro","usage":52,"memory_used":1331.2,"memory_total":0,"core_count":16}],
"memory":{"used":27152908288,"total":34359738368,"available":7206830080,"used_percent":79.0,
"swap_used":9591521280,"swap_total":10737418240,"cached":3795501056,"pressure":"warn",
"swap_apps":[{"name":"dart","compressed":9883877376},{"name":"java","compressed":4556062720}]},
"disks":[{"mount":"/","device":"/dev/disk3s1s1","used":618834691869,"total":994662584320,"used_percent":62.2,
"fstype":"apfs","external":false,"smart_status":"verified","purgeable":24222165219},
{"mount":"/Library/Developer/CoreSimulator/Volumes/iOS_23B86","used":22812704768,"total":23389536256,"external":true}],
"disk_io":{"read_rate":2.7,"write_rate":0.1},
"network":[{"name":"en0","rx_rate_mbs":0.02,"tx_rate_mbs":0.001,"ip":"192.168.1.20"},
{"name":"anri0","rx_rate_mbs":0.001,"tx_rate_mbs":0,"ip":""},{"name":"en9","rx_rate_mbs":0,"tx_rate_mbs":0,"ip":"169.254.214.180"}],
"network_history":{"rx_history":[0.01,0.02],"tx_history":[0,0.001]},
"proxy":{"enabled":true,"type":"TUN","host":"utun0+"},
"batteries":[{"percent":95,"status":"AC","time_left":"","health":"Good","cycle_count":274,"capacity":84}],
"thermal":{"cpu_temp":71.8,"cpu_max_temp":73.3,"gpu_temp":0,"battery_temp":36.3,"system_power":32.7,"adapter_power":65,
"fans":[{"name":"Left","rpm":2982,"max_rpm":5779},{"name":"Right","rpm":3200,"max_rpm":6241}],
"ports":[{"name":"USB-C 1","connected":true,"direction":"out","voltage":5.2,"current":1.63,"power":8.5,"contract_voltage":5,"max_power":15},
{"name":"USB-C 2","connected":false},
{"name":"USB-C 3","connected":true,"direction":"out","voltage":5.2,"current":0.23,"power":1.2,"max_power":15},
{"name":"MagSafe","connected":true,"direction":"in","voltage":20.2,"current":1.5,"power":30.2,"contract_voltage":20,"max_power":65}]},
"top_processes":[{"pid":1,"name":"WindowServer","cpu":42.1,"memory":0.7,"memory_bytes":224231424}],
"process_alerts":[{"pid":7,"name":"node","cpu":180,"threshold":100,"window":"5m0s","status":"active"},
{"pid":8,"name":"old","cpu":120,"threshold":100,"window":"5m0s","status":"recovered"}],
"zombie_count":0}
"""#

private func snapshot(_ json: String = watchLine) throws -> StatusSnapshot {
    try StatusSnapshot.decode(Data(json.utf8))
}

@Test func watchLineDecodesTheTerminalFields() throws {
    let s = try snapshot()
    #expect(s.gpu?.first?.memoryUsed == 1331.2)
    #expect(s.memory?.cached == 3795501056)
    #expect(s.memory?.swapApps?.map(\.name) == ["dart", "java"])
    #expect(s.diskIo?.readRate == 2.7)
    #expect(s.disks?.last?.external == true)
    #expect(s.thermal?.cpuMaxTemp == 73.3)
    #expect(s.thermal?.ports?.count == 4)
    #expect(s.thermal?.ports?.last?.contractVoltage == 20)
    #expect(s.isPartial == false)
}

@Test func clustersAverageEfficiencyAndPerformanceCores() throws {
    let clusters = try snapshot().cpuClusters
    #expect(clusters.map(\.label) == ["E-core", "P-core"])
    #expect(clusters[0].usage == 100)
    #expect(abs(clusters[1].usage - 41.25) < 0.001)
}

@Test func clustersNeedAKindForEveryCore() throws {
    let intel = try snapshot(#"{"cpu":{"per_core":[10,20,30,40]}}"#)
    #expect(intel.cpuClusters.isEmpty)
    let mismatched = try snapshot(#"{"cpu":{"per_core":[10,20,30],"core_types":["E","P"]}}"#)
    #expect(mismatched.cpuClusters.isEmpty)
    let onlyP = try snapshot(#"{"cpu":{"per_core":[10,20],"core_types":["P","P"]}}"#)
    #expect(onlyP.cpuClusters.isEmpty)
}

@Test func portsListChargingFirstAndFoldFreeOnes() throws {
    let thermal = try #require(try snapshot().thermal)
    #expect(thermal.connectedPorts.map(\.name) == ["MagSafe", "USB-C 1", "USB-C 3"])
    #expect(thermal.freePorts == ["USB-C 2"])
    #expect(thermal.liveInputPort?.name == "MagSafe")
    #expect(thermal.liveInputPort?.power == 30.2)
}

@Test func inputPortNeedsALiveReading() throws {
    let s = try snapshot(#"{"thermal":{"adapter_power":96,"ports":[{"name":"USB-C 1","connected":true,"direction":"in","contract_voltage":20,"max_power":96}]}}"#)
    #expect(s.thermal?.liveInputPort == nil)
}

@Test func networkLineMatchesTheTerminal() throws {
    let s = try snapshot()
    #expect(s.proxyLabel == "Tunnel")
    #expect(s.primaryIP == "192.168.1.20")
    #expect(abs(s.networkTotals.rx - 0.021) < 0.0001)
    let http = try snapshot(#"{"proxy":{"enabled":true,"type":"HTTP"},"network":[{"name":"en9","ip":"169.254.1.2"},{"name":"en5","ip":"10.0.0.4"}]}"#)
    #expect(http.proxyLabel == "Proxy HTTP")
    #expect(http.primaryIP == "10.0.0.4")
    let off = try snapshot(#"{"proxy":{"enabled":false,"type":""}}"#)
    #expect(off.proxyLabel == nil)
}

@Test func batteryConditionUsesMoleThresholds() throws {
    func condition(_ cycles: Int, _ capacity: Int) throws -> String? {
        try snapshot(#"{"batteries":[{"status":"AC","cycle_count":\#(cycles),"capacity":\#(capacity)}]}"#)
            .batteries?.first?.condition?.label
    }
    #expect(try condition(274, 84) == "Healthy")
    #expect(try condition(274, 79) == "Fair")
    #expect(try condition(1200, 90) == "Fair")
    #expect(try condition(300, 55) == "Service Soon")
    #expect(try condition(300, 0) == nil)
    #expect(try snapshot().batteries?.first?.onAC == true)
}

@Test func onlyActiveAlertsAreShown() throws {
    #expect(try snapshot().activeProcessAlerts.map(\.name) == ["node"])
}

@Test func fastFirstCollectionIsPartial() throws {
    #expect(try snapshot(#"{"cpu":{"usage":12},"top_processes":[]}"#).isPartial)
    #expect(try snapshot(#"{"cpu":{"usage":12}}"#).isPartial)
}

@Test func ratesPrintLikeMoStatus() {
    #expect(StatusView.rate(0.004) == "0 MB/s")
    #expect(StatusView.rate(0.02) == "0.02 MB/s")
    #expect(StatusView.rate(2.74) == "2.7 MB/s")
    #expect(StatusView.rate(31.6) == "32 MB/s")
    #expect(StatusView.rate(nil) == "–")
}

@Test func sizesPrintLikeMole() {
    #expect(Format.bytes(27_063_000_000) == "25.2 GB")
    #expect(Format.bytes(1_073_741_824) == "1024.0 MB")
    #expect(Format.bytes(1_536) == "1.5 KB")
    #expect(Format.bytes(512) == "512 B")
    #expect(Format.bytes(nil) == "–")
}

@Test func menuBarReadingKeepsTheWholePercentsTheItemShows() throws {
    let reading = StatusModel.MenuBarReading(try snapshot())
    #expect(reading == StatusModel.MenuBarReading(cpu: 53, memory: 79))
    // A change below half a percent leaves the item as it is.
    let nudged = try snapshot(watchLine.replacingOccurrences(of: #""usage":53.1"#, with: #""usage":53.4"#))
    #expect(StatusModel.MenuBarReading(nudged) == reading)
    let missing = try snapshot(#"{"cpu":{"usage":12.5}}"#)
    #expect(StatusModel.MenuBarReading(missing) == StatusModel.MenuBarReading(cpu: 13, memory: nil))
}
