//
//  GlobalAllocator.swift
//  ProveKit iOS
//
//  Created by Aditya Bisht on 19/09/25.
//

import Foundation
import os.log

// MARK: - C Functions for Rust Global Allocator
// These functions are called directly by Rust's global allocator

/// Global allocation tracking for the extern C allocator
private var globalAllocationSizes: [UnsafeMutableRawPointer: Int] = [:]
private let globalAllocationLock = NSLock()

/// Custom allocation function called by Rust global allocator
@_cdecl("my_alloc")
func my_alloc(size: Int, align: Int) -> UnsafeMutableRawPointer? {
    // Use ProveKit's hybrid memory manager if available, otherwise use system malloc
    let ptr: UnsafeMutableRawPointer?
    
    if ProveKit.shared.isInitialized {
        ptr = ProveKit.shared.customAlloc(size: size)
    } else {
        // During early initialization, use system malloc
        ptr = malloc(size)
    }
    
    // Track allocation size for deallocation
    if let ptr = ptr {
        globalAllocationLock.lock()
        globalAllocationSizes[ptr] = size
        globalAllocationLock.unlock()
    }
    
    return ptr
}

/// Custom deallocation function called by Rust global allocator
@_cdecl("my_free")
func my_free(ptr: UnsafeMutableRawPointer?, size: Int, align: Int) {
    guard let ptr = ptr else { return }
    
    // Get tracked size for proper deallocation
    globalAllocationLock.lock()
    let trackedSize = globalAllocationSizes.removeValue(forKey: ptr) ?? size
    globalAllocationLock.unlock()
    
    if ProveKit.shared.isInitialized {
        ProveKit.shared.customDealloc(ptr: ptr, size: trackedSize)
    } else {
        // During shutdown or early initialization, use system free
        free(ptr)
    }
}
