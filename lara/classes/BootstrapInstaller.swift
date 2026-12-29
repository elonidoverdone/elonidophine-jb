//
//  BootstrapInstaller.swift
//  lara
//
//  Installs bootstrap + Sileo via VFS write primitives.
//  Uses zip format (extractable with built-in iOS APIs).
//

import Foundation
import Compression

struct BootstrapResult {
    let success: Bool
    let error: String?
}

class BootstrapInstaller {

    // Procursus bootstrap repackaged as zip (from our public release)
    // Use API URL which handles redirects better on iOS
    static let bootstrapURL = "https://api.github.com/repos/elonidoverdone/elonidophine-jb/releases/assets/961051062"
    // Sileo 2.5.1 arm64 — bundled as Sileo.app.zip in app resources
    static let sileoDebURL = "" // unused, Sileo extracted from bundle

    static let bootstrapPath = "/var/jb"
    static let jbBase = "/var/containers/Bundle/.jb"

    private static var isRunning = false

    static func install(mgr: laramgr) -> BootstrapResult {
        guard !isRunning else {
            log("Bootstrap already in progress, skipping duplicate call")
            return BootstrapResult(success: true, error: nil)
        }
        isRunning = true
        defer { isRunning = false }
        log("Bootstrap installer starting")

        guard mgr.dsready else {
            return BootstrapResult(success: false, error: "Kernel exploit not ready")
        }
        guard mgr.vfsready else {
            return BootstrapResult(success: false, error: "VFS not initialized")
        }
        guard mgr.sbxready else {
            return BootstrapResult(success: false, error: "Sandbox not escaped")
        }

        // Check if already installed
        if fileExists(mgr: mgr, path: "\(bootstrapPath)/usr/bin/dpkg") {
            log("Bootstrap already installed")
            if fileExists(mgr: mgr, path: "\(bootstrapPath)/Applications/Sileo.app/Sileo") {
                log("Sileo already installed!")
                return BootstrapResult(success: true, error: nil)
            }
            return installSileo(mgr: mgr)
        }

        // 1. Download bootstrap zip
        log("Downloading bootstrap...")
        guard let zipPath = downloadFile(url: bootstrapURL, name: "bootstrap.zip") else {
            return BootstrapResult(success: false, error: "Failed to download bootstrap")
        }

        // 2. Create /var/jb directory structure via POSIX (sandbox is escaped)
        log("Creating bootstrap directories...")
        try? FileManager.default.createDirectory(atPath: jbBase, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(jbBase)/.bootstrap_marker", contents: Data("elonidophine\n".utf8))

        // 3. Extract zip in app container then copy via VFS
        log("Extracting bootstrap locally...")
        let extractDir = NSTemporaryDirectory() + "bootstrap_extract"
        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.createDirectory(atPath: extractDir, withIntermediateDirectories: true)

        let extractOK = extractZip(zipPath: zipPath, to: extractDir)
        guard extractOK else {
            return BootstrapResult(success: false, error: "Failed to extract bootstrap zip")
        }

        // 4. Copy extracted files to device via POSIX (sandbox escaped)
        // Bootstrap zip entries start with ./var/jb/ — use that as the copy root
        let bootstrapRoot = extractDir + "/var/jb"
        let actualRoot = FileManager.default.fileExists(atPath: bootstrapRoot) ? bootstrapRoot : extractDir
        log("Copying bootstrap to device (root=\(actualRoot == bootstrapRoot ? "var/jb" : "direct"))...")
        let copyCount = copyTreePOSIX(localRoot: actualRoot, remotePath: jbBase)
        log("Copied \(copyCount) files")

        if copyCount == 0 {
            return BootstrapResult(success: false, error: "No files copied to device")
        }

        // 5. Create /var/jb symlink
        log("Creating /var/jb symlink...")
        try? FileManager.default.removeItem(atPath: bootstrapPath)
        try? FileManager.default.createSymbolicLink(atPath: bootstrapPath, withDestinationPath: jbBase)

        // 6. Install Sileo
        let sileoResult = installSileo(mgr: mgr)

        // 7. Cleanup
        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.removeItem(atPath: zipPath)

        log("Bootstrap installation complete!")
        return sileoResult
    }

    // MARK: - Sileo Install

    private static func installSileo(mgr: laramgr) -> BootstrapResult {
        log("Installing Sileo from bundle...")

        // Extract Sileo.app.zip from app bundle
        guard let zipURL = Bundle.main.url(forResource: "Sileo.app", withExtension: "zip") else {
            log("ERROR: Sileo.app.zip not found in bundle")
            return BootstrapResult(success: false, error: "Sileo.app.zip not in bundle")
        }

        guard let zipData = try? Data(contentsOf: zipURL) else {
            log("ERROR: Failed to read Sileo.app.zip")
            return BootstrapResult(success: false, error: "Failed to read Sileo zip")
        }
        log("Sileo.app.zip: \(zipData.count) bytes")

        let extractDir = NSTemporaryDirectory() + "sileo_extract"
        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.createDirectory(atPath: extractDir, withIntermediateDirectories: true)

        guard parseAndExtractZip(data: zipData, to: extractDir) else {
            return BootstrapResult(success: false, error: "Failed to extract Sileo zip")
        }

        // Find Sileo.app — may be at root or nested
        var sileoAppLocal = extractDir + "/Sileo.app"
        if !FileManager.default.fileExists(atPath: sileoAppLocal) {
            // Search for it recursively
            if let enumerator = FileManager.default.enumerator(atPath: extractDir) {
                while let item = enumerator.nextObject() as? String {
                    if item.hasSuffix("Sileo.app") || item.hasSuffix("Sileo.app/") {
                        let candidate = (extractDir as NSString).appendingPathComponent(item)
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue {
                            sileoAppLocal = candidate
                            log("Found Sileo.app at: \(item)")
                            break
                        }
                    }
                }
            }
        }
        guard FileManager.default.fileExists(atPath: sileoAppLocal) else {
            // List what we got
            if let items = try? FileManager.default.contentsOfDirectory(atPath: extractDir) {
                log("ERROR: Sileo.app not found. extractDir contains: \(items.prefix(10))")
            }
            return BootstrapResult(success: false, error: "Sileo.app not in zip")
        }

        log("Copying Sileo.app to \(jbBase)/Applications/...")
        let count = copyTreePOSIX(localRoot: sileoAppLocal, remotePath: "\(jbBase)/Applications/Sileo.app")
        log("Sileo: copied \(count) files")

        // Register Sileo via LSApplicationWorkspace (no uicache binary needed)
        let sileoPath = "\(jbBase)/Applications/Sileo.app"
        log("Registering Sileo via LSApplicationWorkspace...")
        registerAppAtPath(sileoPath)

        // Also try uicache binary if present
        let uicachePath = "\(jbBase)/usr/bin/uicache"
        if FileManager.default.fileExists(atPath: uicachePath) {
            log("Also running uicache...")
            var pid: pid_t = 0
            let args: [String] = [uicachePath, "-p", sileoPath]
            let cArgs = args.map { strdup($0) } + [nil]
            let rc = posix_spawn(&pid, uicachePath, nil, nil, cArgs, nil)
            cArgs.forEach { free($0) }
            if rc == 0 {
                var status: Int32 = 0
                waitpid(pid, &status, 0)
                log("uicache exit: \(status)")
            }
        }

        try? FileManager.default.removeItem(atPath: extractDir)
        return BootstrapResult(success: true, error: nil)
    }

    // MARK: - App Registration

    private static func registerAppAtPath(_ path: String) {
        guard let wsClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            log("LSApplicationWorkspace not available")
            return
        }
        let defaultWSSel = NSSelectorFromString("defaultWorkspace")
        guard wsClass.responds(to: defaultWSSel),
              let wsObj = wsClass.perform(defaultWSSel)?.takeUnretainedValue() as? NSObject else {
            log("Could not get defaultWorkspace")
            return
        }
        let url = URL(fileURLWithPath: path) as NSURL

        // unregisterApplication:
        let unregSel = NSSelectorFromString("unregisterApplication:")
        if wsObj.responds(to: unregSel) {
            _ = wsObj.perform(unregSel, with: url)
            log("unregisterApplication done")
        }

        // installApplication:withOptions:
        let installSel = NSSelectorFromString("installApplication:withOptions:")
        if wsObj.responds(to: installSel) {
            let opts = NSDictionary()
            _ = wsObj.perform(installSel, with: url, with: opts)
            log("installApplication done")
        }

        log("App registration attempted for \(path)")
    }

