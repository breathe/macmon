import Foundation
import Security
import Darwin

// launchd stops the helper with SIGTERM; switch off any kernel trace on the way out.
signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
terminate.setEventHandler {
    FileIOTracer.shared.abort()
    exit(0)
}
terminate.resume()

let helper = Helper()
helper.run()

final class HelperConnectionState {
    private let lock = NSLock()
    private var connections = [NSXPCConnection]()
    private var hadConnection = false
    private var stopping = false
    
    func accept(_ connection: NSXPCConnection) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.stopping else { return false }
        self.connections.append(connection)
        self.hadConnection = true
        return true
    }
    
    func remove(_ connection: NSXPCConnection) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.connections.removeAll { $0 === connection }
    }
    
    func beginShutdownIfIdle() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        // A running trace finishes (and switches kernel tracing off) before the helper exits.
        guard self.hadConnection && self.connections.isEmpty && !FileIOTracer.shared.isActive && !Watcher.isActive else { return false }
        self.stopping = true
        return true
    }
}

class Helper: NSObject, NSXPCListenerDelegate, HelperProtocol {
    private let listener: NSXPCListener
    
    private let connectionState = HelperConnectionState()
    private var shouldQuitCheckInterval = 1.0
    
    private let network = NetworkStatisticsService()
    
    override init() {
        self.listener = NSXPCListener(machServiceName: "net.breatheoften.macstats.SMC.Helper")
        super.init()
        self.listener.delegate = self
        // Enforced by the system before shouldAcceptNewConnection runs: only the app itself, signed
        // by the helper's own team, may connect. The certificate check below stays as a second layer.
        if let team = Helper.ownTeamIdentifier() {
            self.listener.setConnectionCodeSigningRequirement(
                "identifier \"net.breatheoften.macstats\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            )
        } else {
            NSLog("helper is not signed with a team identifier; relying on the certificate check only")
        }
    }
    
    private static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
    
    public func run() {
        self.listener.resume()
        while !self.connectionState.beginShutdownIfIdle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: self.shouldQuitCheckInterval))
        }
        self.listener.invalidate()
    }
    
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        do {
            guard let token = CodesignCheck.auditToken(for: newConnection) else {
                NSLog("unable to read audit token, dropping")
                return false
            }
            let isValid = try CodesignCheck.codeSigningMatches(auditToken: token)
            if !isValid {
                NSLog("invalid connection, dropping")
                return false
            }
        } catch {
            NSLog("error checking code signing: \(error)")
            return false
        }
        
        newConnection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        newConnection.exportedObject = self
        let id = ObjectIdentifier(newConnection) // the connection may be gone by the time this runs
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            Watcher.connectionClosed(id)
            guard let connection = newConnection else { return }
            self?.connectionState.remove(connection)
        }
        
        guard self.connectionState.accept(newConnection) else { return false }
        newConnection.resume()
        
        return true
    }
    
}

extension Helper {
    func version(completion: (String) -> Void) {
        completion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
    }
    func processStats(completion: @escaping @Sendable (Data?) -> Void) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return completion(nil) }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return completion(nil) }
        
        var result: [ProcessStats] = []
        result.reserveCapacity(Int(count))
        for pid in pids.prefix(Int(count)) {
            var usage = rusage_info_v6()
            let rc = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard rc == 0 else { continue }
            // rusage times are mach absolute time units.
            let ticks = usage.ri_user_time &+ usage.ri_system_time
            let nanoseconds = ticks / UInt64(timebase.denom) * UInt64(timebase.numer)
            
            var name = [CChar](repeating: 0, count: 256)
            let length = proc_name(pid, &name, UInt32(name.count))
            let processName = pid == 0 ? "kernel_task" : (length > 0 ? String(decoding: name.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "\(pid)")
            result.append(ProcessStats(
                pid: pid, name: processName, cpuTime: nanoseconds, memory: usage.ri_phys_footprint,
                diskRead: usage.ri_diskio_bytesread, diskWritten: usage.ri_diskio_byteswritten, energy: usage.ri_energy_nj
            ))
        }
        completion(try? JSONEncoder().encode(result))
    }
    
    func networkStats(completion: @escaping @Sendable (Data?) -> Void) {
        guard let snapshot = self.network.snapshot() else { return completion(nil) }
        completion(try? JSONEncoder().encode(snapshot))
    }

    func traceFileIO(seconds: Double, completion: @escaping @Sendable (Data?) -> Void) {
        // Off the connection's queue: the trace takes seconds and other requests keep being served.
        DispatchQueue.global(qos: .utility).async {
            completion(try? JSONEncoder().encode(FileIOTracer.shared.trace(seconds: seconds)))
        }
    }

    func watch(root: Int32, under: [String], looks: Bool, output: FileHandle, completion: @escaping @Sendable (String?) -> Void) {
        guard let connection = NSXPCConnection.current() else { return completion("no connection") }
        let id = ObjectIdentifier(connection)
        DispatchQueue.global(qos: .utility).async {
            completion(Watcher.start(root: root, under: under, looks: looks, output: output, connection: id))
        }
    }

    func renewWatch(completion: @escaping @Sendable (Bool) -> Void) {
        guard let connection = NSXPCConnection.current() else { return completion(false) }
        completion(Watcher.renew(connection: ObjectIdentifier(connection)))
    }

    func stopWatching(completion: @escaping @Sendable (Bool) -> Void) {
        guard let connection = NSXPCConnection.current() else { return completion(false) }
        let id = ObjectIdentifier(connection)
        DispatchQueue.global(qos: .utility).async {
            completion(Watcher.stop(connection: id, reason: "lease"))
        }
    }
}

