//
//  ProveKit.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation
import ProvekitFFI
import os.log

// MARK: - ProveKit Swift Wrapper with Hybrid Memory Management
class ProveKit: ObservableObject {
    static let shared = ProveKit()
    @Published var isInitialized = false
    @Published var lastError: String?
    
    private let memoryManager = HybridMemoryManager()
    private let logger = Logger(subsystem: "ProveKit", category: "Proving")
    private var currentWorkspace: HybridMemoryManager.ManagedBuffer?
    private var allocatedBuffers: [UnsafeMutableRawPointer: HybridMemoryManager.ManagedBuffer] = [:]
    private let allocatorLock = NSLock()
    
    private init() {}
    
    func initialize() {
        logger.info("🚀 Starting ProveKit initialization...")
        
        // First, try basic initialization without custom allocator
        logger.info("Testing basic pk_init() first...")
        let result = pk_init()
        logger.info("pk_init() returned: \(result)")
        
        isInitialized = (result == Int32(PK_SUCCESS.rawValue))
        if !isInitialized {
            lastError = "Failed to initialize ProveKit with code: \(result)"
            logger.error("❌ ProveKit initialization failed: \(self.lastError ?? "Unknown error")")
            
            // Try to get error details
            if let errorStr = pk_last_error() {
                let errorMessage = String(cString: errorStr)
                logger.error("FFI Error details: \(errorMessage)")
            }
        } else {
            lastError = nil
            logger.info("✅ ProveKit basic initialization successful!")
            
            logger.info("✅ ProveKit is now using extern C global allocator (my_alloc/my_free)")
            logger.info("Large allocations will automatically use hybrid memory management")
        }
    }
    
    // MARK: - Memory Management (now handled by extern C functions)
    
    /// Custom allocation function using our hybrid memory manager
    func customAlloc(size: Int) -> UnsafeMutableRawPointer? {
        // Add safety check for invalid sizes
        guard size > 0 else {
            logger.warning("FFI requested allocation with invalid size: \(size)")
            return nil
        }
        
        // For very small allocations (< 4KB), use system malloc for performance
        // These are typically small Rust objects, strings, etc.
        if size < 4096 {
            let ptr = malloc(size)
            if ptr == nil {
                logger.error("System malloc failed for \(size) bytes")
            }
            return ptr
        }
        
        allocatorLock.lock()
        defer { allocatorLock.unlock() }
        
        // Only log very large allocations
        if size > 100 * 1024 * 1024 { // > 100MB
            logger.info("FFI requesting large allocation: \(size / 1024 / 1024)MB")
        }
        
        // CRITICAL: iOS will jetsam if we ACCESS more than ~1.8GB RAM total
        let currentRAMMemory = memoryManager.getCurrentRAMUsage()
        let ramBudget = Int(5.5 * 1024 * 1024 * 1024) // 1.8GB RAM budget - just under iOS jetsam limit
        let remainingRAM = ramBudget - currentRAMMemory
        
               // Allow larger single allocations for proof generation, but force them to file-backed storage
               let maxRAMAllocation = Int(2 * 1024 * 1024 * 1024) // 1GB max for RAM allocation
               let maxTotalAllocation = Int(11 * 1024 * 1024 * 1024) // 11GB absolute max
               
               if size > maxTotalAllocation {
                   logger.error("FFI requested \(size / 1024 / 1024)MB - REFUSING (exceeds 11GB absolute limit)")
                   return nil
               }
        
        // Force file-backed allocation if:
        // 1. Single allocation > 1GB (must use file-backed), OR
        // 2. We would exceed our RAM budget, OR
        // 3. Single allocation is > 512MB (very large), OR  
        // 4. Less than 200MB RAM remaining (safety margin)
        let isLargeAllocation = size > maxRAMAllocation
        let wouldExceedRAMBudget = size > remainingRAM
        let isVeryLargeAllocation = size > (1024 * 1024 * 1024)
        let lowRAMRemaining = remainingRAM < (200 * 1024 * 1024)
        
        let forceFileBacked = isLargeAllocation || wouldExceedRAMBudget || isVeryLargeAllocation || lowRAMRemaining
        
        do {
            let buffer: HybridMemoryManager.ManagedBuffer
            
            if forceFileBacked {
                if size > 100 * 1024 * 1024 {
                    let reason = isLargeAllocation ? "allocation > 1GB (must use file-backed)" :
                                wouldExceedRAMBudget ? "would exceed RAM budget" : 
                                isVeryLargeAllocation ? "allocation > 512MB" : "low RAM remaining"
                    logger.info("Using file-backed allocation (\(size / 1024 / 1024)MB): \(reason)")
                }
                   // Force file-backed allocation directly with progressive fallback
                   buffer = try allocateWithProgressiveFallback(size: size)
            } else {
                // Use hybrid logic for smaller allocations
                buffer = try memoryManager.allocateBuffer(size: size)
            }
            
            allocatedBuffers[buffer.pointer] = buffer
            
            // For file-backed allocations, advise kernel to NOT load into RAM
            if buffer.type == .fileBacked {
                madvise(buffer.pointer, buffer.size, MADV_DONTNEED) // Keep out of RAM
                madvise(buffer.pointer, buffer.size, MADV_SEQUENTIAL) // Sequential access
            }
            
            return buffer.pointer
        } catch {
            logger.error("FFI allocation failed: \(error.localizedDescription)")
            return nil
        }
    }
    