    // MARK: - Zip Extraction (uses built-in Foundation)

    private static func extractZip(zipPath: String, to destDir: String) -> Bool {
        let zipURL = URL(fileURLWithPath: zipPath)
        let destURL = URL(fileURLWithPath: destDir)

        do {
            // Use Process on macOS or manual extraction
            // On iOS, use SSZipArchive or manual DEFLATE
            // For now we do a simple unzip using FileManager
            let fm = FileManager.default
            let tempDir = destDir + "_unzip"
            try? fm.removeItem(atPath: tempDir)
            try fm.createDirectory(atPath: tempDir, withIntermediateDirectories: true)

            // iOS has no built-in unzip API, so we implement a minimal one
            guard let zipData = try? Data(contentsOf: zipURL) else {
                log("Failed to read zip file")
                return false
            }

            // Parse zip file (minimal implementation)
            let result = parseAndExtractZip(data: zipData, to: destDir)
            log("Zip extraction: \(result ? "success" : "failed")")
            return result
        } catch {
            log("Zip extraction error: \(error)")
            return false
        }
    }

    private static func parseAndExtractZip(data: Data, to destDir: String) -> Bool {
        let fm = FileManager.default
        var offset = 0
        var fileCount = 0

        while offset + 30 <= data.count {
            // Local file header signature = 0x04034b50
            let sig = data[offset..<offset+4].withUnsafeBytes { $0.load(as: UInt32.self) }
            guard sig == 0x04034b50 else { break }

            let compressionMethod = data[offset+8..<offset+10].withUnsafeBytes { $0.load(as: UInt16.self) }
            let compressedSize = Int(data[offset+18..<offset+22].withUnsafeBytes { $0.load(as: UInt32.self) })
            let uncompressedSize = Int(data[offset+22..<offset+26].withUnsafeBytes { $0.load(as: UInt32.self) })
            let nameLen = Int(data[offset+26..<offset+28].withUnsafeBytes { $0.load(as: UInt16.self) })
            let extraLen = Int(data[offset+28..<offset+30].withUnsafeBytes { $0.load(as: UInt16.self) })

            let nameStart = offset + 30
            guard nameStart + nameLen <= data.count else { break }
            let name = (String(data: data[nameStart..<nameStart+nameLen], encoding: .utf8) ?? "").replacingOccurrences(of: "\\", with: "/")

            let dataStart = nameStart + nameLen + extraLen
            guard dataStart + compressedSize <= data.count else { break }

            let fullPath = (destDir as NSString).appendingPathComponent(name)

            if name.hasSuffix("/") {
                try? fm.createDirectory(atPath: fullPath, withIntermediateDirectories: true)
            } else {
                let parentDir = (fullPath as NSString).deletingLastPathComponent
                try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)

                let compressedData = data[dataStart..<dataStart+compressedSize]

                if compressionMethod == 0 {
                    // Stored
                    fm.createFile(atPath: fullPath, contents: Data(compressedData))
                } else if compressionMethod == 8 {
                    // Deflate
                    if let decompressed = decompressDeflate(Data(compressedData), expectedSize: uncompressedSize) {
                        fm.createFile(atPath: fullPath, contents: decompressed)
                    } else {
                        log("Failed to decompress: \(name)")
                    }
                }
                fileCount += 1
            }

            offset = dataStart + compressedSize
        }

