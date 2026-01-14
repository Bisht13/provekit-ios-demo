import Foundation
import ProvekitFFI
import os.log

// MARK: - Memory Configuration

public struct MemoryConfig: Sendable {
    public let peakMemoryLimit: UInt64
    public let swapThreshold: Double
    public let chunkSize: UInt64
    public let aggressiveCleanup: Bool
    public let useMemoryMappedFiles: Bool
    public let swapDirectory: URL?
    public let monitoringInterval: UInt64
    
    public static let `default` = MemoryConfig(
        peakMemoryLimit: 300 * 1024 * 1024,
        swapThreshold: 0.7,
        chunkSize: 16 * 1024 * 1024,
        aggressiveCleanup: true,
        useMemoryMappedFiles: true,
        swapDirectory: nil,
        monitoringInterval: 250
    )
    
    public init(
        peakMemoryLimit: UInt64 = 300 * 1024 * 1024,
        swapThreshold: Double = 0.7,
        chunkSize: UInt64 = 16 * 1024 * 1024,
        aggressiveCleanup: Bool = true,
        useMemoryMappedFiles: Bool = true,
        swapDirectory: URL? = nil,
        monitoringInterval: UInt64 = 250
    ) {
        self.peakMemoryLimit = peakMemoryLimit
        self.swapThreshold = max(0.1, min(0.95, swapThreshold))
        self.chunkSize = max(1024 * 1024, chunkSize)
        self.aggressiveCleanup = aggressiveCleanup
        self.useMemoryMappedFiles = useMemoryMappedFiles
        self.swapDirectory = swapDirectory
        self.monitoringInterval = max(50, monitoringInterval)
    }
    
    public static func withLimit(megabytes: UInt64) -> MemoryConfig {
        MemoryConfig(peakMemoryLimit: megabytes * 1024 * 1024)
    }
}

// MARK: - Memory Statistics

public struct MemoryStats: Sendable {
    public let physicalMemoryUsed: UInt64
    public let swapMemoryUsed: UInt64
    public let totalPhysicalMemory: UInt64
    public let availableMemory: UInt64
    public let peakUsage: UInt64
    public let isSwapActive: Bool
    public let pressureLevel: Double
    
    public var formattedPhysicalUsed: String {
        ByteCountFormatter.string(fromByteCount: Int64(physicalMemoryUsed), countStyle: .memory)
    }
    
    public var formattedSwapUsed: String {
        ByteCountFormatter.string(fromByteCount: Int64(swapMemoryUsed), countStyle: .memory)
    }
    
    public var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: Int64(availableMemory), countStyle: .memory)
    }
}

// MARK: - Swap Memory Manager

final class SwapMemoryManager: @unchecked Sendable {
    private let config: MemoryConfig
    private let logger = Logger(subsystem: "ProveKit", category: "SwapMemory")
    private let swapDirectory: URL
    private var activeSwapFiles: [UUID: (url: URL, size: UInt64)] = [:]
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    private var _currentSwapUsage: UInt64 = 0
    
    var currentSwapUsage: UInt64 {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _currentSwapUsage
    }
    