    /// Custom deallocation function
    func customDealloc(ptr: UnsafeMutableRawPointer?, size: Int) {
        guard let ptr = ptr else { 
            logger.warning("FFI attempted to deallocate null pointer")
            return 
        }
        
        guard size > 0 else {
            logger.warning("FFI attempted to deallocate with invalid size: \(size)")
            free(ptr) // Still try to free it
            return
        }
        
        // For very small allocations (< 4KB), use system free
        if size < 4096 {
            free(ptr)
            return
        }
        
        allocatorLock.lock()
        defer { allocatorLock.unlock() }
        
        // Only log significant deallocations
        if size > 1024 * 1024 {
            logger.info("FFI requesting deallocation: \(size / 1024 / 1024)MB")
        }
        
        if let buffer = allocatedBuffers.removeValue(forKey: ptr) {
            memoryManager.freeBuffer(buffer)
            if size > 1024 * 1024 {
                logger.info("FFI deallocation successful: \(size / 1024 / 1024)MB")
            }
        } else {
            if size > 1024 * 1024 {
                logger.warning("FFI deallocation: buffer not found in tracking")
            }
        }
    }
    
    /// Progressive fallback allocation strategy for very large allocations
    private func allocateWithProgressiveFallback(size: Int) throws -> HybridMemoryManager.ManagedBuffer {
        logger.info("Attempting allocation with progressive fallback: \(size / 1024 / 1024)MB")
        
        // First, try the requested size
        do {
            return try memoryManager.createFileBackedBuffer(size: size)
        } catch {
            logger.warning("Full size allocation failed: \(error.localizedDescription)")
        }
        
        // If that fails and it's a very large allocation, suggest to the FFI that it should use smaller chunks
        if size > 1024 * 1024 * 1024 { // > 1GB
            logger.error("Large file-backed allocation failed, this may indicate iOS virtual memory limits")
            logger.error("FFI should consider using smaller allocation requests or streaming approach")
            
            // Instead of allocating the full amount, return nil to force FFI to handle the failure
            // This will cause the Rust code to either:
            // 1. Retry with smaller allocations, or
            // 2. Use a streaming/chunked approach, or
            // 3. Fail gracefully with an error message
            throw NSError(domain: "MemoryAllocation", code: Int(ENOMEM), 
                         userInfo: [NSLocalizedDescriptionKey: "iOS cannot handle \(size / 1024 / 1024)MB allocation - FFI should use smaller chunks"])
        }
        
        // For smaller allocations, try alternative approaches
        do {
            logger.info("Trying anonymous mmap as fallback")
            return try memoryManager.allocateBuffer(size: size)
        } catch {
            logger.error("All allocation strategies failed for \(size / 1024 / 1024)MB")
            throw error
        }
    }
    
