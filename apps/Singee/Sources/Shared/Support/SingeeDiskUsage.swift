// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Off-main-thread disk-usage helpers for Settings storage breakdowns (never call from RT threads).
enum SingeeDiskUsage {
    static func directoryAllocatedBytes(at root: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return 0 }
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
        ]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == ".DS_Store" { continue }
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true
            else {
                continue
            }
            if let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
                total += Int64(max(allocated, 0))
            }
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }
}
