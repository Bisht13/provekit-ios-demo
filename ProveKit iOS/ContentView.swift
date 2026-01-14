//
//  ContentView.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import SwiftUI
import Foundation
import UniformTypeIdentifiers

// MARK: - Main App View
struct ProveKitDemoApp: View {
    @StateObject private var proveKit = ProveKit.shared
    @State private var selectedProver: BundledProver?
    @State private var selectedInput: BundledInput?
    @State private var proofResult: Data?
    @State private var isProving = false
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var showingResult = false
    @State private var logs: [String] = []
    @State private var showingDocumentExporter = false
    @State private var documentToExport: ProofDocument?
    @State private var showingShareSheet = false
    @State private var shareItems: [Any] = []
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 20) {
                    // Header
                    VStack {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 60))
                            .foregroundColor(.blue)
                        
                        Text("ProveKit Demo")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        
                        Text("Zero-Knowledge Proof Generation")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top)
                    
                    // Status Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: proveKit.isInitialized ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(proveKit.isInitialized ? .green : .red)
                            Text("ProveKit Status")
                                .font(.headline)
                        }
                        
                        Text(proveKit.isInitialized ? "Initialized and Ready" : "Not Initialized")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        
                        if let error = proveKit.lastError {
                            Text("Error: \(error)")
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $proveKit.useCustomAllocator) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Custom Allocator")
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text(proveKit.useCustomAllocator ? "Using Swift memory manager" : "Using system allocator")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .tint(.blue)
                    }
                    .padding()
                    .background(Color(.systemGray6))
                    .cornerRadius(12)
                    
                    // Prover Selection Section
                    VStack(alignment: .leading, spacing: 15) {
                        Text("Select Proof Prover")
                            .font(.headline)
                        
                        ForEach(Array(BundledFiles.provers.enumerated()), id: \.offset) { index, prover in
                            ProverCard(
                                prover: prover,
                                isSelected: selectedProver?.name == prover.name,
                                onSelect: {
                                    selectedProver = prover
                                    // Auto-select input if there's only one option
                                    if prover.inputFiles.count == 1 {
                                        selectedInput = prover.inputFiles.first
                                        addLog("📋 Selected prover: \(prover.name)")
                                        addLog("📝 Auto-selected input: \(prover.inputFiles.first?.name ?? "")")
                                    } else {
                                        selectedInput = nil // Reset input selection for multiple options
                                        addLog("📋 Selected prover: \(prover.name)")
                                    }
                                }
                            )
                        }
                    }
                    .padding()
                    .background(Color(.systemBackground))
                    .cornerRadius(12)
                    .shadow(radius: 2)
                    
                    // Input Selection Section (only show if multiple inputs available)
                    if let prover = selectedProver, prover.inputFiles.count > 1 {
                        VStack(alignment: .leading, spacing: 15) {
                            Text("Select Input Values")
                                .font(.headline)
                            
                            Text("Choose input values for: \(prover.name)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            
                            ForEach(Array(prover.inputFiles.enumerated()), id: \.offset) { index, input in
                                InputCard(
                                    input: input,
                                    isSelected: selectedInput?.name == input.name,
                                    onSelect: {
                                        selectedInput = input
                                        addLog("📝 Selected input: \(input.name)")
                                    }
                                )
                            }
                        }
                        .padding()
                        .background(Color(.systemBackground))
                        .cornerRadius(12)
                        .shadow(radius: 2)
                    }
                    
                    // Prove Button
                    Button(action: generateProof) {
                        HStack {
                            if isProving {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: "play.circle.fill")
                            }
                            Text(isProving ? "Generating Proof..." : "Generate Proof")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(canGenerateProof ? Color.blue : Color.gray)
                        .cornerRadius(12)
                    }
                    .disabled(!canGenerateProof || isProving)
                    
                    // Current Selection Summary
                    if let prover = selectedProver, selectedInput != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ready to Generate Proof")
                                .font(.headline)
                            
                            HStack {
                                Image(systemName: "doc.fill")
                                    .foregroundColor(.blue)
                                VStack(alignment: .leading) {
                                    Text("Prover: \(prover.name)")
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                    Text(prover.proverFile)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            
                            if let input = selectedInput {
                                HStack {
                                    Image(systemName: "doc.text.fill")
                                        .foregroundColor(.orange)
                                    VStack(alignment: .leading) {
                                        Text("Input: \(input.name)")
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                        Text(input.file)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if prover.inputFiles.count == 1 {
                                        Text("Auto-selected")
                                            .font(.caption2)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.2))
                                            .foregroundColor(.green)
                                            .cornerRadius(4)
                                    }
                                }
                            }
                        }
                        .padding()
                        .background(Color.green.opacity(0.1))
                        .cornerRadius(12)
                    }
                    
                    // Results Section
                    if proofResult != nil || !logs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Results")
                                .font(.headline)
                            
                            if let proof = proofResult {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.green)
                                        Text("Proof Generated & Saved!")
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                    }
                                    
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Size: \(formatBytes(proof.count))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        
                                        HStack {
                                            Image(systemName: "doc.fill")
                                                .foregroundColor(.blue)
                                                .font(.caption)
                                               Text("Saved as JSON file in Documents")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    
                                    HStack {
                                        Button("View Details") {
                                            showingResult = true
                                        }
                                        .font(.caption)
                                        .foregroundColor(.blue)
                                        
                                        Spacer()
                                        
                                        Button("Save to Files") {
                                            saveToFiles(proof: proof)
                                        }
                                        .font(.caption)
                                        .foregroundColor(.green)
                                        
                                        Button("Share") {
                                            shareProof(proof: proof)
                                        }
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                    }
                                }
                                .padding()
                                .background(Color.green.opacity(0.1))
                                .cornerRadius(8)
                            }
                            
                            // Logs
                            if !logs.isEmpty {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Activity Log")
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                    
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 2) {
                                            ForEach(Array(logs.enumerated()), id: \.offset) { _, log in
                                                Text(log)
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                    }
                                    .frame(maxHeight: 100)
                                    .padding(.horizontal, 8)
                                    .background(Color(.systemGray6))
                                    .cornerRadius(6)
                                }
                            }
                        }
                        .padding()
                        .background(Color(.systemBackground))
                        .cornerRadius(12)
                        .shadow(radius: 2)
                    }
                    
                    Spacer()
                }
                .padding()
            }
            .navigationTitle("")
            .navigationBarHidden(true)
        }
        .onAppear {
            initializeProveKit()
        }
        .alert("Error", isPresented: $showingError) {
            Button("OK") { }
        } message: {
            Text(errorMessage)
        }
        .sheet(isPresented: $showingResult) {
            ProofResultView(proofData: proofResult, prover: selectedProver, input: selectedInput)
        }
        .fileExporter(
            isPresented: $showingDocumentExporter,
            document: documentToExport,
            contentType: UTType.json,
            defaultFilename: documentToExport?.filename ?? "proof.json"
        ) { result in
            switch result {
            case .success(let url):
                addLog("💾 Proof exported successfully to: \(url.lastPathComponent)")
            case .failure(let error):
                addLog("❌ Export failed: \(error.localizedDescription)")
                showError("Export failed: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            ActivityViewController(activityItems: shareItems)
        }
    }
    
    private var canGenerateProof: Bool {
        proveKit.isInitialized && selectedProver != nil && selectedInput != nil
    }
    
    private func initializeProveKit() {
        addLog("Initializing ProveKit...")
        proveKit.initialize()
        if proveKit.isInitialized {
            addLog("✅ ProveKit initialized successfully")
            addLog("📦 Found \(BundledFiles.provers.count) bundled prover(s)")
        } else {
            addLog("❌ ProveKit initialization failed")
        }
    }
    
    private func generateProof() {
        guard let prover = selectedProver,
              let input = selectedInput else { return }
        
        isProving = true
        proofResult = nil
        addLog("🔄 Starting proof generation...")
        
        Task {
            do {
                let startTime = Date()
                
                // Get paths to bundled files
                let proverPath = try BundleFileManager.getBundledFilePath(prover.proverFile)
                let inputPath = try BundleFileManager.getBundledFilePath(input.file)

                print("proverPath: \(proverPath)")
                print("inputPath: \(inputPath)")
                
                let proof = try proveKit.prove(
                    proverPath: proverPath,
                    inputPath: inputPath
                )
                let duration = Date().timeIntervalSince(startTime)
                
                // Save proof to file
                let savedPath = try saveProofToFile(proof: proof, proverName: prover.name, inputName: input.name)
                
                await MainActor.run {
                    proofResult = proof
                    isProving = false
                    addLog("✅ Proof generated successfully in \(String(format: "%.2f", duration))s")
                    addLog("💾 Saved as: \(savedPath)")
                }
            } catch {
                await MainActor.run {
                    isProving = false
                    showError("Proof generation failed: \(error.localizedDescription)")
                    addLog("❌ Proof generation failed: \(error.localizedDescription)")
                }
            }
        }
    }
    
    private func saveProofToFile(proof: Data, proverName: String, inputName: String) throws -> String {
        // Get the Documents directory
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        
        // Create a filename with timestamp for JSON proof
        let timestamp = DateFormatter.fileNameFormatter.string(from: Date())
        let filename = "\(proverName)_\(inputName)_\(timestamp).json"
        let fileURL = documentsPath.appendingPathComponent(filename)
        
        // Write the JSON proof data to file
        try proof.write(to: fileURL)
        
        // Return the relative path for display
        return filename
    }
    
    private func saveToFiles(proof: Data) {
        guard let prover = selectedProver, let input = selectedInput else { return }
        
        let timestamp = DateFormatter.fileNameFormatter.string(from: Date())
        let filename = "\(prover.name)_\(input.name)_\(timestamp).json"
        
        // Create a temporary file
        let tempDir = FileManager.default.temporaryDirectory
        let tempFileURL = tempDir.appendingPathComponent(filename)
        
        do {
            try proof.write(to: tempFileURL)
            documentToExport = ProofDocument(data: proof, filename: filename)
            showingDocumentExporter = true
            addLog("📤 Opening file picker for \(filename)")
        } catch {
            showError("Failed to prepare file for export: \(error.localizedDescription)")
        }
    }
    
    private func shareProof(proof: Data) {
        guard let prover = selectedProver, let input = selectedInput else { return }
        
        let timestamp = DateFormatter.fileNameFormatter.string(from: Date())
        let filename = "\(prover.name)_\(input.name)_\(timestamp).json"
        
        // Create a temporary file for sharing
        let tempDir = FileManager.default.temporaryDirectory
        let tempFileURL = tempDir.appendingPathComponent(filename)
        
        do {
            try proof.write(to: tempFileURL)
            shareItems = [tempFileURL]
            showingShareSheet = true
            addLog("📤 Opening share sheet for \(filename)")
        } catch {
            showError("Failed to prepare file for sharing: \(error.localizedDescription)")
        }
    }
    
    private func showError(_ message: String) {
        errorMessage = message
        showingError = true
    }
    
    private func addLog(_ message: String) {
        let timestamp = DateFormatter.timeFormatter.string(from: Date())
        logs.append("[\(timestamp)] \(message)")
        
        // Keep only last 20 logs
        if logs.count > 20 {
            logs.removeFirst(logs.count - 20)
        }
    }
    
    private func formatBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - Prover Card View
struct ProverCard: View {
    let prover: BundledProver
    let isSelected: Bool
    let onSelect: () -> Void
    
    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(prover.name)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                        
                        Text(prover.description)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    
                    Spacer()
                    
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.blue)
                    } else {
                        Image(systemName: "circle")
                            .foregroundColor(.gray)
                    }
                }
                
                VStack(spacing: 4) {
                    HStack {
                        Image(systemName: "doc.fill")
                            .font(.caption)
                            .foregroundColor(.blue)
                        Text(prover.proverFile)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        if prover.inputFiles.count > 1 {
                            Text("\(prover.inputFiles.count) input options")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    // Show input file info if there's only one
                    if prover.inputFiles.count == 1, let input = prover.inputFiles.first {
                        HStack {
                            Image(systemName: "doc.text.fill")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Text(input.file)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("Auto-selected")
                                .font(.caption2)
                                .foregroundColor(.green)
                        }
                    }
                }
            }
            .padding()
            .background(isSelected ? Color.blue.opacity(0.1) : Color(.systemGray6))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Input Card View
struct InputCard: View {
    let input: BundledInput
    let isSelected: Bool
    let onSelect: () -> Void
    
    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(input.name)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                        
                        Text(input.description)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    
                    Spacer()
                    
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.orange)
                    } else {
                        Image(systemName: "circle")
                            .foregroundColor(.gray)
                    }
                }
                
                HStack {
                    Image(systemName: "doc.text.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text(input.file)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
            .padding()
            .background(isSelected ? Color.orange.opacity(0.1) : Color(.systemGray6))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.orange : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Proof Result View
struct ProofResultView: View {
    let proofData: Data?
    let prover: BundledProver?
    let input: BundledInput?
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let data = proofData {
                        // Proof Configuration
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Proof Configuration")
                                .font(.headline)
                            
                            if let prover = prover {
                                InfoRow(label: "Prover", value: prover.name)
                                InfoRow(label: "Prover File", value: prover.proverFile)
                            }
                            
                            if let input = input {
                                InfoRow(label: "Input", value: input.name)
                                InfoRow(label: "Input File", value: input.file)
                            }
                        }
                        
                        // Proof Information
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Proof Information")
                                .font(.headline)
                            
                                   InfoRow(label: "Size", value: formatBytes(data.count))
                                   InfoRow(label: "Format", value: "JSON")
                                   InfoRow(label: "Generated", value: DateFormatter.fullFormatter.string(from: Date()))
                                   InfoRow(label: "Saved to", value: "Documents folder as JSON file")
                        }
                        
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Proof Data (JSON)")
                                .font(.headline)
                            
                            ScrollView(showsIndicators: true) {
                                Text(String(data: data, encoding: .utf8) ?? "Invalid JSON data")
                                    .font(.system(.caption, design: .monospaced))
                                    .padding()
                                    .background(Color(.systemGray6))
                                    .cornerRadius(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 200)
                        }
                        
                        Button("Save to Files") {
                            saveProofToFiles()
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                }
                .padding()
            }
            .navigationTitle("Proof Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
    
    private func saveProofToFiles() {
        guard let data = proofData else { return }
        
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let timestamp = Int(Date().timeIntervalSince1970)
        let proverName = prover?.name.replacingOccurrences(of: " ", with: "_") ?? "proof"
        let inputName = input?.name.replacingOccurrences(of: " ", with: "_") ?? "input"
            let fileName = "\(proverName)_\(inputName)_\(timestamp).json"
        let proofURL = documentsPath.appendingPathComponent(fileName)
        
        do {
            try data.write(to: proofURL)
            // In a real app, you might want to show a success message or share the file
        } catch {
            // Handle error
        }
    }
    
    private func formatBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - Helper Views
struct InfoRow: View {
    let label: String
    let value: String
    
    var body: some View {
        HStack {
            Text(label)
                .fontWeight(.medium)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Extensions
extension DateFormatter {
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()
    
    static let fullFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()
    
    static let fileNameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()
}

// MARK: - Document Types
struct ProofDocument: FileDocument {
    static var readableContentTypes: [UTType] = [UTType.json]
    
    var data: Data
    var filename: String
    
    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
    }
    
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
        self.filename = "proof.json"
    }
    
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Activity View Controller for Sharing
struct ActivityViewController: UIViewControllerRepresentable {
    let activityItems: [Any]
    
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        return controller
    }
    
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - ContentView alias for main app
struct ContentView: View {
    var body: some View {
        ProveKitDemoApp()
    }
}