// https://github.com/duanefields/VirtualKVM/blob/master/VirtualKVM/CodesignCheck.swift
enum CodesignCheckError: Error {
    case message(String)
}

struct CodesignCheck {
    public static func auditToken(for connection: NSXPCConnection) -> audit_token_t? {
        let raw = connection.value(forKey: "auditToken")
        var token = audit_token_t()
        if let value = raw as? NSValue {
            withUnsafeMutableBytes(of: &token) { value.getValue($0.baseAddress!, size: $0.count) }
            return token
        }
        if let data = raw as? Data, data.count == MemoryLayout<audit_token_t>.size {
            _ = withUnsafeMutableBytes(of: &token) { data.copyBytes(to: $0) }
            return token
        }
        return nil
    }
    
    public static func codeSigningMatches(auditToken token: audit_token_t) throws -> Bool {
        let selfCerts = try self.codeSigningCertificatesForSelf()
        guard !selfCerts.isEmpty else { return false }
        let clientCerts = try self.codeSigningCertificates(forAuditToken: token)
        return selfCerts == clientCerts
    }
    
    private static func codeSigningCertificatesForSelf() throws -> [SecCertificate] {
        guard let secStaticCode = try secStaticCodeSelf() else { return [] }
        return try codeSigningCertificates(forStaticCode: secStaticCode)
    }
    
    private static func codeSigningCertificates(forAuditToken token: audit_token_t) throws -> [SecCertificate] {
        guard let secStaticCode = try secStaticCode(forAuditToken: token) else { return [] }
        return try codeSigningCertificates(forStaticCode: secStaticCode)
    }
    
    private static func executeSecFunction(_ secFunction: () -> (OSStatus) ) throws {
        let osStatus = secFunction()
        guard osStatus == errSecSuccess else {
            throw CodesignCheckError.message(String(describing: SecCopyErrorMessageString(osStatus, nil)))
        }
    }
    
    private static func secStaticCodeSelf() throws -> SecStaticCode? {
        var secCodeSelf: SecCode?
        try executeSecFunction { SecCodeCopySelf(SecCSFlags(rawValue: 0), &secCodeSelf) }
        guard let secCode = secCodeSelf else {
            throw CodesignCheckError.message("SecCode returned empty from SecCodeCopySelf")
        }
        return try secStaticCode(forSecCode: secCode)
    }
    
    private static func secStaticCode(forAuditToken token: audit_token_t) throws -> SecStaticCode? {
        let tokenData = withUnsafeBytes(of: token) { Data($0) } as CFData
        var secCodeToken: SecCode?
        try executeSecFunction { SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &secCodeToken) }
        guard let secCode = secCodeToken else {
            throw CodesignCheckError.message("SecCode returned empty from SecCodeCopyGuestWithAttributes")
        }
        return try secStaticCode(forSecCode: secCode)
    }
    
    private static func secStaticCode(forSecCode secCode: SecCode) throws -> SecStaticCode? {
        var secStaticCodeCopy: SecStaticCode?
        try executeSecFunction { SecCodeCopyStaticCode(secCode, [], &secStaticCodeCopy) }
        guard let secStaticCode = secStaticCodeCopy else {
            throw CodesignCheckError.message("SecStaticCode returned empty from SecCodeCopyStaticCode")
        }
        return secStaticCode
    }
    
    private static func isValid(secStaticCode: SecStaticCode) throws {
        try executeSecFunction { SecStaticCodeCheckValidity(secStaticCode, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckNestedCode), nil) }
    }
    
    private static func secCodeInfo(forStaticCode secStaticCode: SecStaticCode) throws -> [String: Any]? {
        try isValid(secStaticCode: secStaticCode)
        var secCodeInfoCFDict: CFDictionary?
        try executeSecFunction { SecCodeCopySigningInformation(secStaticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &secCodeInfoCFDict) }
        guard let secCodeInfo = secCodeInfoCFDict as? [String: Any] else {
            throw CodesignCheckError.message("CFDictionary returned empty from SecCodeCopySigningInformation")
        }
        return secCodeInfo
    }
    
    private static func codeSigningCertificates(forStaticCode secStaticCode: SecStaticCode) throws -> [SecCertificate] {
        guard
            let secCodeInfo = try secCodeInfo(forStaticCode: secStaticCode),
            let secCertificates = secCodeInfo[kSecCodeInfoCertificates as String] as? [SecCertificate] else { return [] }
        return secCertificates
    }
}