    /// Custom reallocation function
    private func customRealloc(ptr: UnsafeMutableRawPointer?, oldSize: Int, newSize: Int) -> UnsafeMutableRawPointer? {
        // For very small allocations (< 4KB), use system realloc
        if newSize < 4096 && oldSize < 4096 {
            return realloc(ptr, newSize)
        }
        
        allocatorLock.lock()
        defer { allocatorLock.unlock() }
        
        // Only log significant reallocations
        if max(oldSize, newSize) > 1024 * 1024 {
            logger.info("FFI requesting reallocation: \(oldSize / 1024 / 1024)MB → \(newSize / 1024 / 1024)MB")
        }
        
        // CRITICAL: Refuse reallocation to sizes larger than 1.5GB
        let maxAllowedSize = Int(2 * 1024 * 1024 * 1024) // 1.5GB hard limit
        
        if newSize > maxAllowedSize {
            logger.error("FFI requested reallocation to \(newSize / 1024 / 1024)MB - REFUSING (exceeds 1.5GB limit)")
            // Return null to force FFI to handle failure
            return nil
        }
        
        // Check if the growth is too aggressive (more than 2x)
        if newSize > oldSize * 2 && newSize > 512 * 1024 * 1024 { // 512MB threshold for growth limiting
            logger.warning("FFI requesting aggressive growth: \(oldSize / 1024 / 1024)MB → \(newSize / 1024 / 1024)MB - limiting growth")
            // Limit growth to 2x or 1GB, whichever is smaller
            let limitedSize = min(oldSize * 2, Int(2 * 1024 * 1024 * 1024))
            logger.info("Limiting reallocation to: \(limitedSize / 1024 / 1024)MB")
            return customRealloc(ptr: ptr, oldSize: oldSize, newSize: limitedSize)
        }
        
        // Check current total memory usage
        let currentMemory = memoryManager.getCurrentSystemMemoryUsage()
        let projectedMemory = currentMemory + newSize - oldSize // Net change
        let dangerZone = Int(5 * 1024 * 1024 * 1024) // 1.8GB total limit (consistent)
        
        if projectedMemory > dangerZone {
            logger.error("FFI reallocation would exceed safe memory limit")
            return nil
        }
        
        // For simplicity, we'll allocate new buffer and copy data
        do {
            let newBuffer = try memoryManager.allocateBuffer(size: newSize)
            
            if let ptr = ptr, let oldBuffer = allocatedBuffers.removeValue(forKey: ptr) {
                // Copy old data to new buffer
                let copySize = min(oldSize, newSize)
                memcpy(newBuffer.pointer, ptr, copySize)
                
                // Free old buffer
                memoryManager.freeBuffer(oldBuffer)
            }
            
            allocatedBuffers[newBuffer.pointer] = newBuffer
            logger.info("FFI reallocation successful using \(String(describing: newBuffer.type))")
            return newBuffer.pointer
            
        } catch {
            logger.error("FFI reallocation failed: \(error.localizedDescription)")
            return nil
        }
    }
    
    func prove(schemePath: String, inputPath: String) throws -> Data {
        guard isInitialized else {
            throw ProveKitError.notInitialized
        }
        
        // Try memory-mapped approach first
        return try proveWithMemoryMapping(schemePath: schemePath, inputPath: inputPath)
    }
    
    /// Hybrid memory proof generation that uses RAM up to 1.8GB then switches to file-backed
    private func proveWithMemoryMapping(schemePath: String, inputPath: String) throws -> Data {
        logger.info("Starting hybrid memory proof generation")
        
        // Clean up any previous workspace
        cleanupWorkspace()
        
        do {
            // No need to pre-allocate workspace - custom allocator handles everything on-demand
            logger.info("Starting proof generation with on-demand hybrid memory allocation")
            logger.info("Custom allocator will use RAM up to 1.8GB, then switch to file-backed storage")
            
            // Monitor memory during the operation
            let initialMemory = memoryManager.getCurrentSystemMemoryUsage()
            logger.info("Starting proof with \(initialMemory / 1024 / 1024)MB system memory")
            
            // Check if files exist before proceeding
            guard FileManager.default.fileExists(atPath: schemePath) else {
                logger.error("Scheme file not found: \(schemePath)")
                throw ProveKitError.fileNotFound
            }
            
            guard FileManager.default.fileExists(atPath: inputPath) else {
                logger.error("Input file not found: \(inputPath)")
                throw ProveKitError.fileNotFound
            }
            
                   // Use the ProveKit library to generate JSON proof
                   var proofBuf = PKBuf(ptr: nil, len: 0)
                   
                   let result = pk_prove_to_json(
                       schemePath.cString(using: .utf8),
                       inputPath.cString(using: .utf8),
                       &proofBuf
                   )
            
            guard result == Int32(PK_SUCCESS.rawValue) else {
                let finalMemory = memoryManager.getCurrentSystemMemoryUsage()
                logger.error("Proof failed at \(finalMemory / 1024 / 1024)MB memory usage")
                
                // Try to get more error details
                if let errorStr = pk_last_error() {
                    let errorMessage = String(cString: errorStr)
                    logger.error("FFI Error details: \(errorMessage)")
                }
                
                throw ProveKitError.provingFailed(code: result)
            }
            
            // Copy the result to avoid issues when we cleanup
            let proofData = Data(bytes: proofBuf.ptr, count: proofBuf.len)
            
            // Free the library buffer
            pk_free_buf(proofBuf)
            
            let finalMemory = memoryManager.getCurrentSystemMemoryUsage()
            logger.info("Successfully generated proof: \(proofData.count) bytes, peak memory: \(finalMemory / 1024 / 1024)MB")
            
            return proofData
            
        } catch {
            logger.error("Hybrid memory proof generation failed: \(error.localizedDescription)")
            cleanupWorkspace()
            
            // Final fallback: try standard file-based proof without memory mapping
            logger.info("Falling back to standard file-based proof generation")
            return try proveToFile(schemePath: schemePath, inputPath: inputPath)
        }
    }
    
