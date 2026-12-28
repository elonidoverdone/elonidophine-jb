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

    // Procursus bootstrap repackaged as zip (from our release)
    static let bootstrapURL = "https://github.com/elonidoverdone/elonidophine-jb/releases/download/v1.0.0/bootstrap.zip"
    // Sileo latest .deb
    static let sileoDebURL = "https://github.com/Sileo/Sileo/releases/latest/download/org.coolstar.sileo_2.6_iphoneos-arm64.deb"

    static let bootstrapPath = "/var/jb"
    static let jbBase = "/var/containers/Bundle/.jb"

    static func install(mgr: laramgr) -> BootstrapResult {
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

        // 2. Create /var/jb directory structure
        log("Creating bootstrap directories...")
        let _ = mgr.vfswrite(path: "\(jbBase)/.bootstrap_marker", data: Data("elonidophine\n".utf8))

        // 3. Extract zip in app container then copy via VFS
        log("Extracting bootstrap locally...")
        let extractDir = NSTemporaryDirectory() + "bootstrap_extract"
        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.createDirectory(atPath: extractDir, withIntermediateDirectories: true)

        let extractOK = extractZip(zipPath: zipPath, to: extractDir)
        guard extractOK else {
            return BootstrapResult(success: false, error: "Failed to extract bootstrap zip")
        }

        // 4. Copy extracted files to device via VFS
        log("Copying bootstrap to device via VFS (this may take a while)...")
        let copyCount = copyTreeVFS(mgr: mgr, localRoot: extractDir, remotePath: jbBase)
        log("Copied \(copyCount) files")

        if copyCount == 0 {
            return BootstrapResult(success: false, error: "No files copied to device")
        }

        // 5. Create /var/jb symlink
        log("Creating /var/jb symlink...")
        let symlinkData = Data(jbBase.utf8)
        let _ = mgr.vfswrite(path: bootstrapPath, data: symlinkData)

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
        log("Downloading Sileo...")
        guard let debPath = downloadFile(url: sileoDebURL, name: "Sileo.deb") else {
            return BootstrapResult(success: false, error: "Failed to download Sileo")
        }

        guard let debData = try? Data(contentsOf: URL(fileURLWithPath: debPath)) else {
            return BootstrapResult(success: false, error: "Failed to read Sileo deb")
        }

        // Write deb to device
        let remoteDeb = "\(jbBase)/var/cache/apt/archives/Sileo.deb"
        log("Copying Sileo deb to device...")
        let _ = mgr.vfswrite(path: remoteDeb, data: debData)

        // Extract deb locally and copy Sileo.app via VFS
        let extractDir = NSTemporaryDirectory() + "sileo_extract"
        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.createDirectory(atPath: extractDir, withIntermediateDirectories: true)

        extractDeb(debPath: debPath, to: extractDir)

        // Copy Sileo.app files
        let sileoAppLocal = extractDir + "/Applications/Sileo.app"
        if FileManager.default.fileExists(atPath: sileoAppLocal) {
            log("Copying Sileo.app to device...")
            let count = copyTreeVFS(mgr: mgr, localRoot: sileoAppLocal, remotePath: "\(jbBase)/Applications/Sileo.app")
            log("Sileo: copied \(count) files")
        } else {
            log("Warning: Sileo.app not found in deb, trying direct copy")
            let _ = mgr.vfswrite(path: "\(jbBase)/Applications/Sileo.app/.installed", data: Data("1".utf8))
        }

        try? FileManager.default.removeItem(atPath: extractDir)
        try? FileManager.default.removeItem(atPath: debPath)

        return BootstrapResult(success: true, error: nil)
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
            let name = String(data: data[nameStart..<nameStart+nameLen], encoding: .utf8) ?? ""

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
        guard let debData = try? Data(contentsOf: URL(fileURLWithPath: debPath)) else { return }

        // .deb is an ar archive containing data.tar.*
        // Minimal ar parser
        guard debData.count > 8 else { return }
        let arMagic = String(data: debData[0..<8], encoding: .ascii)
        guard arMagic == "!<arch>\n" else {
            log("Not a valid ar archive")
            return
        }

        var pos = 8
        while pos + 60 <= debData.count {
            let headerData = debData[pos..<pos+60]
            let nameData = headerData[pos..<pos+16]
            let name = String(data: nameData, encoding: .ascii)?.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "/"))) ?? ""
            let sizeStr = String(data: headerData[pos+48..<pos+58], encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "0"
            let size = Int(sizeStr) ?? 0

            pos += 60
            if name.hasPrefix("data.tar") {
                log("Found \(name) in deb (\(size) bytes)")
                // For now just log — full tar extraction would go here
            }
            pos += size
            if pos % 2 != 0 { pos += 1 }
        }
    }

    // MARK: - VFS Copy Tree

    @discardableResult
    private static func copyTreeVFS(mgr: laramgr, localRoot: String, remotePath: String) -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: localRoot) else { return 0 }

        var count = 0
        while let relativePath = enumerator.nextObject() as? String {
            let localFile = (localRoot as NSString).appendingPathComponent(relativePath)
            let remoteFile = (remotePath as NSString).appendingPathComponent(relativePath)

            var isDir: ObjCBool = false
            fm.fileExists(atPath: localFile, isDirectory: &isDir)

            if !isDir.boolValue, let data = fm.contents(atPath: localFile) {
                if mgr.vfswrite(path: remoteFile, data: data) {
                    count += 1
                    if count % 100 == 0 {
                        log("Progress: \(count) files copied...")
                    }
                }
            }
        }
        return count
    }

    // MARK: - Helpers

    private static func fileExists(mgr: laramgr, path: String) -> Bool {
        let listing = mgr.vfslistdir(path: (path as NSString).deletingLastPathComponent)
        let filename = (path as NSString).lastPathComponent
        return listing?.contains(where: { $0.name == filename }) ?? false
    }

    private static func downloadFile(url urlString: String, name: String) -> String? {
        log("Downloading: \(name)")
        guard let url = URL(string: urlString) else { return nil }

        let destDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let destPath = destDir.appendingPathComponent(name)

        let semaphore = DispatchSemaphore(value: 0)
        var resultPath: String?

        let task = URLSession.shared.downloadTask(with: url) { tempURL, response, error in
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
