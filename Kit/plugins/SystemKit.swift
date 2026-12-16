import Cocoa

nonisolated public enum Platform: String, Codable, Sendable {
    case m1
    case m1Pro
    case m1Max
    case m1Ultra
    
    case m2
    case m2Pro
    case m2Max
    case m2Ultra
    
    case m3
    case m3Pro
    case m3Max
    case m3Ultra
    
    case m4
    case m4Pro
    case m4Max
    
    case m5
    case m5Pro
    case m5Max
    case m5Ultra
    
    case m6
    case m6Pro
    case m6Max
    
    case a18Pro
    
    public static var apple: [Platform] {
        return [
            .m1, .m1Pro, .m1Max, .m1Ultra,
            .m2, .m2Pro, .m2Max, .m2Ultra,
            .m3, .m3Pro, .m3Max, .m3Ultra,
            .m4, .m4Pro, .m4Max,
            .m5, .m5Pro, .m5Max, .m5Ultra,
            .m6, .m6Pro, .m6Max,
            .a18Pro
        ]
    }
    
    public var generation: Int {
        switch self {
        case .a18Pro: return 0
        case .m1, .m1Pro, .m1Max, .m1Ultra: return 1
        case .m2, .m2Pro, .m2Max, .m2Ultra: return 2
        case .m3, .m3Pro, .m3Max, .m3Ultra: return 3
        case .m4, .m4Pro, .m4Max: return 4
        case .m5, .m5Pro, .m5Max, .m5Ultra: return 5
        case .m6, .m6Pro, .m6Max: return 6
        }
    }
    
    public func isNewerThan(_ other: Platform) -> Bool {
        return self.generation > other.generation
    }
    
    public func isNewerThanOrEqual(_ other: Platform) -> Bool {
        return self.generation >= other.generation
    }
    
    public static var m1Gen: [Platform] {
        return [.m1, .m1Pro, .m1Max, .m1Ultra]
    }
    public static var m2Gen: [Platform] {
        return [.m2, .m2Pro, .m2Max, .m2Ultra]
    }
    public static var m3Gen: [Platform] {
        return [.m3, .m3Pro, .m3Max, .m3Ultra]
    }
    public static var m4Gen: [Platform] {
        return [.m4, .m4Pro, .m4Max]
    }
    public static var m5Gen: [Platform] {
        return [.m5, .m5Pro, .m5Max, .m5Ultra]
    }
    public static var m6Gen: [Platform] {
        return [.m6, .m6Pro, .m6Max]
    }
    
    public static var all: [Platform] {
        return apple
    }
}

nonisolated public enum deviceType: String, Sendable {
    case unknown
    case macMini
    case macPro
    case iMac
    case iMacPro
    case macbook
    case macbookNeo
    case macbookAir
    case macbookPro
    case macStudio
    
    public static var all: [deviceType] {
        return [.macMini, .macPro, .iMac, .iMacPro, .macbook, .macbookNeo, .macbookAir, .macbookPro, .macStudio]
    }
}

nonisolated public enum coreType: Int, Codable, Sendable {
    case unknown = -1
    case efficiency = 1
    case performance = 2
    case `super` = 3
}

nonisolated public struct model_s: @unchecked Sendable { // NSImage icon: set once, never mutated
    public var id: String = ""
    public let name: String
    public let year: Int
    public let type: deviceType
    public var icon: NSImage = NSImage(named: NSImage.Name("imacPro"))!
}

nonisolated public struct os_s: Sendable {
    public let name: String
    public let version: OperatingSystemVersion
    public let build: String
}

nonisolated public struct core_s: Codable, Sendable {
    public var id: Int32
    public var type: coreType
}

nonisolated public struct cpu_s: Codable, Sendable {
    public var name: String? = nil
    public var physicalCores: Int8? = nil
    public var logicalCores: Int8? = nil
    public var eCores: Int32? = nil
    public var pCores: Int32? = nil
    public var sCores: Int32? = nil
    public var cores: [core_s]? = nil
    public var eCoreFrequencies: [Int32]? = nil
    public var pCoreFrequencies: [Int32]? = nil
    public var sCoreFrequencies: [Int32]? = nil
}

nonisolated public struct dimm_s: Codable, Sendable {
    public var bank: Int? = nil
    public var channel: String? = nil
    public var type: String? = nil
    public var size: String? = nil
    public var speed: String? = nil
}

nonisolated public struct ram_s: Codable, Sendable {
    public var dimms: [dimm_s] = []
}

nonisolated public struct gpu_s: Codable, Sendable {
    public var id: String? = nil
    public var name: String? = nil
    public var vendor: String? = nil
    public var vram: String? = nil
    public var cores: Int? = nil
    public var frequencies: [Int32]? = nil
}

nonisolated public struct disk_s: Codable, Sendable {
    public var id: String? = nil
    public var name: String? = nil
    public var size: Int64? = nil
    public var fileSystem: String? = nil
}

nonisolated public struct display_s: Codable, Sendable {
    public var id: String? = nil
    public var name: String? = nil
    public var resolution: CGSize? = nil
    public var size: Double? = nil
    public var refreshRate: Double? = nil
    public var isBuiltIn: Bool? = nil
    public var isMain: Bool? = nil
    
    public var vendor: String? = nil
    public var model: String? = nil
    public var serialNumber: String? = nil
}

nonisolated public struct info_s: Sendable {
    public var cpu: cpu_s? = nil
    public var ram: ram_s? = nil
    public var gpu: [gpu_s]? = nil
    public var disk: [disk_s]? = nil
}