    init(config: MemoryConfig) {
        self.config = config
        lock.initialize(to: os_unfair_lock())
        
        let baseDir = config.swapDirectory ?? FileManager.default.temporaryDirectory
        self.swapDirectory = baseDir.appendingPathComponent("provekit_swap_\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        
        try? FileManager.default.createDirectory(at: swapDirectory, withIntermediateDirectories: true)
    }
    
    deinit {
        cleanupAllSwapFiles()
        lock.deallocate()
    }
    
    @inline(__always)
    func writeToSwap(_ data: Data) throws -> SwapHandle {
        let id = UUID()
        let swapFile = swapDirectory.appendingPathComponent(id.uuidString)
        let size = UInt64(data.count)
        
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            let fd = open(swapFile.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { throw MemoryError.swapWriteFailed(POSIXError(.init(rawValue: errno) ?? .EIO)) }
            defer { close(fd) }
            
            var written: Int = 0
            let total = buffer.count
            while written < total {
                let result = write(fd, baseAddress.advanced(by: written), total - written)
                if result < 0 {
                    throw MemoryError.swapWriteFailed(POSIXError(.init(rawValue: errno) ?? .EIO))
                }
                written += result
            }
        }
        
        os_unfair_lock_lock(lock)
        activeSwapFiles[id] = (swapFile, size)
        _currentSwapUsage += size
        os_unfair_lock_unlock(lock)
        
        return SwapHandle(id: id, size: size, manager: self)
    }
    
    @inline(__always)
    func readFromSwap(_ handle: SwapHandle) throws -> Data {
        os_unfair_lock_lock(lock)
        let fileInfo = activeSwapFiles[handle.id]
        os_unfair_lock_unlock(lock)
        
        guard let (file, size) = fileInfo else {
            throw MemoryError.swapFileNotFound
        }
        
        if config.useMemoryMappedFiles {
            let fd = open(file.path, O_RDONLY)
            guard fd >= 0 else { throw MemoryError.swapReadFailed(POSIXError(.init(rawValue: errno) ?? .EIO)) }
            defer { close(fd) }
            
            guard let mapped = mmap(nil, Int(size), PROT_READ, MAP_PRIVATE, fd, 0),
                  mapped != MAP_FAILED else {
                throw MemoryError.swapReadFailed(POSIXError(.init(rawValue: errno) ?? .EIO))
            }
            
            let data = Data(bytes: mapped, count: Int(size))
            munmap(mapped, Int(size))
            return data
        } else {
            return try Data(contentsOf: file)
        }
    }
    
    func releaseSwap(_ handle: SwapHandle) {
        os_unfair_lock_lock(lock)
        guard let (swapFile, size) = activeSwapFiles.removeValue(forKey: handle.id) else {
            os_unfair_lock_unlock(lock)
            return
        }
        _currentSwapUsage = _currentSwapUsage > size ? _currentSwapUsage - size : 0
        os_unfair_lock_unlock(lock)
        
        unlink(swapFile.path)
    }
    
    func cleanupAllSwapFiles() {
        os_unfair_lock_lock(lock)
        let files = activeSwapFiles
        activeSwapFiles.removeAll(keepingCapacity: false)
        _currentSwapUsage = 0
        os_unfair_lock_unlock(lock)
        
        for (_, (url, _)) in files {
            unlink(url.path)
        }
        
        try? FileManager.default.removeItem(at: swapDirectory)
    }
}

public struct SwapHandle: Sendable {
    let id: UUID
    let size: UInt64
    fileprivate weak var manager: SwapMemoryManager?
    
    public func release() {
        manager?.releaseSwap(self)
    }
}

// MARK: - Memory Pressure Level

public enum MemoryPressureLevel: Sendable {
    case normal
    case warning
    case critical
}

// MARK: - Memory Monitor

final class MemoryMonitor: @unchecked Sendable {
    private let config: MemoryConfig
    private let logger = Logger(subsystem: "ProveKit", category: "MemoryMonitor")
    private var dispatchSource: DispatchSourceMemoryPressure?
    private var _peakMemoryUsage: UInt64 = 0
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    private var _cachedStats: (stats: MemoryStats, timestamp: UInt64)?
    private let cacheValidityNs: UInt64 = 50_000_000
    
    var onMemoryPressure: ((MemoryPressureLevel) -> Void)?
    
    init(config: MemoryConfig) {
        self.config = config
        lock.initialize(to: os_unfair_lock())
        setupMemoryPressureMonitoring()
    }
    
    deinit {
        dispatchSource?.cancel()
        lock.deallocate()
    }
    
    private func setupMemoryPressureMonitoring() {
        dispatchSource = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        
        dispatchSource?.setEventHandler { [weak self] in
            guard let self = self, let source = self.dispatchSource else { return }
            let event = source.data
            
            if event.contains(.critical) {
                self.onMemoryPressure?(.critical)
            } else if event.contains(.warning) {
                self.onMemoryPressure?(.warning)
            }
        }
        
        dispatchSource?.resume()
    }
    
    @inline(__always)
    func getMemoryStats(swapUsage: UInt64 = 0) -> MemoryStats {
        let now = mach_absolute_time()
        
        os_unfair_lock_lock(lock)
        if let cached = _cachedStats, now - cached.timestamp < cacheValidityNs && cached.stats.swapMemoryUsed == swapUsage {
            let stats = cached.stats
            os_unfair_lock_unlock(lock)
            return stats
        }
        os_unfair_lock_unlock(lock)
        
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        
        let physicalUsed = result == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
        
        os_unfair_lock_lock(lock)
        if physicalUsed > _peakMemoryUsage {
            _peakMemoryUsage = physicalUsed
        }
        let peak = _peakMemoryUsage
        os_unfair_lock_unlock(lock)
        
        let totalMemory = ProcessInfo.processInfo.physicalMemory
        let available = getAvailableMemoryFast()
        let pressureLevel = Double(physicalUsed) / Double(config.peakMemoryLimit)
        
        let stats = MemoryStats(
            physicalMemoryUsed: physicalUsed,
            swapMemoryUsed: swapUsage,
            totalPhysicalMemory: totalMemory,
            availableMemory: available,
            peakUsage: peak,
            isSwapActive: swapUsage > 0,
            pressureLevel: min(1.0, pressureLevel)
        )
        
        os_unfair_lock_lock(lock)
        _cachedStats = (stats, now)
        os_unfair_lock_unlock(lock)
        
        return stats
    }
    
