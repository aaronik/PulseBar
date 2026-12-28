import Foundation
import Darwin

struct ProcessUsage: Sendable {
    let pid: Int32
    let name: String
    let cpu: Double // Percentage of one logical CPU; may exceed 100% for multithreaded apps.
    let residentBytes: UInt64
}

actor ProcessSampler {
    private struct Counters {
        let cpuTicks: UInt64
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    private struct Candidate {
        let pid: Int32
        let cpu: Double
        let residentBytes: UInt64
    }

    private var pids = [Int32](repeating: 0, count: 1024)
    private var previous: [Int32: Counters] = [:]
    private var previousUptime: TimeInterval?
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    func sample() -> ProcessRankings {
        let uptime = ProcessInfo.processInfo.systemUptime
        // A full buffer may be truncated; grow and retry only when necessary.
        var bytes: Int32
        repeat {
            bytes = pids.withUnsafeMutableBufferPointer { buffer in
                proc_listpids(UInt32(PROC_ALL_PIDS), 0, buffer.baseAddress, Int32(buffer.count * MemoryLayout<Int32>.size))
            }
            if bytes < pids.count * MemoryLayout<Int32>.size { break }
            pids = [Int32](repeating: 0, count: pids.count * 2)
        } while true
        guard bytes > 0 else { return ProcessRankings(cpu: nil, memory: []) }

        var current: [Int32: Counters] = [:]
        current.reserveCapacity(previous.count)
        var candidates: [Candidate] = []
        candidates.reserveCapacity(previous.count)
        let interval = previousUptime.map { uptime - $0 } ?? 0
        // Convert Mach ticks to nanoseconds and then to percentage of one core.
        let cpuPercentPerTick = interval > 0
            ? Double(timebase.numer) / Double(max(timebase.denom, 1)) / (interval * 10_000_000)
            : 0

        for pid in pids.prefix(Int(bytes) / MemoryLayout<Int32>.size) where pid > 0 {
            guard !Task.isCancelled else { return ProcessRankings(cpu: nil, memory: []) }
            // Read counters and PID identity together so they describe the same task.
            var combined = proc_taskallinfo()
            let result = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &combined, Int32(MemoryLayout<proc_taskallinfo>.size))
            guard result == MemoryLayout<proc_taskallinfo>.size else { continue }
            let info = combined.ptinfo
            let bsd = combined.pbsd

            let total = info.pti_total_user.addingReportingOverflow(info.pti_total_system)
            guard !total.overflow else { continue }
            let counters = Counters(cpuTicks: total.partialValue,
                                    startSeconds: bsd.pbi_start_tvsec,
                                    startMicroseconds: bsd.pbi_start_tvusec)
            current[pid] = counters
            var percent = 0.0
            if cpuPercentPerTick > 0, let old = previous[pid], old.startSeconds == counters.startSeconds,
               old.startMicroseconds == counters.startMicroseconds,
               counters.cpuTicks >= old.cpuTicks {
                percent = Double(counters.cpuTicks - old.cpuTicks) * cpuPercentPerTick
            }
            candidates.append(Candidate(pid: pid, cpu: percent, residentBytes: info.pti_resident_size))
        }
        previous = current
        previousUptime = uptime

        var names: [Int32: String] = [:]
        func resolve(_ candidate: Candidate) -> ProcessUsage {
            let pid = candidate.pid
            let name = names[pid] ?? Self.processName(pid)
            names[pid] = name
            return ProcessUsage(pid: pid, name: name, cpu: candidate.cpu, residentBytes: candidate.residentBytes)
        }
        let cpu = candidates.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(5)
        let memory = candidates.sorted { $0.residentBytes > $1.residentBytes }.prefix(5)
        return ProcessRankings(cpu: interval > 0 ? cpu.map(resolve) : nil, memory: memory.map(resolve))
    }

    private static func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = buffer.withUnsafeMutableBufferPointer {
            proc_name(pid, $0.baseAddress, UInt32($0.count))
        }
        guard length > 0 else { return "Process \(pid)" }
        let name = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Process \(pid)" : name
    }
}
