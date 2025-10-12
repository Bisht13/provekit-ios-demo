//
//  BundledFiles.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation

// MARK: - Bundled File Configuration
struct BundledFiles {
    static let provers = [
        BundledProver(
            name: "Age Check (18+)",
            description: "Prove you're over 18 without revealing your exact age",
            proverFile: "complete_age_check.pkp",
            inputFiles: [
                BundledInput(name: "Default Input", file: "Prover.toml", description: "Input values for age verification")
            ]
        )
        // Add more provers here as needed
    ]
}

struct BundledProver {
    let name: String
    let description: String
    let proverFile: String
    let inputFiles: [BundledInput]
}

struct BundledInput {
    let name: String
    let file: String
    let description: String
}