    @inline(__always)
    private func getAvailableMemoryFast() -> UInt64 {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        
        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(vmStats.free_count) * UInt64(pageSize)
    }
    
    @inline(__always)
    func shouldUseSwap() -> Bool {
        let stats = getMemoryStats()
        return stats.pressureLevel >= config.swapThreshold
    }
    
    func resetPeakUsage() {
        os_unfair_lock_lock(lock)
        _peakMemoryUsage = 0
        _cachedStats = nil
        os_unfair_lock_unlock(lock)
    }
}

// MARK: - Chunked Buffer

public final class ChunkedBuffer: @unchecked Sendable {
    private let config: MemoryConfig
    private let swapManager: SwapMemoryManager
    private let memoryMonitor: MemoryMonitor
    
    private var chunks: ContiguousArray<ChunkStorage> = []
    private var _totalSize: UInt64 = 0
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    
    private enum ChunkStorage {
        case memory(Data)
        case swap(SwapHandle)
    }
    
    init(config: MemoryConfig, swapManager: SwapMemoryManager, memoryMonitor: MemoryMonitor) {
        self.config = config
        self.swapManager = swapManager
        self.memoryMonitor = memoryMonitor
        lock.initialize(to: os_unfair_lock())
    }
    
    deinit {
        clearInternal()
        lock.deallocate()
    }
    
    public func append(_ data: Data) throws {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        
        let chunkSize = Int(config.chunkSize)
        chunks.reserveCapacity(chunks.count + (data.count + chunkSize - 1) / chunkSize)
        
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            let chunk = data[offset..<end]
            
            if memoryMonitor.shouldUseSwap() {
                let handle = try swapManager.writeToSwap(Data(chunk))
                chunks.append(.swap(handle))
            } else {
                chunks.append(.memory(Data(chunk)))
            }
            
            _totalSize += UInt64(chunk.count)
            offset = end
        }
    }
    
    public func getData() throws -> Data {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        
        var result = Data()
        result.reserveCapacity(Int(_totalSize))
        
        for chunk in chunks {
            switch chunk {
            case .memory(let data):
                result.append(data)
            case .swap(let handle):
                result.append(try swapManager.readFromSwap(handle))
            }
        }
        
        return result
    }
    
    public func clear() {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        clearInternal()
    }
    
    private func clearInternal() {
        for chunk in chunks {
            if case .swap(let handle) = chunk {
                handle.release()
            }
        }
        chunks.removeAll(keepingCapacity: false)
        _totalSize = 0
    }
    
    public var size: UInt64 {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _totalSize
    }
}

// MARK: - Memory Error

public enum MemoryError: Error, LocalizedError, Sendable {
    case memoryLimitExceeded(limit: UInt64, attempted: UInt64)
    case swapFileNotFound
    case swapWriteFailed(Error)
    case swapReadFailed(Error)
    case allocationFailed
    
    public var errorDescription: String? {
        switch self {
        case .memoryLimitExceeded(let limit, let attempted):
            return "Memory limit exceeded: \(attempted / 1024 / 1024)MB > \(limit / 1024 / 1024)MB"
        case .swapFileNotFound:
            return "Swap file not found"
        case .swapWriteFailed(let error):
            return "Swap write failed: \(error)"
        case .swapReadFailed(let error):
            return "Swap read failed: \(error)"
        case .allocationFailed:
            return "Memory allocation failed"
        }
    }
}

// MARK: - Memory Managed Prover

public final class MemoryManagedProver: ObservableObject, @unchecked Sendable {
    private let config: MemoryConfig
    private let swapManager: SwapMemoryManager
    private let memoryMonitor: MemoryMonitor
    private let logger = Logger(subsystem: "ProveKit", category: "MemoryManagedProver")
    private let proveQueue: DispatchQueue
    
    @Published public private(set) var currentStats: MemoryStats?
    @Published public private(set) var isProving = false
    
    public var onMemoryPressure: ((MemoryPressureLevel) -> Void)?
    