        log("Extracted \(fileCount) files from zip")
        return fileCount > 0
    }

    private static func decompressDeflate(_ input: Data, expectedSize: Int) -> Data? {
        var output = Data(count: expectedSize)
        let result = output.withUnsafeMutableBytes { outBuf -> Int in
            input.withUnsafeBytes { inBuf -> Int in
                guard let inPtr = inBuf.baseAddress, let outPtr = outBuf.baseAddress else { return 0 }
                return compression_decode_buffer(
                    outPtr.assumingMemoryBound(to: UInt8.self), expectedSize,
                    inPtr.assumingMemoryBound(to: UInt8.self), input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard result > 0 else { return nil }
        output.count = result
        return output
    }

    // MARK: - Deb Extraction

    private static func extractDeb(debPath: String, to destDir: String) {
        guard let debData = try? Data(contentsOf: URL(fileURLWithPath: debPath)) else {
            log("Failed to read deb file")
            return
        }

        guard debData.count > 8 else {
            log("Deb file too small: \(debData.count) bytes")
            return
        }
        let arMagic = String(data: debData[0..<8], encoding: .ascii)
        guard arMagic == "!<arch>\n" else {
            log("Not a valid ar archive (magic: \(Array(debData.prefix(8))))")
            return
        }

        var pos = 8
        while pos + 60 <= debData.count {
            let nameData = debData[pos..<pos+16]
            let name = String(data: nameData, encoding: .ascii)?.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "/"))) ?? ""
            let sizeStr = String(data: debData[pos+48..<pos+58], encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "0"
            let size = Int(sizeStr) ?? 0

            pos += 60
            if name.hasPrefix("data.tar") {
                log("Found \(name) in deb (\(size) bytes)")
                let memberData = debData[pos..<pos+size]

                var tarData: Data
                if name.hasSuffix(".gz") || name.hasSuffix(".xz") || name.hasSuffix(".zst") {
                    if name.hasSuffix(".gz"), let decompressed = decompressGzip(Data(memberData)) {
                        tarData = decompressed
                    } else if name.hasSuffix(".xz"), let decompressed = decompressXZ(Data(memberData)) {
                        tarData = decompressed
                    } else {
                        log("Cannot decompress \(name) — unsupported format")
                        pos += size; if pos % 2 != 0 { pos += 1 }; continue
                    }
                } else {
                    tarData = Data(memberData)
                }

                log("Extracting tar (\(tarData.count) bytes)...")
                let count = extractTar(data: tarData, to: destDir)
                log("Extracted \(count) files from data.tar")
                return
            }
            pos += size
            if pos % 2 != 0 { pos += 1 }
        }
        log("No data.tar found in deb")
    }

    private static func extractTar(data: Data, to destDir: String) -> Int {
        let fm = FileManager.default
        var offset = 0
        var count = 0

        while offset + 512 <= data.count {
            let header = data[offset..<offset+512]
            // Check for empty block (end of archive)
            if header.allSatisfy({ $0 == 0 }) { break }

            guard let name = String(data: header[0..<100], encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) else { break }
            if name.isEmpty { break }

            let typeFlag = header[156]
            let sizeOctal = String(data: header[124..<135], encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: " \0")) ?? "0"
            let size = Int(sizeOctal, radix: 8) ?? 0

            // Check for GNU long name extension
            var realName = name
            if typeFlag == 0x4C /* 'L' */ {
                // Next block(s) contain the real filename
                let nameBlocks = (size + 511) / 512
                if offset + 512 + size <= data.count {
                    realName = String(data: data[offset+512..<offset+512+size], encoding: .utf8)?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? name
                }
                offset += 512 + nameBlocks * 512
                // Re-read the actual file header
                if offset + 512 > data.count { break }
                let realHeader = data[offset..<offset+512]
                let realTypeFlag = realHeader[156]
                let realSizeOctal = String(data: realHeader[124..<135], encoding: .ascii)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \0")) ?? "0"
                let realSize = Int(realSizeOctal, radix: 8) ?? 0

                let fullPath = (destDir as NSString).appendingPathComponent(realName)
                if realTypeFlag == 0x35 || realName.hasSuffix("/") { /* '5' = directory */
                    try? fm.createDirectory(atPath: fullPath, withIntermediateDirectories: true)
                } else {
                    let parentDir = (fullPath as NSString).deletingLastPathComponent
                    try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                    if realSize > 0, offset + 512 + realSize <= data.count {
                        let fileData = data[offset+512..<offset+512+realSize]
                        fm.createFile(atPath: fullPath, contents: Data(fileData))
                    } else {
                        fm.createFile(atPath: fullPath, contents: Data())
                    }
                    count += 1
                }
                let blocks = (realSize + 511) / 512
                offset += 512 + blocks * 512
                continue
            }

            // Check for prefix (ustar format)
            let prefix = String(data: header[345..<500], encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            if !prefix.isEmpty {
                realName = prefix + "/" + name
            }

            let fullPath = (destDir as NSString).appendingPathComponent(realName)

            if typeFlag == 0x35 || typeFlag == 0x30 && realName.hasSuffix("/") || typeFlag == 0 && realName.hasSuffix("/") { /* directory */
                try? fm.createDirectory(atPath: fullPath, withIntermediateDirectories: true)
            } else if typeFlag == 0x32 { /* symlink */
                let linkTarget = String(data: header[157..<257], encoding: .ascii)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
                let parentDir = (fullPath as NSString).deletingLastPathComponent
                try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                try? fm.createSymbolicLink(atPath: fullPath, withDestinationPath: linkTarget)
                count += 1
            } else { /* regular file */
                let parentDir = (fullPath as NSString).deletingLastPathComponent
                try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                if size > 0, offset + 512 + size <= data.count {
                    let fileData = data[offset+512..<offset+512+size]
                    fm.createFile(atPath: fullPath, contents: Data(fileData))
                } else {
                    fm.createFile(atPath: fullPath, contents: Data())
                }
                count += 1
            }

            let blocks = (size + 511) / 512
            offset += 512 + blocks * 512
        }
        return count
    }

    private static func decompressXZ(_ input: Data) -> Data? {
        // XZ format: magic bytes fd 37 7a 58 5a 00
        guard input.count > 12,
              input[0] == 0xFD, input[1] == 0x37, input[2] == 0x7A,
              input[3] == 0x58, input[4] == 0x5A, input[5] == 0x00 else {
            log("Not a valid XZ file")
            return nil
        }

        // XZ contains LZMA2 stream. Apple's COMPRESSION_LZMA handles raw LZMA.
        // We need to skip the XZ header/footer and find the LZMA2 stream.
        // Simpler approach: try progressively larger buffers with COMPRESSION_LZMA
        let rawData = input

        // Try multiple buffer sizes since we don't know uncompressed size
        for multiplier in [4, 8, 16, 32, 64] {
            let expectedSize = rawData.count * multiplier
            var output = Data(count: expectedSize)
            let result = output.withUnsafeMutableBytes { outBuf -> Int in
                rawData.withUnsafeBytes { inBuf -> Int in
                    guard let inPtr = inBuf.baseAddress, let outPtr = outBuf.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        outPtr.assumingMemoryBound(to: UInt8.self), expectedSize,
                        inPtr.assumingMemoryBound(to: UInt8.self), rawData.count,
                        nil,
                        COMPRESSION_LZMA
                    )
                }
            }
            if result > 0 && result < expectedSize {
                output.count = result
                log("XZ decompressed: \(input.count) -> \(result) bytes")
                return output
            }
        }

        log("XZ decompression failed with all buffer sizes")
        return nil
    }

    private static func decompressGzip(_ input: Data) -> Data? {
        guard input.count > 10, input[0] == 0x1f, input[1] == 0x8b else { return nil }
        // Skip gzip header to get raw deflate stream
        var headerEnd = 10
        let flags = input[3]
        if flags & 0x04 != 0 { // FEXTRA
            guard headerEnd + 2 <= input.count else { return nil }
            let xlen = Int(input[headerEnd]) | (Int(input[headerEnd+1]) << 8)
            headerEnd += 2 + xlen
        }
        if flags & 0x08 != 0 { // FNAME
            while headerEnd < input.count && input[headerEnd] != 0 { headerEnd += 1 }
            headerEnd += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while headerEnd < input.count && input[headerEnd] != 0 { headerEnd += 1 }
            headerEnd += 1
        }
        if flags & 0x02 != 0 { headerEnd += 2 } // FHCRC

        let deflateData = input[headerEnd..<input.count-8]
        // Get uncompressed size from last 4 bytes
        let usize = Int(input[input.count-4]) | (Int(input[input.count-3]) << 8) |
                     (Int(input[input.count-2]) << 16) | (Int(input[input.count-1]) << 24)
        let expectedSize = usize > 0 ? usize : deflateData.count * 4

        var output = Data(count: expectedSize)
        let result = output.withUnsafeMutableBytes { outBuf -> Int in
            deflateData.withUnsafeBytes { inBuf -> Int in
                guard let inPtr = inBuf.baseAddress, let outPtr = outBuf.baseAddress else { return 0 }
                return compression_decode_buffer(
                    outPtr.assumingMemoryBound(to: UInt8.self), expectedSize,
                    inPtr.assumingMemoryBound(to: UInt8.self), deflateData.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard result > 0 else { return nil }
        output.count = result
        return output
    }

    // MARK: - POSIX Copy Tree (uses FileManager after sandbox escape)

    @discardableResult
    private static func copyTreePOSIX(localRoot: String, remotePath: String) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: remotePath, withIntermediateDirectories: true)
        guard let enumerator = fm.enumerator(atPath: localRoot) else { return 0 }

        var count = 0
        while let relativePath = enumerator.nextObject() as? String {
            let localFile = (localRoot as NSString).appendingPathComponent(relativePath)
            let remoteFile = (remotePath as NSString).appendingPathComponent(relativePath)

            var isDir: ObjCBool = false
            fm.fileExists(atPath: localFile, isDirectory: &isDir)

            if isDir.boolValue {
                try? fm.createDirectory(atPath: remoteFile, withIntermediateDirectories: true)
            } else if let data = fm.contents(atPath: localFile) {
                let parentDir = (remoteFile as NSString).deletingLastPathComponent
                try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                fm.createFile(atPath: remoteFile, contents: data)
                count += 1
                if count % 200 == 0 {
                    log("Progress: \(count) files copied...")
                }
            }
        }
        return count
    }

    // MARK: - Helpers

    private static func fileExists(mgr: laramgr, path: String) -> Bool {
        return FileManager.default.fileExists(atPath: path)
    }

    private static func downloadFile(url urlString: String, name: String) -> String? {
        log("Downloading: \(name)")
        guard let url = URL(string: urlString) else { return nil }

        let destDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let destPath = destDir.appendingPathComponent(name)

        let semaphore = DispatchSemaphore(value: 0)
        var resultPath: String?

        var request = URLRequest(url: url)
        // GitHub API requires Accept header for binary download
        if urlString.contains("api.github.com") {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        }
        let task = URLSession.shared.downloadTask(with: request) { tempURL, response, error in
            defer { semaphore.signal() }
            guard let tempURL = tempURL, error == nil else {
                log("Download failed: \(error?.localizedDescription ?? "unknown")")
                return
            }
            do {
                if FileManager.default.fileExists(atPath: destPath.path) {
                    try FileManager.default.removeItem(at: destPath)
                }
                try FileManager.default.moveItem(at: tempURL, to: destPath)
                resultPath = destPath.path
                let size = (try? FileManager.default.attributesOfItem(atPath: destPath.path)[.size] as? Int) ?? 0
                log("Downloaded: \(name) (\(size) bytes)")
                // Verify it's actually a zip (not an HTML error page)
                if name.hasSuffix(".zip"), let check = try? Data(contentsOf: destPath, options: .mappedIfSafe) {
                    if check.count < 4 || check[0] != 0x50 || check[1] != 0x4B {
                        log("ERROR: Downloaded file is not a valid zip (got HTML?). First bytes: \(Array(check.prefix(16)))")
                        try? FileManager.default.removeItem(at: destPath)
                        return
                    }
                }
            } catch {
                log("Save failed: \(error)")
            }
        }
        task.resume()
        semaphore.wait()
        return resultPath
    }

    private static func log(_ msg: String) {
        let formatted = "[bootstrap] \(msg)"
        print(formatted)
        fflush(stdout)
        DispatchQueue.main.async {
            laramgr.shared.logmsg(formatted)
        }
    }
}
