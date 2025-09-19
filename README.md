# ProveKit Demo Project

This directory contains all the files needed for your ProveKit iOS app.

## Files Created

- `ProveKitFFI/lib/libprovekit_ffi.a` - Static library (92.7 MB)
- `ProveKitFFI/include/provekit_ffi.h` - C header file
- `ProveKitFFI/module.modulemap` - Swift module map
- `ProveKit iOS/ProveKitDemoApp_Bundled.swift` - Main app file
- `ProveKit iOS/BundledFiles/` - Directory for your .nps and .toml files

## Next Steps

### 1. Create Xcode Project
1. Open Xcode
2. Create new iOS project at this location (`/Users/paradox/Desktop/projects/ProveKit iOS`)
3. Choose SwiftUI interface, minimum iOS 14.0+

### 2. Add Files to Xcode
1. Drag `ProveKitFFI` folder into Xcode (create groups)
2. Replace default ContentView.swift with `ProveKitDemoApp_Bundled.swift`
3. Add `BundledFiles` folder and ensure files are added to app target

### 3. Configure Build Settings
- **Library Search Paths**: `$(SRCROOT)/ProveKitFFI/lib`
- **Import Paths**: `$(SRCROOT)/ProveKitFFI`
- **Header Search Paths**: `$(SRCROOT)/ProveKitFFI/include`

### 4. Link Libraries
- Add `libprovekit_ffi.a` to "Link Binary With Libraries"
- Add `Security.framework` and `CoreFoundation.framework`
- Other Linker Flags: `-lprovekit_ffi`

### 5. Update Info.plist
- Merge contents of `Info.plist.template` into your app's Info.plist

## File Sizes
- Static library: ~93 MB (includes all dependencies)
- This will add ~30-50 MB to your final app size after compression

## Troubleshooting
See `XcodeProjectStructure.md` for detailed setup instructions and common issues.
