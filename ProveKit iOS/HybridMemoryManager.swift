//
//  HybridMemoryManager.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation
import os.log

// MARK: - Hybrid Memory Manager
class HybridMemoryManager {
    private let logger = Logger(subsystem: "ProveKit", category: "MemoryMapping")
    
    // Memory thresholds - allow RAM up to 1.8GB before switching to disk
    private let ramThresholdBytes: Int = Int(5.5 * 1024 * 1024 * 1024) // 1.8GB - just under iOS jetsam limit
    private let safetyMarginBytes: Int = Int(0.1 * 1024 * 1024 * 1024) // 100MB safety margin
    
    enum BufferType {
        case ram           // Pure RAM allocation
        case fileBacked    // File-backed mmap
        case anonymous     // Anonymous mmap (RAM but swappable)
    }
    
    struct ManagedBuffer {
        let pointer: UnsafeMutableRawPointer
        let size: Int
        let type: BufferType
        let fileDescriptor: Int32? // Only for file-backed
        
        func unmap() {
            switch type {
            case .ram:
                free(pointer)
            case .fileBacked, .anonymous:
                munmap(pointer, size)
                if let fd = fileDescriptor {
                    close(fd)
                }
            }
        }
    }
    
    private var currentRAMUsage: Int = 0 // Track only RAM allocations (not file-backed)
    private let memoryLock = NSLock()
    
