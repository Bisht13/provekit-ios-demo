//
//  ProveKit.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation
import ProvekitFFI
import os.log

// MARK: - ProveKit Swift Wrapper
class ProveKit: ObservableObject {
    static let shared = ProveKit()
    @Published var isInitialized = false
    @Published var lastError: String?
    
    private let logger = Logger(subsystem: "ProveKit", category: "Proving")
    
    private init() {}
    
    func initialize() {
        logger.info("🚀 Starting ProveKit initialization...")
        
        let result = pk_init()
        logger.info("pk_init() returned: \(result)")
        
        isInitialized = (result == Int32(PK_SUCCESS.rawValue))
        if !isInitialized {
            lastError = "Failed to initialize ProveKit with code: \(result)"
            logger.error("❌ ProveKit initialization failed: \(self.lastError ?? "Unknown error")")
        } else {
            lastError = nil
            logger.info("✅ ProveKit initialization successful!")
        }
    }
    
    func prove(proverPath: String, inputPath: String) throws -> Data {
        guard isInitialized else {
            throw ProveKitError.notInitialized
        }
        
        logger.info("Starting proof generation")
        
        // Check if files exist before proceeding
        guard FileManager.default.fileExists(atPath: proverPath) else {
            logger.error("Prover file not found: \(proverPath)")
            throw ProveKitError.fileNotFound
        }
        
        guard FileManager.default.fileExists(atPath: inputPath) else {
            logger.error("Input file not found: \(inputPath)")
            throw ProveKitError.fileNotFound
        }
        
        // Use the ProveKit library to generate JSON proof
        var proofBuf = PKBuf(ptr: nil, len: 0)
        
        let startTime = Date()
        logger.info("⏱️ Starting pk_prove_to_json FFI call...")
        
        let result = pk_prove_to_json(
            proverPath.cString(using: .utf8),
            inputPath.cString(using: .utf8),
            &proofBuf
        )
        
        let duration = Date().timeIntervalSince(startTime)
        logger.info("⏱️ pk_prove_to_json completed in \(String(format: "%.3f", duration))s")
            
            guard result == Int32(PK_SUCCESS.rawValue) else {
                logger.error("Proof generation failed with code: \(result)")
                throw ProveKitError.provingFailed(code: result)
            }
            
        // Copy the result to Swift Data
        guard let ptr = proofBuf.ptr else {
            logger.error("Proof buffer pointer is null")
            throw ProveKitError.provingFailed(code: result)
        }
        
        let proofData = Data(bytes: ptr, count: proofBuf.len)
            
            // Free the library buffer
            pk_free_buf(proofBuf)
            
        logger.info("✅ Successfully generated proof: \(proofData.count) bytes in \(String(format: "%.3f", duration))s")
            
            return proofData
    }
    
    /// Alternative method using file-based approach
    func proveToFile(proverPath: String, inputPath: String) throws -> Data {
        guard isInitialized else {
            throw ProveKitError.notInitialized
        }
        
        logger.info("Using file-based proof generation")
        
        // Check if files exist before proceeding
        guard FileManager.default.fileExists(atPath: proverPath) else {
            logger.error("Prover file not found: \(proverPath)")
            throw ProveKitError.fileNotFound
        }
        
        guard FileManager.default.fileExists(atPath: inputPath) else {
            logger.error("Input file not found: \(inputPath)")
            throw ProveKitError.fileNotFound
        }
        
        // Generate a temporary output file
        let tempDir = FileManager.default.temporaryDirectory
        let outputFile = tempDir.appendingPathComponent("proof_\(UUID().uuidString).np")
        
        let startTime = Date()
        logger.info("⏱️ Starting pk_prove_to_file FFI call...")
        
        let result = pk_prove_to_file(
            proverPath.cString(using: .utf8),
            inputPath.cString(using: .utf8),
            outputFile.path.cString(using: .utf8)
        )
        
        let duration = Date().timeIntervalSince(startTime)
        logger.info("⏱️ pk_prove_to_file completed in \(String(format: "%.3f", duration))s")
        
        guard result == Int32(PK_SUCCESS.rawValue) else {
            logger.error("Proof generation failed with code: \(result)")
            throw ProveKitError.provingFailed(code: result)
        }
        
        // Read the result back
        let proofData = try Data(contentsOf: outputFile)
        
        // Clean up
        try? FileManager.default.removeItem(at: outputFile)
        
        logger.info("✅ File-based proof generation successful: \(proofData.count) bytes in \(String(format: "%.3f", duration))s")
        return proofData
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
        case Int32(PK_SCHEME_READ_ERROR.rawValue): return "Cannot read prover file"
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
