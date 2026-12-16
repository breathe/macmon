import Cocoa
import Kit

// `totalSize` is written once in setup(); read() only reads it.
nonisolated internal final class UsageReader: Reader<RAM_Usage>, @unchecked Sendable {
    public private(set) var totalSize: Double = 0
    private static let pageSize = Double(getpagesize())
    
    public override func setup() {
        var stats = host_basic_info()
        var count = UInt32(MemoryLayout<host_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_info(machHostPort, HOST_BASIC_INFO, $0, &count)
            }
        }
        
        if kerr == KERN_SUCCESS {
            self.totalSize = Double(stats.max_mem)
            return
        }
        
        self.totalSize = 0
        error("host_info(): \(String(cString: mach_error_string(kerr), encoding: String.Encoding.ascii) ?? "unknown error")", log: self.log)
    }
    
    public override func read() {
        var stats = vm_statistics64()
        var count = UInt32(MemoryLayout<vm_statistics64_data_t>.offset(of: \.swapped_count)! / MemoryLayout<integer_t>.size)
        
        let result: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(machHostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        
        if result == KERN_SUCCESS {
            let active = Double(stats.active_count) * UsageReader.pageSize
            let speculative = Double(stats.speculative_count) * UsageReader.pageSize
            let inactive = Double(stats.inactive_count) * UsageReader.pageSize
            let wired = Double(stats.wire_count) * UsageReader.pageSize
            let compressed = Double(stats.compressor_page_count) * UsageReader.pageSize
            let purgeable = Double(stats.purgeable_count) * UsageReader.pageSize
            let external = Double(stats.external_page_count) * UsageReader.pageSize
            let swapins = Int64(stats.swapins)
            let swapouts = Int64(stats.swapouts)
            
            let used = active + inactive + speculative + wired + compressed - purgeable - external
            let free = self.totalSize - used
            
            var intSize: size_t = MemoryLayout<uint>.size
            var pressureLevel: Int = 0
            sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevel, &intSize, nil, 0)
            
            var pressureValue: RAMPressure
            switch pressureLevel {
            case 2: pressureValue = .warning
            case 4: pressureValue = .critical
            default: pressureValue = .normal
            }
            
            var memoryLevel: Int32 = 0
            var memoryLevelSize = MemoryLayout<Int32>.size
            var pressurePercentage: Int? = nil
            if sysctlbyname("kern.memorystatus_level", &memoryLevel, &memoryLevelSize, nil, 0) == 0,
               memoryLevelSize == MemoryLayout<Int32>.size, (0...100).contains(memoryLevel) {
                pressurePercentage = 100 - Int(memoryLevel)
            }
            
            var stringSize: size_t = MemoryLayout<xsw_usage>.size
            var swap: xsw_usage = xsw_usage()
            sysctlbyname("vm.swapusage", &swap, &stringSize, nil, 0)
            
            self.callback(RAM_Usage(
                total: self.totalSize,
                used: used,
                free: free,
                
                active: active,
                inactive: inactive,
                wired: wired,
                compressed: compressed,
                
                app: used - wired - compressed,
                cache: purgeable + external,
                
                swap: Swap(
                    total: Double(swap.xsu_total),
                    used: Double(swap.xsu_used),
                    free: Double(swap.xsu_avail)
                ),
                pressure: Pressure(level: pressureLevel, value: pressureValue, percentage: pressurePercentage),
                
                swapins: swapins,
                swapouts: swapouts
            ))
            return
        }
        
        error("host_statistics64(): \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")", log: self.log)
    }
}

// Top processes by memory (physical footprint, as Activity Monitor shows it), from the kernel
// ledger, which covers every process without root. Optionally grouped under the responsible app.
nonisolated public final class ProcessReader: Reader<[TopProcess]>, @unchecked Sendable {
    private let title: String = "RAM"
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }
    
    private var combinedProcesses: Bool {
        Store.shared.bool(key: "\(self.title)_combinedProcesses", defaultValue: false)
    }
    
    public override func setup() {
        self.popup = true
        self.preview = true
        self.setInterval(Store.shared.int(key: "\(self.title)_updateTopInterval", defaultValue: 1))
    }
    
    public override func read() {
        let limit = self.numberOfProcesses
        guard limit > 0 else { return }
        guard let stats = ProcessLedger.processStats() else {
            self.callback([])
            return
        }
        
        var processes = stats.map { TopProcess(pid: Int($0.pid), name: $0.name, usage: Double($0.memory)) }
        if self.combinedProcesses {
            let names = Dictionary(stats.map { (Int($0.pid), $0.name) }, uniquingKeysWith: { first, _ in first })
            processes = Dictionary(grouping: processes) { ProcessReader.responsiblePid($0.pid) }.map { pid, members in
                TopProcess(pid: pid, name: names[pid] ?? members[0].name, usage: members.reduce(0) { $0 + $1.usage })
            }
        }
        self.callback(Array(processes.sorted { $0.usage > $1.usage }.prefix(limit)))
    }
    
    private typealias ResponsiblePidFunction = @convention(c) (CInt) -> CInt
    
    // responsibility_get_pid_responsible_for_pid is private libSystem API, looked up at runtime.
    private static let responsiblePidFunction: ResponsiblePidFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -1), "responsibility_get_pid_responsible_for_pid") else {
            error("responsibility_get_pid_responsible_for_pid is unavailable")
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsiblePidFunction.self)
    }()
    
    static func responsiblePid(_ pid: Int) -> Int {
        guard let function = ProcessReader.responsiblePidFunction else { return pid }
        let responsible = function(CInt(pid))
        return responsible == -1 ? pid : Int(responsible)
    }
}