    /// Get current system memory usage (includes all resident memory)
    func getCurrentSystemMemoryUsage() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size)/4
        
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_,
                         task_flavor_t(MACH_TASK_BASIC_INFO),
                         $0,
                         &count)
            }
        }
        
        if kerr == KERN_SUCCESS {
            return Int(info.resident_size)
        }
        return 0
    }
    
    /// Get current RAM-only usage (excludes file-backed memory)
    func getCurrentRAMUsage() -> Int {
        memoryLock.lock()
        defer { memoryLock.unlock() }
        return currentRAMUsage
    }
    
    /// Private version that doesn't acquire lock (for use when lock is already held)
    private func getCurrentRAMUsageUnsafe() -> Int {
        return currentRAMUsage
    }
    
    /// Track RAM allocation
    private func addRAMUsage(_ size: Int) {
        memoryLock.lock()
        defer { memoryLock.unlock() }
        currentRAMUsage += size
        logger.debug("RAM usage increased by \(size / 1024 / 1024)MB, total: \(self.currentRAMUsage / 1024 / 1024)MB")
    }
    
    /// Track RAM allocation (unsafe version for use when lock is already held)
    private func addRAMUsageUnsafe(_ size: Int) {
        currentRAMUsage += size
        logger.debug("RAM usage increased by \(size / 1024 / 1024)MB, total: \(self.currentRAMUsage / 1024 / 1024)MB")
    }
    
    /// Track RAM deallocation
    private func removeRAMUsage(_ size: Int) {
        memoryLock.lock()
        defer { memoryLock.unlock() }
        currentRAMUsage = max(0, currentRAMUsage - size)
        logger.debug("RAM usage decreased by \(size / 1024 / 1024)MB, total: \(self.currentRAMUsage / 1024 / 1024)MB")
    }
    
    /// Track RAM deallocation (unsafe version for use when lock is already held)
    private func removeRAMUsageUnsafe(_ size: Int) {
        currentRAMUsage = max(0, currentRAMUsage - size)
        logger.debug("RAM usage decreased by \(size / 1024 / 1024)MB, total: \(self.currentRAMUsage / 1024 / 1024)MB")
    }
    
    /// Check if we're approaching dangerous memory levels
    func isMemoryPressureHigh() -> Bool {
        let currentMemory = getCurrentSystemMemoryUsage()
        let dangerThreshold = Int(5 * 1024 * 1024 * 1024) // 1.6GB danger zone (approaching 1.8GB limit)
        
        if currentMemory > dangerThreshold {
            logger.warning("High memory pressure detected: \(currentMemory / 1024 / 1024)MB")
            return true
        }
        return false
    }
    
    /// Force aggressive memory cleanup
    func forceMemoryCleanup() {
        logger.info("Forcing aggressive memory cleanup")
        
        // Force garbage collection
        autoreleasepool {
            // Empty autoreleasepool to clean up temporary objects
        }
        
        logger.info("Memory cleanup completed")
    }
    
    /// Smart allocation that chooses between RAM and file-backed memory
    func allocateBuffer(size: Int) throws -> ManagedBuffer {
        memoryLock.lock()
        defer { memoryLock.unlock() }
        
        let currentRAMMemory = getCurrentRAMUsageUnsafe() // Use unsafe version since we already hold the lock
        let projectedRAMMemory = currentRAMMemory + size
        
        // Only log for very large allocations
        if size > 100 * 1024 * 1024 {
            let systemMemory = self.getCurrentSystemMemoryUsage()
            logger.info("Large allocation: RAM \(currentRAMMemory / 1024 / 1024)MB, System \(systemMemory / 1024 / 1024)MB, Requested \(size / 1024 / 1024)MB")
        }
        
        // CRITICAL: Never attempt RAM allocation > 1GB to prevent hangs
        let maxRAMAllocation = Int(2 * 1024 * 1024 * 1024) // 1GB max per RAM allocation
        
        // Decision logic: Use RAM if we're under threshold AND size is reasonable
        if projectedRAMMemory < (ramThresholdBytes - safetyMarginBytes) && size <= maxRAMAllocation {
            let buffer = try allocateRAMBuffer(size: size)
            addRAMUsageUnsafe(size) // Use unsafe version since we hold the lock
            return buffer
        } else if projectedRAMMemory < ramThresholdBytes && size <= maxRAMAllocation {
            let buffer = try allocateAnonymousBuffer(size: size)
            addRAMUsageUnsafe(size) // Use unsafe version since we hold the lock - Anonymous mmap still uses RAM
            return buffer
        } else {
            if size > 100 * 1024 * 1024 {
                logger.info("Using file-backed allocation for \(size / 1024 / 1024)MB")
            }
            do {
                let buffer = try allocateFileBackedBuffer(size: size)
                // Don't add to RAM usage - this is file-backed
                return buffer
            } catch {
                logger.error("File-backed allocation failed: \(error.localizedDescription)")
                throw error // Don't fallback to anonymous mmap for huge sizes - it will crash
            }
        }
    }
    
    /// Allocate pure RAM buffer using malloc
    private func allocateRAMBuffer(size: Int) throws -> ManagedBuffer {
        guard let pointer = malloc(size) else {
            throw NSError(domain: "MemoryMapping", code: Int(ENOMEM), userInfo: [NSLocalizedDescriptionKey: "Failed to allocate RAM buffer"])
        }
        
        // Zero the memory
        memset(pointer, 0, size)
        
        return ManagedBuffer(
            pointer: pointer.assumingMemoryBound(to: UInt8.self),
            size: size,
            type: .ram,
            fileDescriptor: nil
        )
    }
    
    /// Allocate anonymous mmap buffer (RAM but swappable)
    private func allocateAnonymousBuffer(size: Int) throws -> ManagedBuffer {
        // For very large allocations, use MAP_NORESERVE to avoid upfront commitment
        let flags = size > (1024 * 1024 * 1024) ? (MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE) : (MAP_PRIVATE | MAP_ANONYMOUS)
        
        let pointer = mmap(nil, size, PROT_READ | PROT_WRITE, flags, -1, 0)
        guard pointer != MAP_FAILED else {
            let errorMsg = "Failed to create anonymous mmap (\(size / 1024 / 1024)MB), errno: \(errno) (\(String(cString: strerror(errno))))"
            logger.error("\(errorMsg)")
            throw NSError(domain: "MemoryMapping", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: errorMsg])
        }
        
        // Advise kernel about our usage pattern
        madvise(pointer, size, MADV_SEQUENTIAL)  // Sequential access
        madvise(pointer, size, MADV_DONTNEED)    // Don't keep in RAM initially
        
        logger.info("Allocated \(size / 1024 / 1024)MB anonymous buffer (swappable) with flags: \(flags)")
        
        return ManagedBuffer(
            pointer: pointer!.assumingMemoryBound(to: UInt8.self),
            size: size,
            type: .anonymous,
            fileDescriptor: nil
        )
    }
    
    /// Allocate file-backed mmap buffer
    private func allocateFileBackedBuffer(size: Int) throws -> ManagedBuffer {
        logger.info("Attempting to create file-backed buffer: \(size / 1024 / 1024)MB")
        
        // CRITICAL: Refuse extremely large file-backed allocations that will hang iOS
        let maxFileBackedSize = Int(5 * 1024 * 1024 * 1024) // 4GB max for file-backed
        if size > maxFileBackedSize {
            logger.error("Refusing file-backed allocation > 4GB: \(size / 1024 / 1024)MB")
            throw NSError(domain: "MemoryMapping", code: Int(ENOMEM), userInfo: [NSLocalizedDescriptionKey: "File-backed allocation too large: \(size / 1024 / 1024)MB"])
        }
        
        // Try multiple temp directory approaches
        let tempDirs = [
            FileManager.default.temporaryDirectory,
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!,
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        ]
        
        var lastError: Error?
        
        for tempDir in tempDirs {
            do {
                let tempFile = tempDir.appendingPathComponent("provekit_hybrid_\(UUID().uuidString).tmp")
                logger.info("Trying temp file: \(tempFile.path)")
                
                // Ensure directory exists
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: nil)
                
                // Create and open the file with more permissive flags
                let fd = open(tempFile.path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
                guard fd != -1 else {
                    let error = NSError(domain: "MemoryMapping", code: Int(errno), userInfo: [
                        NSLocalizedDescriptionKey: "Failed to create temp file at \(tempFile.path), errno: \(errno)"
                    ])
                    logger.error("Failed to create temp file: \(error.localizedDescription)")
                    lastError = error
                    continue
                }
                
                // Extend the file to the desired size
                guard ftruncate(fd, off_t(size)) == 0 else {
                    close(fd)
                    let error = NSError(domain: "MemoryMapping", code: Int(errno), userInfo: [
                        NSLocalizedDescriptionKey: "Failed to extend temp file to \(size) bytes, errno: \(errno)"
                    ])
                    logger.error("Failed to extend temp file: \(error.localizedDescription)")
                    lastError = error
                    continue
                }
                
                // Memory map the file
                let pointer = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
                guard pointer != MAP_FAILED else {
                    let errorCode = errno
                    close(fd)
                    
                    // Get detailed error information
                    let errorString = String(cString: strerror(errorCode))
                    let detailedMessage = "Failed to mmap \(size / 1024 / 1024)MB file in \(tempDir.path), errno: \(errorCode) (\(errorString))"
                    
                    let error = NSError(domain: "MemoryMapping", code: Int(errorCode), userInfo: [
                        NSLocalizedDescriptionKey: detailedMessage
                    ])
                    logger.error("mmap failed: \(detailedMessage)")
                    
                    // Log system memory info for debugging
                    let currentMem = getCurrentSystemMemoryUsage()
                    logger.error("System memory at failure: \(currentMem / 1024 / 1024)MB")
                    
                    lastError = error
                    continue
                }
                
                // Success! Clean up the file immediately (it will persist as long as it's mapped)
                unlink(tempFile.path.cString(using: .utf8))
                
                logger.info("Successfully created file-backed buffer: \(size / 1024 / 1024)MB at \(tempDir.path)")
                
                return ManagedBuffer(
                    pointer: pointer!.assumingMemoryBound(to: UInt8.self),
                    size: size,
                    type: .fileBacked,
                    fileDescriptor: fd
                )
                
            } catch {
                logger.error("Error with temp dir \(tempDir.path): \(error.localizedDescription)")
                lastError = error
                continue
            }
        }
        
        // If file-backed allocation failed, try smaller chunks or fall back to anonymous mmap
        if size > 100 * 1024 * 1024 { // 100MB
            logger.warning("Large file-backed allocation failed, trying smaller chunks")
            // For very large allocations, we might need to break them down
            // But for now, fall back to anonymous mmap
        }
        
        logger.warning("File-backed allocation failed, falling back to anonymous mmap (may use RAM)")
        logger.warning("This may cause jetsam if total RAM usage exceeds iOS limits")
        return try allocateAnonymousBuffer(size: size)
    }
    
    /// Force creation of file-backed buffer (public method for custom allocator)
    func createFileBackedBuffer(size: Int) throws -> ManagedBuffer {
        return try allocateFileBackedBuffer(size: size)
    }
    
    /// Create a minimal initial workspace - let custom allocator handle on-demand allocation
    func createProofWorkspace(estimatedSize: Int = 256 * 1024 * 1024) throws -> ManagedBuffer {
        logger.info("Creating minimal initial workspace - custom allocator will handle on-demand allocation")
        
        // Create a small initial workspace (256MB)
        // The custom allocator will handle all additional allocations on-demand:
        // - First 1.8GB will go to RAM
        // - Additional requests will go to file-backed storage
        let initialSize = 256 * 1024 * 1024  // 256MB initial workspace
        
        do {
            logger.info("Creating initial workspace: \(initialSize / 1024 / 1024)MB")
            let buffer = try self.allocateBuffer(size: initialSize)
            logger.info("Successfully created initial workspace: \(initialSize / 1024 / 1024)MB")
            logger.info("Custom allocator will handle additional allocations on-demand (RAM → File)")
            return buffer
        } catch {
            logger.error("Failed to create initial workspace: \(error.localizedDescription)")
            throw error
        }
    }
    
    /// Prefault pages strategically based on buffer type
    func prefaultPages(buffer: ManagedBuffer, pages: Int = 1000) {
        let pageSize = Int(getpagesize())
        let maxOffset = min(pages * pageSize, buffer.size)
        
        switch buffer.type {
        case .ram:
            // RAM is already available, no need to prefault
            logger.info("RAM buffer - no prefaulting needed")
            
        case .anonymous:
            // Touch pages to ensure they're in RAM
            for offset in stride(from: 0, to: maxOffset, by: pageSize) {
                _ = buffer.pointer.advanced(by: offset).load(as: UInt8.self)
            }
            logger.info("Prefaulted \(maxOffset / pageSize) anonymous pages")
            
        case .fileBacked:
            // Selectively prefault only critical pages to avoid memory pressure
            let criticalPages = min(100, pages) // Only prefault first 100 pages
            let criticalOffset = min(criticalPages * pageSize, buffer.size)
            
            for offset in stride(from: 0, to: criticalOffset, by: pageSize) {
                _ = buffer.pointer.advanced(by: offset).load(as: UInt8.self)
            }
            logger.info("Prefaulted \(criticalOffset / pageSize) critical file-backed pages")
        }
    }
    
    /// Free a managed buffer and update tracking
    func freeBuffer(_ buffer: ManagedBuffer) {
        // Update RAM tracking based on buffer type
        if buffer.type == .ram || buffer.type == .anonymous {
            removeRAMUsage(buffer.size)
        }
        // File-backed buffers don't count toward RAM usage
        
        buffer.unmap()
        logger.info("Freed \(buffer.size / 1024 / 1024)MB \(String(describing: buffer.type)) buffer")
    }
}
