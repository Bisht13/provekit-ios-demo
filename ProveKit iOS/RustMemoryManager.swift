import Foundation
import os.log

final class RustMemoryManager: @unchecked Sendable {
    static let shared = RustMemoryManager()
    
    private let logger = Logger(subsystem: "ProveKit", category: "RustMemory")
    private let lock = NSLock()
    
    private var memoryLimit: UInt64 = 512 * 1024 * 1024
    private var currentRamUsage: UInt64 = 0
    private var peakRamUsage: UInt64 = 0
    
    private let minSwapSize = 1024 * 1024
    private var swapPool: SwapPool?
    private let swapPoolSize = 2 * 1024 * 1024 * 1024
    
    private init() {}
    
    deinit {
        cleanup()
    }
    
    func setLimit(bytes: UInt64) {
        lock.lock()
        memoryLimit = bytes
        lock.unlock()
        logger.info("Memory limit set to \(bytes / 1024 / 1024) MB")
    }
    
    private func ensureSwapPool() {
        if swapPool == nil {
            swapPool = SwapPool(size: swapPoolSize, logger: logger)
        }
    }
    
    func alloc(size: Int, align: Int) -> UnsafeMutableRawPointer? {
        guard size > 0 else { return nil }
        
        lock.lock()
        let wouldExceed = currentRamUsage + UInt64(size) > memoryLimit
        
        if wouldExceed && size >= minSwapSize {
            ensureSwapPool()
            if let ptr = swapPool?.alloc(size: size, align: align) {
                lock.unlock()
                return ptr
            }
        }
        
        currentRamUsage += UInt64(size)
        peakRamUsage = max(peakRamUsage, currentRamUsage)
        lock.unlock()
        
        return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: align)
    }
    
    func dealloc(ptr: UnsafeMutableRawPointer?, size: Int, align: Int) {
        guard let ptr = ptr, size > 0 else { return }
        
        lock.lock()
        if let pool = swapPool, pool.owns(ptr: ptr) {
            pool.dealloc(ptr: ptr, size: size)
            lock.unlock()
            return
        }
        
        currentRamUsage = currentRamUsage > UInt64(size) ? currentRamUsage - UInt64(size) : 0
        lock.unlock()
        
        ptr.deallocate()
    }
    
    func getStats() -> (ram: UInt64, swap: UInt64, peak: UInt64, limit: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        let swapUsed = swapPool?.usedBytes ?? 0
        return (currentRamUsage, UInt64(swapUsed), peakRamUsage, memoryLimit)
    }
    
    func cleanup() {
        lock.lock()
        swapPool = nil
        lock.unlock()
    }
}

private final class SwapPool {
    private let logger: Logger
    private let basePtr: UnsafeMutableRawPointer
    private let totalSize: Int
    private let fileDescriptor: Int32
    private let fileURL: URL
    
    private var freeList: [FreeBlock] = []
    private var allocationSizes: [UnsafeMutableRawPointer: Int] = [:]
    private let lock = NSLock()
    
    private struct FreeBlock {
        let offset: Int
        let size: Int
    }
    
    var usedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return allocationSizes.values.reduce(0, +)
    }
    
    init?(size: Int, logger: Logger) {
        self.logger = logger
        self.totalSize = size
        
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("provekit_swap_\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        
        fileURL = tempDir.appendingPathComponent("pool.swap")
        
        fileDescriptor = open(fileURL.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fileDescriptor >= 0 else {
            logger.error("Failed to create swap pool file")
            return nil
        }
        
        guard ftruncate(fileDescriptor, off_t(size)) == 0 else {
            close(fileDescriptor)
            try? FileManager.default.removeItem(at: fileURL)
            logger.error("Failed to resize swap pool file")
            return nil
        }
        
        guard let ptr = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fileDescriptor, 0),
              ptr != MAP_FAILED else {
            close(fileDescriptor)
            try? FileManager.default.removeItem(at: fileURL)
            logger.error("Failed to mmap swap pool")
            return nil
        }
        
        basePtr = ptr
        freeList = [FreeBlock(offset: 0, size: size)]
        
        logger.info("Created swap pool: \(size / 1024 / 1024) MB")
    }
    
    deinit {
        munmap(basePtr, totalSize)
        close(fileDescriptor)
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }
    
    func alloc(size: Int, align: Int) -> UnsafeMutableRawPointer? {
        let alignedSize = (size + align - 1) & ~(align - 1)
        
        lock.lock()
        defer { lock.unlock() }
        
        coalesceFreeList()
        
        var bestIdx = -1
        var bestSize = Int.max
        var bestAlignedOffset = 0
        var bestPadding = 0
        
        for i in 0..<freeList.count {
            let block = freeList[i]
            let alignedOffset = (block.offset + align - 1) & ~(align - 1)
            let padding = alignedOffset - block.offset
            let needed = padding + alignedSize
            
            if block.size >= needed && block.size < bestSize {
                bestIdx = i
                bestSize = block.size
                bestAlignedOffset = alignedOffset
                bestPadding = padding
            }
        }
        
        if bestIdx >= 0 {
            let block = freeList[bestIdx]
            freeList.remove(at: bestIdx)
            
            if bestPadding > 0 {
                freeList.append(FreeBlock(offset: block.offset, size: bestPadding))
            }
            
            let remainder = block.size - bestPadding - alignedSize
            if remainder > 0 {
                freeList.append(FreeBlock(offset: bestAlignedOffset + alignedSize, size: remainder))
            }
            
            let ptr = basePtr.advanced(by: bestAlignedOffset)
            allocationSizes[ptr] = alignedSize
            
            return ptr
        }
        
        let totalFree = freeList.reduce(0) { $0 + $1.size }
        let largestBlock = freeList.map { $0.size }.max() ?? 0
        let fragmentCount = freeList.count
        logger.warning("Swap pool exhausted: need \(alignedSize/1024/1024)MB, largest free block \(largestBlock/1024/1024)MB, total free \(totalFree/1024/1024)MB, fragments: \(fragmentCount)")
        return nil
    }
    
    func dealloc(ptr: UnsafeMutableRawPointer, size: Int) {
        lock.lock()
        defer { lock.unlock() }
        
        guard let allocSize = allocationSizes.removeValue(forKey: ptr) else { return }
        
        let offset = basePtr.distance(to: ptr)
        freeList.append(FreeBlock(offset: offset, size: allocSize))
        
        coalesceFreeList()
    }
    
    func owns(ptr: UnsafeMutableRawPointer) -> Bool {
        let offset = basePtr.distance(to: ptr)
        return offset >= 0 && offset < totalSize
    }
    
    private func coalesceFreeList() {
        guard freeList.count > 1 else { return }
        
        freeList.sort { $0.offset < $1.offset }
        
        var merged: [FreeBlock] = []
        var current = freeList[0]
        
        for i in 1..<freeList.count {
            let next = freeList[i]
            if current.offset + current.size == next.offset {
                current = FreeBlock(offset: current.offset, size: current.size + next.size)
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        
        freeList = merged
    }
}