    public init(config: MemoryConfig = .default) {
        self.config = config
        self.swapManager = SwapMemoryManager(config: config)
        self.memoryMonitor = MemoryMonitor(config: config)
        self.proveQueue = DispatchQueue(
            label: "provekit.prove",
            qos: .userInitiated,
            autoreleaseFrequency: .workItem
        )
        
        memoryMonitor.onMemoryPressure = { [weak self] level in
            self?.handleMemoryPressure(level)
        }
    }
    
    public func prove(proverPath: String, inputPath: String) async throws -> Data {
        await MainActor.run { isProving = true }
        memoryMonitor.resetPeakUsage()
        
        defer {
            Task { @MainActor in isProving = false }
            if config.aggressiveCleanup {
                performAggressiveCleanup()
            }
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            proveQueue.async { [self] in
                autoreleasepool {
                    do {
                        let monitorTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                        monitorTimer.schedule(deadline: .now(), repeating: .milliseconds(Int(config.monitoringInterval)))
                        monitorTimer.setEventHandler { [weak self] in
                            self?.checkMemoryDuringProving()
                        }
                        monitorTimer.resume()
                        
                        defer { monitorTimer.cancel() }
                        
                        let proof = try performProving(proverPath: proverPath, inputPath: inputPath)
                        
                        let finalProof: Data
                        if proof.count > Int(config.chunkSize) && memoryMonitor.shouldUseSwap() {
                            finalProof = try handleLargeProof(proof)
                        } else {
                            finalProof = proof
                        }
                        
                        continuation.resume(returning: finalProof)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
    
    @inline(__always)
    private func performProving(proverPath: String, inputPath: String) throws -> Data {
        var proofBuf = PKBuf(ptr: nil, len: 0)
        
        let result = pk_prove_to_json(
            proverPath.cString(using: .utf8),
            inputPath.cString(using: .utf8),
            &proofBuf
        )
        
        guard result == Int32(PK_SUCCESS.rawValue), let ptr = proofBuf.ptr else {
            throw ProveKitError.provingFailed(code: result)
        }
        
        let proofData = Data(bytesNoCopy: UnsafeMutableRawPointer(ptr), count: proofBuf.len, deallocator: .custom { ptr, _ in
            var buf = PKBuf(ptr: ptr.assumingMemoryBound(to: UInt8.self), len: 0)
            pk_free_buf(buf)
        })
        
        return proofData
    }
    
    private func handleLargeProof(_ proof: Data) throws -> Data {
        let buffer = ChunkedBuffer(config: config, swapManager: swapManager, memoryMonitor: memoryMonitor)
        try buffer.append(proof)
        return try buffer.getData()
    }
    
    private func checkMemoryDuringProving() {
        let stats = memoryMonitor.getMemoryStats(swapUsage: swapManager.currentSwapUsage)
        
        DispatchQueue.main.async { [weak self] in
            self?.currentStats = stats
        }
        
        if stats.physicalMemoryUsed > config.peakMemoryLimit && config.aggressiveCleanup {
            performAggressiveCleanup()
        }
    }
    
    private func handleMemoryPressure(_ level: MemoryPressureLevel) {
        onMemoryPressure?(level)
        
        if level == .critical {
            performAggressiveCleanup()
        }
    }
    
    @inline(__always)
    private func performAggressiveCleanup() {
        URLCache.shared.removeAllCachedResponses()
        autoreleasepool { }
    }
    
    public func getStats() -> MemoryStats {
        memoryMonitor.getMemoryStats(swapUsage: swapManager.currentSwapUsage)
    }
    
    public func cleanup() {
        swapManager.cleanupAllSwapFiles()
        memoryMonitor.resetPeakUsage()
    }
}

// MARK: - Convenience Initializers

extension MemoryManagedProver {
    public static func withMemoryLimit(megabytes: UInt64) -> MemoryManagedProver {
        MemoryManagedProver(config: .withLimit(megabytes: megabytes))
    }
    
    public static var lowMemory: MemoryManagedProver {
        MemoryManagedProver(config: MemoryConfig(
            peakMemoryLimit: 150 * 1024 * 1024,
            swapThreshold: 0.5,
            chunkSize: 8 * 1024 * 1024,
            aggressiveCleanup: true,
            useMemoryMappedFiles: true,
            monitoringInterval: 100
        ))
    }
    
    public static var highPerformance: MemoryManagedProver {
        MemoryManagedProver(config: MemoryConfig(
            peakMemoryLimit: 500 * 1024 * 1024,
            swapThreshold: 0.85,
            chunkSize: 32 * 1024 * 1024,
            aggressiveCleanup: false,
            useMemoryMappedFiles: true,
            monitoringInterval: 500
        ))
    }
}