nonisolated public struct device_s: Sendable {
    public var model: model_s = model_s(
        name: localizedString("Unknown"),
        year: Calendar.current.component(.year, from: Date()),
        type: .unknown,
    )
    public var arch: String = "unknown"
    public var serialNumber: String? = nil
    public var bootDate: Date? = nil
    
    public var os: os_s? = nil
    public var info: info_s = info_s()
    public var platform: Platform? = nil
}

// Hardware and OS facts gathered once at startup. `device` is only written during init, so the
// object can be read from any thread.
nonisolated public final class SystemKit: @unchecked Sendable {
    public static let shared = SystemKit()
    
    public private(set) var device: device_s = device_s()
    
    // Display configuration changes at runtime and NSScreen is main-actor only, so it is read on demand.
    @MainActor public var displays: [display_s]? { self.getDisplayInfo() }
    
    public init() {
        let (modelID, serialNumber) = self.modelAndSerialNumber()
        if let serialNumber {
            self.device.serialNumber = serialNumber
        }
        if let modelName = modelID ?? self.getModelID(), let model = deviceDict[modelName] {
            self.device.model = model
            self.device.model.id = modelName
            self.device.model.icon = self.getIcon(type: self.device.model.type, year: self.device.model.year)
        } else if let model = self.getModel() {
            self.device.model = model
        }
        
        self.device.arch = "arm64"
        
        self.device.bootDate = self.bootDate()
        
        let procInfo = ProcessInfo()
        let systemVersion = procInfo.operatingSystemVersion
        
        var build = localizedString("Unknown")
        let buildArr = procInfo.operatingSystemVersionString.split(separator: "(")
        if buildArr.indices.contains(1) {
            build = buildArr[1].replacingOccurrences(of: "Build ", with: "").replacingOccurrences(of: ")", with: "")
        }
        
        let version = systemVersion.majorVersion > 10 ? "\(systemVersion.majorVersion)" : "\(systemVersion.majorVersion).\(systemVersion.minorVersion)"
        self.device.os = os_s(name: osDict[version] ?? localizedString("Unknown"), version: systemVersion, build: build)
        
        (self.device.info.cpu, self.device.platform) = self.getCPUInfo()
        self.device.info.ram = self.getRamInfo()
        self.device.info.gpu = self.getGPUInfo()
        self.device.info.disk = self.getDiskInfo()
    }
    
    public func getModelID() -> String? {
        var mib = [CTL_HW, HW_MODEL]
        var size = MemoryLayout<io_name_t>.size
        
        let pointer = UnsafeMutablePointer<io_name_t>.allocate(capacity: 1)
        defer {
            pointer.deallocate()
        }
        let result = sysctl(&mib, u_int(mib.count), pointer, &size, nil, 0)
        
        if result == KERN_SUCCESS {
            return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
        }
        
        error("error call sysctl(): \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")")
        return nil
    }
    
    func modelAndSerialNumber() -> (String?, String?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        
        var modelIdentifier: String?
        if let property = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0), let value = property.takeUnretainedValue() as? Data {
            modelIdentifier = String(data: value, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        }
        
        var serialNumber: String?
        if let property = IORegistryEntryCreateCFProperty(service, kIOPlatformSerialNumberKey as CFString, kCFAllocatorDefault, 0), let value = property.takeUnretainedValue() as? String {
            serialNumber = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        }
        IOObjectRelease(service)
        
        return (modelIdentifier, serialNumber)
    }
    
    func bootDate() -> Date? {
        var mib = [CTL_KERN, KERN_BOOTTIME]
        var bootTime = timeval()
        var bootTimeSize = MemoryLayout<timeval>.size
        
        let result = sysctl(&mib, UInt32(mib.count), &bootTime, &bootTimeSize, nil, 0)
        if result == KERN_SUCCESS {
            return Date(timeIntervalSince1970: Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000.0)
        }
        
        error("error get boot time: \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")")
        return nil
    }
    
    private func getCPUInfo() -> (cpu_s?, Platform?) {
        var cpu = cpu_s()
        
        var sizeOfName = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &sizeOfName, nil, 0)
        var nameChars = [CChar](repeating: 0, count: sizeOfName)
        sysctlbyname("machdep.cpu.brand_string", &nameChars, &sizeOfName, nil, 0)
        var name = String(decoding: nameChars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if !name.isEmpty {
            name = name.replacingOccurrences(of: "(TM)", with: "")
            name = name.replacingOccurrences(of: "(R)", with: "")
            name = name.replacingOccurrences(of: "CPU", with: "")
            name = name.replacingOccurrences(of: "@", with: "")
            
            cpu.name = name.condenseWhitespace()
        }
        
        let platform = self.getPlatform(cpuName: cpu.name)
        
        var size = UInt32(MemoryLayout<host_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let hostInfo = host_basic_info_t.allocate(capacity: 1)
        defer {
            hostInfo.deallocate()
        }
        
        let result = hostInfo.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
            host_info(machHostPort, HOST_BASIC_INFO, $0, &size)
        }
        
        if result != KERN_SUCCESS {
            error("read cores number: \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")")
            return (cpu, platform)
        }
        
        let data = hostInfo.move()
        cpu.physicalCores = Int8(data.physical_cpu)
        cpu.logicalCores = Int8(data.logical_cpu)
        
        if let cores = self.getCPUCores(for: platform) {
            cpu.eCores = cores.0
            cpu.pCores = cores.1
            cpu.sCores = cores.2
            cpu.cores = cores.3
        }
        if let freq = self.getFrequencies(for: platform) {
            cpu.eCoreFrequencies = freq.0
            cpu.pCoreFrequencies = freq.1
            cpu.sCoreFrequencies = freq.2
        }
        
        return (cpu, platform)
    }
    
    func getCPUCores(for platform: Platform?) -> (Int32?, Int32?, Int32?, [core_s])? {
        var iterator: io_iterator_t = io_iterator_t()
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMPE"), &iterator)
        if result != kIOReturnSuccess {
            print("Error find AppleARMPE: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return nil
        }
        
        var service: io_registry_entry_t = 1
        var list: [core_s] = []
        var pCores: Int32? = nil
        var eCores: Int32? = nil
        var sCores: Int32? = nil
        let isM5GenOrNewer = platform?.isNewerThanOrEqual(.m5) ?? false
        
        while service != 0 {
            service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            
            var entry: io_iterator_t = io_iterator_t()
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &entry) != kIOReturnSuccess {
                IOObjectRelease(service)
                continue
            }
            var child: io_registry_entry_t = 1
            while child != 0 {
                child = IOIteratorNext(entry)
                guard child != 0 else {
                    continue
                }
                
                guard let name = getIOName(child),
                      let props = getIOProperties(child) else { continue }
                
                if name.matches("^cpu\\d") {
                    var type: coreType = .unknown
                    if let rawType = props.object(forKey: "cluster-type") as? Data,
                       let typ = String(data: rawType, encoding: .utf8)?.trimmed {
                        if isM5GenOrNewer {
                            switch typ {
                            case "E":
                                type = .efficiency
                            case "M":
                                type = .performance
                            case "P":
                                type = .super
                            default:
                                type = .unknown
                            }
                        } else {
                            switch typ {
                            case "E":
                                type = .efficiency
                            case "P":
                                type = .performance
                            default:
                                type = .unknown
                            }
                        }
                    }
                    
                    list.append(core_s(id: Int32(name.trimmed.dropFirst(3)) ?? -1, type: type))
                } else if name.trimmed == "cpus" {
                    if isM5GenOrNewer {
                        eCores = (props.object(forKey: "e-core-count") as? Data)?.withUnsafeBytes { pointer in
                            return pointer.load(as: Int32.self)
                        }
                        pCores = (props.object(forKey: "m-core-count") as? Data)?.withUnsafeBytes { pointer in
                            return pointer.load(as: Int32.self)
                        }
                        sCores = (props.object(forKey: "p-core-count") as? Data)?.withUnsafeBytes { pointer in
                            return pointer.load(as: Int32.self)
                        }
                    } else {
                        eCores = (props.object(forKey: "e-core-count") as? Data)?.withUnsafeBytes { pointer in
                            return pointer.load(as: Int32.self)
                        }
                        pCores = (props.object(forKey: "p-core-count") as? Data)?.withUnsafeBytes { pointer in
                            return pointer.load(as: Int32.self)
                        }
                    }
                }
                
                IOObjectRelease(child)
            }
            IOObjectRelease(entry)
            IOObjectRelease(service)
        }
        IOObjectRelease(iterator)
        
        if platform?.isNewerThanOrEqual(.m6) == true && !list.isEmpty && !list.contains(where: { $0.type == .unknown }) {
            eCores = Int32(list.filter{ $0.type == .efficiency }.count)
            pCores = Int32(list.filter{ $0.type == .performance }.count)
            sCores = Int32(list.filter{ $0.type == .super }.count)
        }
        
        list.sort { $0.id < $1.id }
        for i in list.indices {
            list[i].id = Int32(i)
        }
        
        return (eCores, pCores, sCores, list)
    }
    
    // The integrated GPU, from its IOKit accelerator.
    private func getGPUInfo() -> [gpu_s]? {
        guard let service = SystemKit.firstService("AGXAccelerator") else { return nil }
        defer { IOObjectRelease(service) }
        var gpu = gpu_s()
        gpu.id = "0"
        gpu.name = SystemKit.registryString(service, "model")
        gpu.vendor = "Apple"
        gpu.cores = SystemKit.registryValue(service, "gpu-core-count") as? Int
        return gpu.name == nil ? nil : [gpu]
    }
    
    private func getFrequencies(for platform: Platform?) -> ([Int32], [Int32], [Int32])? {
        var eFreq: [Int32] = []
        var pFreq: [Int32] = []
        var sFreq: [Int32] = []
        
        let isCpuStartFromM4 = platform?.isNewerThanOrEqual(.m4) ?? false
        let isM5GenOrNewer = platform?.isNewerThanOrEqual(.m5) ?? false
        let isM6GenOrNewer = platform?.isNewerThanOrEqual(.m6) ?? false
        let names = isM6GenOrNewer ? ["pmgr", "pmgr-child"] : ["pmgr"]
        
        for name in names {
            var iterator = io_iterator_t()
            let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching(name), &iterator)
            if result != kIOReturnSuccess {
                print("Error find \(name): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
                continue
            }
            defer { IOObjectRelease(iterator) }
            
            while case let child = IOIteratorNext(iterator), child != 0 {
                defer { IOObjectRelease(child) }
                guard let props = getIOProperties(child) else { continue }
                
                if let data = props.value(forKey: "voltage-states1-sram") as? Data {
                    eFreq = convertCFDataToArr(data as CFData, isCpuStartFromM4)
                }
                if isM5GenOrNewer {
                    if let data = props.value(forKey: "voltage-states22-sram") as? Data {
                        pFreq = convertCFDataToArr(data as CFData, isCpuStartFromM4)
                    }
                    if let data = props.value(forKey: "voltage-states5-sram") as? Data {
                        sFreq = convertCFDataToArr(data as CFData, isCpuStartFromM4)
                    }
                } else {
                    if let data = props.value(forKey: "voltage-states5-sram") as? Data {
                        pFreq = convertCFDataToArr(data as CFData, isCpuStartFromM4)
                    }
                }
            }
        }
        
        // Use the shared cluster table when M6 has no separate performance table.
        if isM6GenOrNewer && pFreq.isEmpty {
            pFreq = sFreq
        }
        
        return (eFreq, pFreq, sFreq)
    }
    
    // The startup volume.
    private func getDiskInfo() -> [disk_s]? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeUUIDStringKey, .volumeTypeNameKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return nil }
        var disk = disk_s()
        disk.id = values.volumeUUIDString
        disk.name = values.volumeName
        disk.size = values.volumeTotalCapacity.map { Int64($0) }
        disk.fileSystem = values.volumeTypeName
        return [disk]
    }
    
    // Unified memory: size from sysctl, type and maker from the device tree.
    public func getRamInfo() -> ram_s? {
        var size: UInt64 = 0
        var length = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &size, &length, nil, 0) == 0, size > 0 else { return nil }
        let chosen = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
        defer { if chosen != 0 { IOObjectRelease(chosen) } }
        let type = chosen != 0 ? SystemKit.registryString(chosen, "dram-type") : nil
        let vendor = chosen != 0 ? SystemKit.registryString(chosen, "dram-vendor") : nil
        let dimm = dimm_s(
            bank: nil,
            channel: nil,
            type: [type, vendor.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ").nilIfEmpty,
            size: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .memory),
            speed: nil
        )
        return ram_s(dimms: [dimm])
    }
    
    // MARK: - IORegistry
    
    static func firstService(_ className: String) -> io_service_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        return service == 0 ? nil : service
    }
    
    static func registryValue(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    
    // A string property, also when stored as NUL-padded bytes (as in the device tree).
    static func registryString(_ entry: io_registry_entry_t, _ key: String) -> String? {
        switch SystemKit.registryValue(entry, key) {
        case let value as String:
            return value.nilIfEmpty
        case let value as Data:
            return String(decoding: value.prefix(while: { $0 != 0 }), as: UTF8.self).trimmingCharacters(in: .whitespaces).nilIfEmpty
        default:
            return nil
        }
    }
    
    private func getIcon(type: deviceType, year: Int) -> NSImage {
        switch type {
        case .macMini:
            if year >= 2024 {
                return NSImage(named: NSImage.Name("macMini2024"))!
            }
            if year >= 2020 && year <= 2023 {
                return NSImage(named: NSImage.Name("macMini2020"))!
            }
            return NSImage(named: NSImage.Name("macMini"))!
        case .macStudio:
            return NSImage(named: NSImage.Name("macStudio"))!
        case .iMacPro:
            return NSImage(named: NSImage.Name("imacPro"))!
        case .macPro:
            switch year {
            case 2019:
                return NSImage(named: NSImage.Name("macPro2019"))!
            default:
                return NSImage(named: NSImage.Name("macPro"))!
            }
        case .iMac:
            return NSImage(named: NSImage.Name("imac"))!
        case .macbook:
            return NSImage(named: NSImage.Name("macbookAir"))!
        case .macbookNeo:
            return NSImage(named: NSImage.Name("macbookNeo"))!
        case .macbookAir:
            if year >= 2022 {
                return NSImage(named: NSImage.Name("macbookAir"))!
            }
            return NSImage(named: NSImage.Name("macbookAir4thGen"))!
        case .macbookPro:
            if year >= 2021 {
                return NSImage(named: NSImage.Name("macbookPro5thGen"))!
            }
            return NSImage(named: NSImage.Name("macbookPro"))!
        default:
            return NSImage(named: NSImage.Name("imacPro"))!
        }
    }
    
    // Used when the model identifier isn't in the built-in list: the marketing name from the
    // device tree, e.g. "MacBook Pro (16-inch, M5 Max)".
    private func getModel() -> model_s? {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return nil }
        defer { IOObjectRelease(product) }
        guard let name = SystemKit.registryString(product, "product-name") else { return nil }
        let family = name.components(separatedBy: " (").first ?? name
        let type = deviceType.all.first { $0.rawValue.lowercased() == family.lowercased().removingWhitespaces() } ?? .unknown
        let year = Calendar.current.component(.year, from: Date())
        return model_s(
            id: self.getModelID() ?? "",
            name: name,
            year: year,
            type: type,
            icon: self.getIcon(type: type, year: year)
        )
    }
    
    private func getPlatform(cpuName: String?) -> Platform? {
        if let name = cpuName?.lowercased() {
            if name.contains("m1") {
                if name.contains("pro") {
                    return .m1Pro
                } else if name.contains("max") {
                    return .m1Max
                } else if name.contains("ultra") {
                    return .m1Ultra
                } else {
                    return .m1
                }
            } else if name.contains("m2") {
                if name.contains("pro") {
                    return .m2Pro
                } else if name.contains("max") {
                    return .m2Max
                } else if name.contains("ultra") {
                    return .m2Ultra
                } else {
                    return .m2
                }
            } else if name.contains("m3") {
                if name.contains("pro") {
                    return .m3Pro
                } else if name.contains("max") {
                    return .m3Max
                } else if name.contains("ultra") {
                    return .m3Ultra
                } else {
                    return .m3
                }
            } else if name.contains("m4") {
                if name.contains("pro") {
                    return .m4Pro
                } else if name.contains("max") {
                    return .m4Max
                } else {
                    return .m4
                }
            } else if name.contains("m5") {
                if name.contains("pro") {
                    return .m5Pro
                } else if name.contains("max") {
                    return .m5Max
                } else if name.contains("ultra") {
                    return .m5Ultra
                } else {
                    return .m5
                }
            } else if name.contains("m6") {
                if name.contains("pro") {
                    return .m6Pro
                } else if name.contains("max") {
                    return .m6Max
                } else {
                    return .m6
                }
            } else if name.contains("a18 pro") {
                return .a18Pro
            }
        }
        return nil
    }
    
    @MainActor private func getDisplayInfo() -> [display_s]? {
        var displays: [display_s] = []
        
        for screen in NSScreen.screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey(rawValue: "NSScreenNumber")] as? CGDirectDisplayID else {
                continue
            }
            
            let mmSize = CGDisplayScreenSize(displayID)
            let widthInches = mmSize.width / 25.4
            let heightInches = mmSize.height / 25.4
            let diagonal = sqrt(widthInches * widthInches + heightInches * heightInches)
            
            var display = display_s(
                id: String(displayID),
                size: diagonal.rounded(),
                isBuiltIn: CGDisplayIsBuiltin(displayID) != 0,
                isMain: CGDisplayIsMain(displayID) != 0,
                vendor: String(CGDisplayVendorNumber(displayID)),
                model: String(CGDisplayModelNumber(displayID)),
                serialNumber: String(CGDisplaySerialNumber(displayID))
            )
            
            if let mode = CGDisplayCopyDisplayMode(displayID) {
                let pw = mode.pixelWidth
                let ph = mode.pixelHeight
                let width = pw > 0 ? pw : CGDisplayPixelsWide(displayID)
                let height = ph > 0 ? ph : CGDisplayPixelsHigh(displayID)
                display.resolution = CGSize(width: width, height: height)
                let hz = mode.refreshRate
                display.refreshRate = hz > 0 ? hz : nil
            } else {
                let width = CGDisplayPixelsWide(displayID)
                let height = CGDisplayPixelsHigh(displayID)
                if width > 0 && height > 0 {
                    display.resolution = CGSize(width: width, height: height)
                }
            }
            
            display.name = screen.localizedName
            
            if display.name == nil {
                if display.isMain == true {
                    display.name = display.isBuiltIn == true ? "Built-in Display" : "External Display (Main)"
                } else {
                    display.name = display.isBuiltIn == true ? "Built-in Display" : "External Display"
                }
            }
            
            displays.append(display)
        }
        
        return displays.isEmpty ? nil : displays
    }
}

