//
//  BundledFiles.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation

// MARK: - Bundled File Configuration
struct BundledFiles {
    static let schemes = [
        BundledScheme(
            name: "Age Check (18+)",
            description: "Prove you're over 18 without revealing your exact age",
            schemeFile: "complete_age_check.nps",
            inputFiles: [
                BundledInput(name: "Default Input", file: "Prover.toml", description: "Input values for age verification")
            ]
        )
        // Add more schemes here as needed
    ]
}

struct BundledScheme {
    let name: String
    let description: String
    let schemeFile: String
    let inputFiles: [BundledInput]
}

struct BundledInput {
    let name: String
    let file: String
    let description: String
}
