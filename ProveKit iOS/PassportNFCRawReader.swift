//
//  PassportNFCRawReader.swift
//  ProveKit iOS
//
//  Created for ProveKit iOS Demo
//

import Foundation
import NFCPassportReader  
import CoreNFC
import os.log

/// Service class for reading raw DG1 and SOD data from passport NFC chip
/// Uses NFCPassportReader library with BAC (Basic Access Control) authentication
/// Extracts unparsed byte arrays for DG1 (Machine Readable Zone) and SOD (Security Object Document)
/// DataGroup.data property provides the raw byte array [UInt8]
class PassportNFCRawReader: ObservableObject {
    @Published var isScanning = false
    @Published var dg1DataArray: [UInt8]?
    @Published var sodDataArray: [UInt8]?
    @Published var errorMessage: String?
    @Published var scanTimestamp: Date?
    
    private var passportReader: PassportReader?
    private let logger = Logger(subsystem: "ProveKit", category: "PassportNFC")
    
    /// Start reading passport NFC data with BAC authentication
    /// - Parameter mrzKey: MRZ key for Basic Access Control (BAC)
    func readPassportData(mrzKey: String) {
        guard !isScanning else { 
            logger.warning("⚠️ Scan already in progress")
            return 
        }
        
        // Reset state
        isScanning = true
        errorMessage = nil
        dg1DataArray = nil
        sodDataArray = nil
        scanTimestamp = nil
        
        logger.info("🛂 Starting passport NFC scan with MRZ key: \(mrzKey)")
        addLog("🛂 Starting passport NFC scan with BAC authentication")
        
        passportReader = PassportReader()
        
        // Request only DG1 and SOD data groups
        let requestedDataGroups: [DataGroupId] = [.DG1, .SOD]
        
        Task {
            do {
                let passport = try await passportReader?.readPassport(mrzKey: mrzKey, tags: requestedDataGroups, customDisplayMessage: nil)
                await MainActor.run {
                    isScanning = false
                    if let passport = passport {
                        handleScanResult(.success(passport))
                    } else {
                        handleScanResult(.failure(NFCPassportReaderError.UnexpectedError))
                    }
                }
            } catch let error as NFCPassportReaderError {
                await MainActor.run {
                    isScanning = false
                    handleScanResult(.failure(error))
                }
            } catch {
                await MainActor.run {
                    isScanning = false
                    handleScanResult(.failure(NFCPassportReaderError.UnexpectedError))
                }
            }
        }
    }
    
    private func handleScanResult(_ result: Result<NFCPassportModel, NFCPassportReaderError>) {
        switch result {
        case .success(let passport):
            logger.info("✅ Passport BAC authentication successful")
            addLog("✅ BAC authentication successful")
            
            scanTimestamp = Date()
            
            // Extract raw DG1 data array
            if let dg1 = passport.getDataGroup(DataGroupId.DG1) {
                let rawData = dg1.data
                dg1DataArray = rawData
                
                logger.info("📋 DG1 raw data extracted: \(rawData.count) bytes")
                addLog("📋 DG1 data array: \(dg1DataArray!)")
                addLog("📋 DG1 hex string: \(rawData.map { String(format: "%02X", $0) }.joined())")
            } else {
                logger.error("❌ Failed to extract DG1 data")
                addLog("❌ Failed to extract DG1 data")
            }
            
            // Extract raw SOD data array
            if let sod = passport.getDataGroup(DataGroupId.SOD) {
                let rawData = sod.data
                sodDataArray = rawData
                
                logger.info("🔐 SOD raw data extracted: \(rawData.count) bytes")
                addLog("🔐 SOD data array: \(sodDataArray!)")
                addLog("🔐 SOD hex string: \(rawData.map { String(format: "%02X", $0) }.joined())")
            } else {
                logger.error("❌ Failed to extract SOD data")
                addLog("❌ Failed to extract SOD data")
            }
            
            // Log completion
            addLog("✅ Passport NFC scan completed successfully")
            logger.info("✅ Passport NFC scan completed - DG1: \(self.dg1DataArray?.count ?? 0) bytes, SOD: \(self.sodDataArray?.count ?? 0) bytes")
            
        case .failure(let error):
            let errorMsg = "BAC Authentication failed: \(error.localizedDescription)"
            logger.error("❌ \(errorMsg)")
            addLog("❌ \(errorMsg)")
            errorMessage = errorMsg
        }
    }
    
    /// Helper function to add logs to the main app's log system
    private func addLog(_ message: String) {
        // This will be called from the main app's logging system
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: NSNotification.Name("PassportNFCLog"),
                object: nil,
                userInfo: ["message": message]
            )
        }
    }
}

// MARK: - Data Models
struct PassportRawData {
    let dg1DataArray: [UInt8]
    let sodDataArray: [UInt8]
    let timestamp: Date
    
    var dg1HexString: String {
        dg1DataArray.map { String(format: "%02X", $0) }.joined()
    }
    
    var sodHexString: String {
        sodDataArray.map { String(format: "%02X", $0) }.joined()
    }
    
    var dg1ByteString: String {
        "[\(dg1DataArray.map { String($0) }.joined(separator: ", "))]"
    }
    
    var sodByteString: String {
        "[\(sodDataArray.map { String($0) }.joined(separator: ", "))]"
    }
}