nonisolated let deviceDict: [String: model_s] = [
    // Mac Mini
    "Macmini1,1": model_s(name: "Mac mini", year: 2006, type: .macMini),
    "Macmini2,1": model_s(name: "Mac mini", year: 2007, type: .macMini),
    "Macmini3,1": model_s(name: "Mac mini", year: 2009, type: .macMini),
    "Macmini4,1": model_s(name: "Mac mini", year: 2010, type: .macMini),
    "Macmini5,1": model_s(name: "Mac mini", year: 2011, type: .macMini),
    "Macmini5,2": model_s(name: "Mac mini", year: 2011, type: .macMini),
    "Macmini5,3": model_s(name: "Mac mini", year: 2011, type: .macMini),
    "Macmini6,1": model_s(name: "Mac mini", year: 2012, type: .macMini),
    "Macmini6,2": model_s(name: "Mac mini", year: 2012, type: .macMini),
    "Macmini7,1": model_s(name: "Mac mini", year: 2014, type: .macMini),
    "Macmini8,1": model_s(name: "Mac mini", year: 2018, type: .macMini),
    "Macmini9,1": model_s(name: "Mac mini (M1)", year: 2020, type: .macMini),
    "Mac14,3": model_s(name: "Mac mini (M2)", year: 2023, type: .macMini),
    "Mac14,12": model_s(name: "Mac mini (M2 Pro)", year: 2023, type: .macMini),
    "Mac16,10": model_s(name: "Mac mini (M4)", year: 2024, type: .macMini),
    "Mac16,11": model_s(name: "Mac mini (M4 Pro)", year: 2024, type: .macMini),
    "Mac17,16": model_s(name: "Mac mini (M5 Pro)", year: 2026, type: .macMini),
    "Mac18,5": model_s(name: "Mac mini (M6)", year: 2026, type: .macMini),
    
    // Mac Studio
    "Mac13,1": model_s(name: "Mac Studio (M1 Max)", year: 2022, type: .macStudio),
    "Mac13,2": model_s(name: "Mac Studio (M1 Ultra)", year: 2022, type: .macStudio),
    "Mac14,13": model_s(name: "Mac Studio (M2 Max)", year: 2023, type: .macStudio),
    "Mac14,14": model_s(name: "Mac Studio (M2 Ultra)", year: 2023, type: .macStudio),
    "Mac15,14": model_s(name: "Mac Studio (M3 Ultra)", year: 2025, type: .macStudio),
    "Mac16,9": model_s(name: "Mac Studio (M4 Max)", year: 2025, type: .macStudio),
    "Mac17,14": model_s(name: "Mac Studio (M5 Max)", year: 2026, type: .macStudio),
    "Mac17,15": model_s(name: "Mac Studio (M5 Ultra)", year: 2026, type: .macStudio),
    
    // Mac Pro
    "MacPro1,1": model_s(name: "Mac Pro", year: 2006, type: .macPro),
    "MacPro2,1": model_s(name: "Mac Pro", year: 2007, type: .macPro),
    "MacPro3,1": model_s(name: "Mac Pro", year: 2008, type: .macPro),
    "MacPro4,1": model_s(name: "Mac Pro", year: 2009, type: .macPro),
    "MacPro5,1": model_s(name: "Mac Pro", year: 2010, type: .macPro),
    "MacPro6,1": model_s(name: "Mac Pro", year: 2016, type: .macPro),
    "MacPro7,1": model_s(name: "Mac Pro", year: 2019, type: .macPro),
    "Mac14,8": model_s(name: "Mac Pro (M2 Ultra)", year: 2023, type: .macPro),
    
    // iMac
    "iMac10,1": model_s(name: "iMac 21.5-Inch", year: 2009, type: .iMac),
    "iMac11,2": model_s(name: "iMac 21.5-Inch", year: 2010, type: .iMac),
    "iMac11,3": model_s(name: "iMac 27-Inch", year: 2010, type: .iMac),
    "iMac12,1": model_s(name: "iMac 21.5-Inch", year: 2011, type: .iMac),
    "iMac12,2": model_s(name: "iMac 27-Inch", year: 2011, type: .iMac),
    "iMac13,1": model_s(name: "iMac 21.5-Inch", year: 2012, type: .iMac),
    "iMac13,2": model_s(name: "iMac 27-Inch", year: 2012, type: .iMac),
    "iMac14,1": model_s(name: "iMac 21.5-Inch", year: 2013, type: .iMac),
    "iMac14,2": model_s(name: "iMac 27-Inch", year: 2013, type: .iMac),
    "iMac14,3": model_s(name: "iMac 21.5-Inch", year: 2013, type: .iMac),
    "iMac14,4": model_s(name: "iMac 21.5-Inch", year: 2014, type: .iMac),
    "iMac15,1": model_s(name: "iMac 27-Inch", year: 2014, type: .iMac),
    "iMac16,1": model_s(name: "iMac 21.5-Inch", year: 2015, type: .iMac),
    "iMac16,2": model_s(name: "iMac 21.5-Inch", year: 2015, type: .iMac),
    "iMac17,1": model_s(name: "iMac 27-Inch", year: 2015, type: .iMac),
    "iMac18,1": model_s(name: "iMac 21.5-Inch", year: 2017, type: .iMac),
    "iMac18,2": model_s(name: "iMac 21.5-Inch", year: 2017, type: .iMac),
    "iMac18,3": model_s(name: "iMac 27-Inch", year: 2017, type: .iMac),
    "iMac19,1": model_s(name: "iMac 27-Inch", year: 2019, type: .iMac),
    "iMac19,2": model_s(name: "iMac 21.5-Inch", year: 2019, type: .iMac),
    "iMac20,1": model_s(name: "iMac 27-Inch", year: 2020, type: .iMac),
    "iMac20,2": model_s(name: "iMac 27-Inch", year: 2020, type: .iMac),
    "iMac21,1": model_s(name: "iMac 24-Inch (M1)", year: 2021, type: .iMac),
    "iMac21,2": model_s(name: "iMac 24-Inch (M1)", year: 2021, type: .iMac),
    "Mac15,4": model_s(name: "iMac 24-Inch (M3, 8 CPU/8 GPU)", year: 2023, type: .iMac),
    "Mac15,5": model_s(name: "iMac 24-Inch (M3, 8 CPU/10 GPU)", year: 2023, type: .iMac),
    "Mac16,2": model_s(name: "iMac 24-Inch (M4, 8 CPU/8 GPU)", year: 2024, type: .iMac),
    "Mac16,3": model_s(name: "iMac 24-Inch (M4, 10 CPU/10 GPU)", year: 2024, type: .iMac),
    "Mac18,2": model_s(name: "iMac 24-Inch (M6)", year: 2026, type: .iMac),
    
    // iMac Pro
    "iMacPro1,1": model_s(name: "iMac Pro", year: 2017, type: .iMacPro),
    
    // MacBook
    "MacBook8,1": model_s(name: "MacBook", year: 2015, type: .macbook),
    "MacBook9,1": model_s(name: "MacBook", year: 2016, type: .macbook),
    "MacBook10,1": model_s(name: "MacBook", year: 2017, type: .macbook),
    
    // MacBook Neo
    "Mac17,5": model_s(name: "MacBook Neo", year: 2026, type: .macbookNeo),
    
    // MacBook Air
    "MacBookAir1,1": model_s(name: "MacBook Air 13\"", year: 2008, type: .macbookAir),
    "MacBookAir2,1": model_s(name: "MacBook Air 13\"", year: 2009, type: .macbookAir),
    "MacBookAir3,1": model_s(name: "MacBook Air 11\"", year: 2010, type: .macbookAir),
    "MacBookAir3,2": model_s(name: "MacBook Air 13\"", year: 2010, type: .macbookAir),
    "MacBookAir4,1": model_s(name: "MacBook Air 11\"", year: 2011, type: .macbookAir),
    "MacBookAir4,2": model_s(name: "MacBook Air 13\"", year: 2011, type: .macbookAir),
    "MacBookAir5,1": model_s(name: "MacBook Air 11\"", year: 2012, type: .macbookAir),
    "MacBookAir5,2": model_s(name: "MacBook Air 13\"", year: 2012, type: .macbookAir),
    "MacBookAir6,1": model_s(name: "MacBook Air 11\"", year: 2014, type: .macbookAir),
    "MacBookAir6,2": model_s(name: "MacBook Air 13\"", year: 2014, type: .macbookAir),
    "MacBookAir7,1": model_s(name: "MacBook Air 11\"", year: 2015, type: .macbookAir),
    "MacBookAir7,2": model_s(name: "MacBook Air 13\"", year: 2015, type: .macbookAir),
    "MacBookAir8,1": model_s(name: "MacBook Air 13\"", year: 2018, type: .macbookAir),
    "MacBookAir8,2": model_s(name: "MacBook Air 13\"", year: 2019, type: .macbookAir),
    "MacBookAir9,1": model_s(name: "MacBook Air 13\"", year: 2020, type: .macbookAir),
    "MacBookAir10,1": model_s(name: "MacBook Air 13\" (M1)", year: 2020, type: .macbookAir),
    "Mac14,2": model_s(name: "MacBook Air 13\" (M2)", year: 2022, type: .macbookAir),
    "Mac14,15": model_s(name: "MacBook Air 15\" (M2)", year: 2023, type: .macbookAir),
    "Mac15,12": model_s(name: "MacBook Air 13\" (M3)", year: 2024, type: .macbookAir),
    "Mac15,13": model_s(name: "MacBook Air 15\" (M3)", year: 2024, type: .macbookAir),
    "Mac16,12": model_s(name: "MacBook Air 13\" (M4)", year: 2025, type: .macbookAir),
    "Mac16,13": model_s(name: "MacBook Air 15\" (M4)", year: 2025, type: .macbookAir),
    "Mac17,3": model_s(name: "MacBook Air 13\" (M5)", year: 2026, type: .macbookAir),
    "Mac17,4": model_s(name: "MacBook Air 15\" (M5)", year: 2026, type: .macbookAir),
    
    // MacBook Pro
    "MacBookPro1,1": model_s(name: "MacBook Pro 15\"", year: 2006, type: .macbookPro),
    "MacBookPro1,2": model_s(name: "MacBook Pro 17\"", year: 2006, type: .macbookPro),
    "MacBookPro2,1": model_s(name: "MacBook Pro 17\"", year: 2006, type: .macbookPro),
    "MacBookPro2,2": model_s(name: "MacBook Pro 15\"", year: 2006, type: .macbookPro),
    "MacBookPro3,1": model_s(name: "MacBook Pro", year: 2007, type: .macbookPro),
    "MacBookPro4,1": model_s(name: "MacBook Pro", year: 2008, type: .macbookPro),
    "MacBookPro5,1": model_s(name: "MacBook Pro 15\"", year: 2008, type: .macbookPro),
    "MacBookPro5,2": model_s(name: "MacBook Pro 17\"", year: 2009, type: .macbookPro),
    "MacBookPro5,3": model_s(name: "MacBook Pro 15\"", year: 2009, type: .macbookPro),
    "MacBookPro5,4": model_s(name: "MacBook Pro 15\"", year: 2009, type: .macbookPro),
    "MacBookPro5,5": model_s(name: "MacBook Pro 13\"", year: 2009, type: .macbookPro),
    "MacBookPro6,1": model_s(name: "MacBook Pro 17\"", year: 2010, type: .macbookPro),
    "MacBookPro6,2": model_s(name: "MacBook Pro 15\"", year: 2010, type: .macbookPro),
    "MacBookPro7,1": model_s(name: "MacBook Pro 13\"", year: 2010, type: .macbookPro),
    "MacBookPro8,1": model_s(name: "MacBook Pro 13\"", year: 2011, type: .macbookPro),
    "MacBookPro8,2": model_s(name: "MacBook Pro 15\"", year: 2011, type: .macbookPro),
    "MacBookPro8,3": model_s(name: "MacBook Pro 17\"", year: 2011, type: .macbookPro),
    "MacBookPro9,1": model_s(name: "MacBook Pro 15\"", year: 2012, type: .macbookPro),
    "MacBookPro9,2": model_s(name: "MacBook Pro 13\"", year: 2012, type: .macbookPro),
    "MacBookPro10,1": model_s(name: "MacBook Pro 15\"", year: 2012, type: .macbookPro),
    "MacBookPro10,2": model_s(name: "MacBook Pro 13\"", year: 2012, type: .macbookPro),
    "MacBookPro11,1": model_s(name: "MacBook Pro 13\"", year: 2014, type: .macbookPro),
    "MacBookPro11,2": model_s(name: "MacBook Pro 15\"", year: 2014, type: .macbookPro),
    "MacBookPro11,3": model_s(name: "MacBook Pro 15\"", year: 2014, type: .macbookPro),
    "MacBookPro11,4": model_s(name: "MacBook Pro 15\"", year: 2015, type: .macbookPro),
    "MacBookPro11,5": model_s(name: "MacBook Pro 15\"", year: 2015, type: .macbookPro),
    "MacBookPro12,1": model_s(name: "MacBook Pro 13\"", year: 2015, type: .macbookPro),
    "MacBookPro13,1": model_s(name: "MacBook Pro 13\"", year: 2016, type: .macbookPro),
    "MacBookPro13,2": model_s(name: "MacBook Pro 13\"", year: 2016, type: .macbookPro),
    "MacBookPro13,3": model_s(name: "MacBook Pro 15\"", year: 2016, type: .macbookPro),
    "MacBookPro14,1": model_s(name: "MacBook Pro 13\"", year: 2017, type: .macbookPro),
    "MacBookPro14,2": model_s(name: "MacBook Pro 13\"", year: 2017, type: .macbookPro),
    "MacBookPro14,3": model_s(name: "MacBook Pro 15\"", year: 2017, type: .macbookPro),
    "MacBookPro15,1": model_s(name: "MacBook Pro 15\"", year: 2018, type: .macbookPro),
    "MacBookPro15,2": model_s(name: "MacBook Pro 13\"", year: 2019, type: .macbookPro),
    "MacBookPro15,3": model_s(name: "MacBook Pro 15\"", year: 2019, type: .macbookPro),
    "MacBookPro15,4": model_s(name: "MacBook Pro 13\"", year: 2019, type: .macbookPro),
    "MacBookPro16,1": model_s(name: "MacBook Pro 16\"", year: 2019, type: .macbookPro),
    "MacBookPro16,2": model_s(name: "MacBook Pro 13\"", year: 2019, type: .macbookPro),
    "MacBookPro16,3": model_s(name: "MacBook Pro 13\"", year: 2020, type: .macbookPro),
    "MacBookPro16,4": model_s(name: "MacBook Pro 16\"", year: 2019, type: .macbookPro),
    "MacBookPro17,1": model_s(name: "MacBook Pro 13\" (M1)", year: 2020, type: .macbookPro),
    "MacBookPro18,1": model_s(name: "MacBook Pro 16\" (M1 Pro)", year: 2021, type: .macbookPro),
    "MacBookPro18,2": model_s(name: "MacBook Pro 16\" (M1 Max)", year: 2021, type: .macbookPro),
    "MacBookPro18,3": model_s(name: "MacBook Pro 14\" (M1 Pro)", year: 2021, type: .macbookPro),
    "MacBookPro18,4": model_s(name: "MacBook Pro 14\" (M1 Max)", year: 2021, type: .macbookPro),
    "Mac14,7": model_s(name: "MacBook Pro 13\" (M2)", year: 2022, type: .macbookPro),
    "Mac14,5": model_s(name: "MacBook Pro 14\" (M2 Max)", year: 2023, type: .macbookPro),
    "Mac14,6": model_s(name: "MacBook Pro 16\" (M2 Max)", year: 2023, type: .macbookPro),
    "Mac14,9": model_s(name: "MacBook Pro 14\" (M2 Pro)", year: 2023, type: .macbookPro),
    "Mac14,10": model_s(name: "MacBook Pro 16\" (M2 Pro)", year: 2023, type: .macbookPro),
    "Mac15,3": model_s(name: "MacBook Pro 14\" (M3)", year: 2023, type: .macbookPro),
    "Mac15,6": model_s(name: "MacBook Pro 14\" (M3 Pro)", year: 2023, type: .macbookPro),
    "Mac15,7": model_s(name: "MacBook Pro 16\" (M3 Pro)", year: 2023, type: .macbookPro),
    "Mac15,8": model_s(name: "MacBook Pro 14\" (M3 Max)", year: 2023, type: .macbookPro),
    "Mac15,9": model_s(name: "MacBook Pro 16\" (M3 Max)", year: 2023, type: .macbookPro),
    "Mac15,10": model_s(name: "MacBook Pro 14\" (M3 Max)", year: 2023, type: .macbookPro),
    "Mac15,11": model_s(name: "MacBook Pro 16\" (M3 Max)", year: 2023, type: .macbookPro),
    "Mac16,1": model_s(name: "MacBook Pro 14\" (M4)", year: 2024, type: .macbookPro),
    "Mac16,5": model_s(name: "MacBook Pro 16\" (M4 Max)", year: 2024, type: .macbookPro),
    "Mac16,6": model_s(name: "MacBook Pro 14\" (M4 Max)", year: 2024, type: .macbookPro),
    "Mac16,7": model_s(name: "MacBook Pro 16\" (M4 Pro)", year: 2024, type: .macbookPro),
    "Mac16,8": model_s(name: "MacBook Pro 14\" (M4 Pro)", year: 2024, type: .macbookPro),
    "Mac17,2": model_s(name: "MacBook Pro 14\" (M5)", year: 2025, type: .macbookPro),
    "Mac17,6": model_s(name: "MacBook Pro 16\" (M5 Max)", year: 2026, type: .macbookPro),
    "Mac17,7": model_s(name: "MacBook Pro 14\" (M5 Max)", year: 2026, type: .macbookPro),
    "Mac17,8": model_s(name: "MacBook Pro 16\" (M5 Pro)", year: 2026, type: .macbookPro),
    "Mac17,9": model_s(name: "MacBook Pro 14\" (M5 Pro)", year: 2026, type: .macbookPro),
    "Mac17,10": model_s(name: "MacBook Pro 16\" PROLED XDR (M5 Max)", year: 2026, type: .macbookPro),
    "Mac17,11": model_s(name: "MacBook Pro 14\" PROLED XDR (M5 Max)", year: 2026, type: .macbookPro),
    "Mac17,12": model_s(name: "MacBook Pro 16\" PROLED XDR (M5 Pro)", year: 2026, type: .macbookPro),
    "Mac17,13": model_s(name: "MacBook Pro 14\" PROLED XDR (M5 Pro)", year: 2026, type: .macbookPro),
    "Mac18,1": model_s(name: "MacBook Pro 14\" (M6)", year: 2026, type: .macbookPro)
]

nonisolated let osDict: [String: String] = [
    "10.13": "High Sierra",
    "10.14": "Mojave",
    "10.15": "Catalina",
    "11": "Big Sur",
    "12": "Monterey",
    "13": "Ventura",
    "14": "Sonoma",
    "15": "Sequoia",
    "26": "Tahoe",
    "27": "Golden Gate"
]

nonisolated private extension String {
    var nilIfEmpty: String? { self.isEmpty ? nil : self }
}