    /// Fallback method using file-based approach to reduce memory pressure
    func proveToFile(schemePath: String, inputPath: String) throws -> Data {
        logger.info("Using file-based proof generation as fallback")
        
        // Generate a temporary output file
        let tempDir = FileManager.default.temporaryDirectory
        let outputFile = tempDir.appendingPathComponent("proof_\(UUID().uuidString).np")
        
        let result = pk_prove_to_file(
            schemePath.cString(using: .utf8),
            inputPath.cString(using: .utf8),
            outputFile.path.cString(using: .utf8)
        )
        
        guard result == Int32(PK_SUCCESS.rawValue) else {
            throw ProveKitError.provingFailed(code: result)
        }
        
        // Read the result back
        let proofData = try Data(contentsOf: outputFile)
        
        // Clean up
        try? FileManager.default.removeItem(at: outputFile)
        
        logger.info("File-based proof generation successful: \(proofData.count) bytes")
        return proofData
    }
    
    private func cleanupWorkspace() {
        if let workspace = currentWorkspace {
            memoryManager.freeBuffer(workspace)
            currentWorkspace = nil
        }
    }
    
    /// Clear the custom allocator and clean up all tracked buffers
    private func clearCustomAllocator() {
        logger.info("Clearing custom allocator and cleaning up buffers")
        
        allocatorLock.lock()
        defer { allocatorLock.unlock() }
        
        // Free all tracked buffers
        for buffer in allocatedBuffers.values {
            memoryManager.freeBuffer(buffer)
        }
        allocatedBuffers.removeAll()
        
        // Note: With extern C allocator, no need to explicitly clear
        logger.info("Extern C allocator will be cleaned up automatically")
    }
    
    deinit {
        clearCustomAllocator()
        cleanupWorkspace()
    }
}

// MARK: - Error Types
enum ProveKitError: Error, LocalizedError {
    case notInitialized
    case provingFailed(code: Int32)
    case fileNotFound
    case invalidFileType
    case fileAccessError
    case bundledFileNotFound(String)
    
    var errorDescription: String? {
        switch self {
        case .notInitialized:
            return "ProveKit is not initialized"
        case .provingFailed(let code):
            return "Proving failed with error code: \(code) (\(errorCodeDescription(code)))"
        case .fileNotFound:
            return "Selected file not found"
        case .invalidFileType:
            return "Invalid file type selected"
        case .fileAccessError:
            return "Cannot access selected file"
        case .bundledFileNotFound(let fileName):
            return "Bundled file not found: \(fileName)"
        }
    }
    
    private func errorCodeDescription(_ code: Int32) -> String {
        switch code {
        case Int32(PK_SUCCESS.rawValue): return "Success"
        case Int32(PK_INVALID_INPUT.rawValue): return "Invalid input"
        case Int32(PK_SCHEME_READ_ERROR.rawValue): return "Cannot read scheme file"
        case Int32(PK_WITNESS_READ_ERROR.rawValue): return "Cannot read input file"
        case Int32(PK_PROOF_ERROR.rawValue): return "Proof generation failed"
        case Int32(PK_SERIALIZATION_ERROR.rawValue): return "Serialization failed"
        case Int32(PK_UTF8_ERROR.rawValue): return "UTF-8 conversion error"
        case Int32(PK_FILE_WRITE_ERROR.rawValue): return "File write error"
        default: return "Unknown error"
        }
    }
}

// MARK: - Bundle File Manager
class BundleFileManager {
    static func getBundledFilePath(_ fileName: String) throws -> String {
        guard let path = Bundle.main.path(forResource: fileName.components(separatedBy: ".").first,
                                         ofType: fileName.components(separatedBy: ".").last) else {
            throw ProveKitError.bundledFileNotFound(fileName)
        }
        return path
    }
}
