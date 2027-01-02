// SPDX-License-Identifier: Apache-2.0

import BackgroundAssets
import Compression
import CryptoKit
import Darwin
import Foundation

/// Errors thrown while managing optional downloadable or locally imported model packs.
public enum ModelPackError: Error, Sendable, Equatable {
    case unknownPack
    case invalidArchiveOrBundle
    case checksumMismatch(expected: String, actual: String)
    case downloadUnavailable
    case downloadFailed(String)
    case ioFailure(String)
}

/// Installation and license-acceptance state for an optional model pack.
public enum ModelPackInstallState: Sendable, Equatable {
    case notInstalled
    case installedPendingLicense
    case ready(modelURL: URL, configURL: URL?)
    case downloading(progress: Double)
    case failed(String)

    public var isReady: Bool {
        if case .ready = self {
            return true
        }
        return false
    }

    public var isInstalled: Bool {
        switch self {
        case .ready, .installedPendingLicense:
            return true
        case .notInstalled, .downloading, .failed:
            return false
        }
    }
}

/// Catalog entry combining a contract descriptor with user-facing presentation metadata.
public struct ModelPackCatalogEntry: Sendable, Equatable, Codable, Identifiable {
    public let descriptor: ModelAssetDescriptor
    private let customDisplayName: String?
    private let customSummary: String?
    public let downloadURL: URL?
    public let convertHintCommand: String

    public var id: String { descriptor.id }

    /// Dynamically resolves built-in catalog pack names via `L10n` so in-app language switches
    /// take effect immediately without restarting.
    public var displayName: String {
        if let customDisplayName {
            return customDisplayName
        }
        return Self.localizedDisplayName(for: descriptor.id) ?? descriptor.id
    }

    /// Dynamically resolves built-in catalog pack summaries via `L10n` on read.
    public var summary: String {
        if let customSummary {
            return customSummary
        }
        return Self.localizedSummary(for: descriptor.id) ?? ""
    }

    public init(
        descriptor: ModelAssetDescriptor,
        displayName: String,
        summary: String,
        downloadURL: URL?,
        convertHintCommand: String
    ) {
        self.descriptor = descriptor
        self.customDisplayName = displayName
        self.customSummary = summary
        self.downloadURL = downloadURL
        self.convertHintCommand = convertHintCommand
    }

    internal init(
        descriptor: ModelAssetDescriptor,
        downloadURL: URL?,
        convertHintCommand: String
    ) {
        self.descriptor = descriptor
        self.customDisplayName = nil
        self.customSummary = nil
        self.downloadURL = downloadURL
        self.convertHintCommand = convertHintCommand
    }

    private static func localizedDisplayName(for id: String) -> String? {
        switch id {
        case ModelPackCatalog.stemVocalRemovalID:
            return L10n.tr("models.pack.stem_mdx_inst_hq_3.name")
        case ModelPackCatalog.vocalDenoiseID:
            return L10n.tr("models.pack.denoise_dfnet3.name")
        case ModelPackCatalog.pitchFcpeID:
            return L10n.tr("models.pack.pitch_fcpe.name")
        case ModelPackCatalog.pitchVoxtuneID:
            return L10n.tr("models.pack.pitch_voxtune.name")
        case ModelPackCatalog.voxglueGeneralID:
            return L10n.tr("models.pack.mix_voxglue_v4.name")
        case ModelPackCatalog.voxglueDfnet3ID:
            return L10n.tr("models.pack.mix_voxglue_dfnet3_v4.name")
        default:
            return nil
        }
    }

    private static func localizedSummary(for id: String) -> String? {
        switch id {
        case ModelPackCatalog.stemVocalRemovalID:
            return L10n.tr("models.pack.stem_mdx_inst_hq_3.summary")
        case ModelPackCatalog.vocalDenoiseID:
            return L10n.tr("models.pack.denoise_dfnet3.summary")
        case ModelPackCatalog.pitchFcpeID:
            return L10n.tr("models.pack.pitch_fcpe.summary")
        case ModelPackCatalog.pitchVoxtuneID:
            return L10n.tr("models.pack.pitch_voxtune.summary")
        case ModelPackCatalog.voxglueGeneralID:
            return L10n.tr("models.pack.mix_voxglue_v4.summary")
        case ModelPackCatalog.voxglueDfnet3ID:
            return L10n.tr("models.pack.mix_voxglue_dfnet3_v4.summary")
        default:
            return nil
        }
    }
}

/// On-disk metadata persisted inside each installed pack directory as `pack_meta.json`.
public struct InstalledModelPackMeta: Sendable, Equatable, Codable {
    public let id: String
    public let version: String
    public let sha256: String
    public let sizeBytes: Int64
    public let licenseAccepted: Bool
    public let acceptedAt: String?
    public let weightsLicense: String
    public let attribution: String

    public init(
        id: String,
        version: String,
        sha256: String,
        sizeBytes: Int64,
        licenseAccepted: Bool,
        acceptedAt: String?,
        weightsLicense: String,
        attribution: String
    ) {
        self.id = id
        self.version = version
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.licenseAccepted = licenseAccepted
        self.acceptedAt = acceptedAt
        self.weightsLicense = weightsLicense
        self.attribution = attribution
    }
}

/// Built-in catalog of optional model packs recognized by Singee.
public enum ModelPackCatalog: Sendable {
    public static let stemVocalRemovalID = "stem-mdx-inst-hq-3"
    public static let vocalDenoiseID = "denoise-dfnet3"
    public static let pitchFcpeID = "pitch-fcpe"
    public static let pitchVoxtuneID = "pitch-voxtune"
    public static let voxglueGeneralID = "mix-voxglue-v4"
    public static let voxglueDfnet3ID = "mix-voxglue-dfnet3-v4"

    public static let defaultReleaseBaseURLString =
        "https://github.com/zzqDeco/singee/releases/download/model-packs-v1"

    public static func releaseArchiveURL(id: String, version: String) -> URL? {
        let baseRaw = ProcessInfo.processInfo.environment["SINGEE_MODEL_PACK_BASE_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (baseRaw?.isEmpty == false ? baseRaw! : defaultReleaseBaseURLString)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/\(id)-\(version)-coreai.tar.gz")
    }

    public static let all: [ModelPackCatalogEntry] = [
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: stemVocalRemovalID,
                version: "1.1.0",
                format: .aimodel,
                sha256: "9645c06956591beaa05c2a44c2125a533c39d18707e289e3c25cc19300aba706",
                sizeBytes: 33_470_220,
                weightsLicense: "Upstream UVR / KUIELab MDX-Net (MIT code; verify UVR weight terms before commercial redistribution)",
                attribution: "KUIELab & Woosung Choi (MDX-Net, MIT); Anjok07 / Ultimate Vocal Remover (UVR-MDX-NET-Inst_HQ_3)",
                minOsVersion: "27.0",
                nonCommercialOnly: true,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: stemVocalRemovalID, version: "1.1.0"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/convert_mdx_to_coreai.py --install"
        ),
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: vocalDenoiseID,
                version: "1.0.0",
                format: .aimodel,
                sha256: "6cf90139a414812a4733331d9d9d6bc3a369b35532de602ee435a83ed475d2d3",
                sizeBytes: 9_875_986,
                weightsLicense: "MIT OR Apache-2.0",
                attribution: "Hendrik Schröter et al. (DeepFilterNet3, FAU Erlangen-Nürnberg, MIT OR Apache-2.0)",
                minOsVersion: "27.0",
                nonCommercialOnly: false,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: vocalDenoiseID, version: "1.0.0"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/convert_dfnet3_to_coreai.py --install"
        ),
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: pitchFcpeID,
                version: "1.0.0",
                format: .aimodel,
                sha256: "370f9ce9a9a92d8c34fb7b73d9276fa583398d8962cfbb3512cf6a227255762f",
                sizeBytes: 21_695_675,
                weightsLicense: "MIT",
                attribution: "CNChTu (FCPE: Fast Context-based Pitch Estimation, MIT)",
                minOsVersion: "27.0",
                nonCommercialOnly: false,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: pitchFcpeID, version: "1.0.0"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/convert_fcpe_to_coreai.py --install --accept-license"
        ),
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: pitchVoxtuneID,
                version: "2.3.1",
                format: .aimodel,
                sha256: "d2de50bc353e816e7939a148972a7c02090982bfbb5bc4813f40cf961675e4cb",
                sizeBytes: 13_966_957,
                weightsLicense: "CC BY-NC-SA 4.0",
                attribution: "VoxTune v2.3.1 (Apache-2.0 code); weights trained on GTSinger / OpenSinger / M4Singer / VocalSet / Vocadito (CC BY-NC-SA 4.0, non-commercial only)",
                minOsVersion: "27.0",
                nonCommercialOnly: true,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: pitchVoxtuneID, version: "2.3.1"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/install_voxtune_pack.py --install"
        ),
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: voxglueGeneralID,
                version: "0.5.0",
                format: .aimodel,
                sha256: "5e1a7203aa084fbb248c9af0387f3732dc5bf99e7ec40358ef43b57c92f89734",
                sizeBytes: 21_005_173,
                weightsLicense: "CC BY-NC-SA 4.0",
                attribution: "VoxGlue v5.0 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB (CC BY-NC-SA 4.0, non-commercial only)",
                minOsVersion: "27.0",
                nonCommercialOnly: true,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: voxglueGeneralID, version: "0.5.0"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/convert_voxglue_to_coreai.py --preset mix-voxglue-v4 --checkpoint <best.pt> --install"
        ),
        ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: voxglueDfnet3ID,
                version: "0.5.0",
                format: .aimodel,
                sha256: "a26c498c46e1aea096973927044f49cefb37935c639cb6c4bcf4091f460db1bf",
                sizeBytes: 21_005_087,
                weightsLicense: "CC BY-NC-SA 4.0",
                attribution: "VoxGlue v5.0 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB with DFNet3 vocal profile (CC BY-NC-SA 4.0, non-commercial only)",
                minOsVersion: "27.0",
                nonCommercialOnly: true,
                deliveryChannel: .httpsMirror
            ),
            downloadURL: releaseArchiveURL(id: voxglueDfnet3ID, version: "0.5.0"),
            convertHintCommand: ".runtime/ml-venv/bin/python tools/model-convert/convert_voxglue_to_coreai.py --preset mix-voxglue-dfnet3-v4 --checkpoint <best.pt> --install"
        ),
    ]

    public static func entry(for id: String) -> ModelPackCatalogEntry? {
        all.first { $0.id == id }
    }
}

/// Manages optional on-disk model packs with canonical SHA-256 verification and
/// explicit license acceptance. Does not import `CoreAI` so it works identically on
/// macOS 27, iOS 27 devices, and the iOS 27 Simulator.
public final class ModelPackManager: Sendable {
    private static let modelFilename = "model.aimodel"
    private static let stemConfigFilename = "stem_config.json"
    private static let denoiseConfigFilename = "dfnet3_config.json"
    private static let fcpeConfigFilename = "fcpe_config.json"
    private static let voxtuneConfigFilename = "voxtune_config.json"
    private static let voxglueConfigFilename = "voxglue_config.json"
    private static let metadataFilename = "pack_meta.json"
    private static let hashChunkSize = 1_048_576 // 1 MiB

    private static func preferredConfigFilename(for id: String) -> String {
        if id == ModelPackCatalog.vocalDenoiseID {
            return denoiseConfigFilename
        }
        if id == ModelPackCatalog.pitchFcpeID {
            return fcpeConfigFilename
        }
        if id == ModelPackCatalog.pitchVoxtuneID {
            return voxtuneConfigFilename
        }
        if id == ModelPackCatalog.voxglueGeneralID
            || id == ModelPackCatalog.voxglueDfnet3ID
            || id.hasPrefix("mix-voxglue")
        {
            return voxglueConfigFilename
        }
        return stemConfigFilename
    }

    private static func resolveExistingConfigURL(in dir: URL, for id: String, fm: FileManager) -> URL? {
        let primaryName = preferredConfigFilename(for: id)
        let primary = dir.appendingPathComponent(primaryName)
        if fm.fileExists(atPath: primary.path) {
            return primary
        }
        for candidate in [voxglueConfigFilename, voxtuneConfigFilename, fcpeConfigFilename, denoiseConfigFilename, stemConfigFilename] where candidate != primaryName {
            let url = dir.appendingPathComponent(candidate)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    public let baseDirectory: URL

    public static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Singee", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public init(baseDirectory: URL = ModelPackManager.defaultBaseDirectory()) {
        self.baseDirectory = baseDirectory.standardizedFileURL
    }

    public func packDirectory(for id: String) -> URL {
        baseDirectory.appendingPathComponent(id, isDirectory: true)
    }

    public func metadata(for id: String) -> InstalledModelPackMeta? {
        guard Self.isValidPackID(id) else { return nil }
        let metaURL = packDirectory(for: id).appendingPathComponent(Self.metadataFilename)
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? JSONDecoder().decode(InstalledModelPackMeta.self, from: data)
    }

    public func status(for id: String) -> ModelPackInstallState {
        guard Self.isValidPackID(id) else { return .notInstalled }
        let fm = FileManager.default
        let dir = packDirectory(for: id)
        let modelURL = dir.appendingPathComponent(Self.modelFilename)
        guard fm.fileExists(atPath: modelURL.path) else {
            return .notInstalled
        }
        if let meta = metadata(for: id), meta.licenseAccepted {
            let existingConfig = Self.resolveExistingConfigURL(in: dir, for: id, fm: fm)
            return .ready(modelURL: modelURL, configURL: existingConfig)
        }
        return .installedPendingLicense
    }

    public func acceptLicense(for id: String) throws -> ModelPackInstallState {
        guard Self.isValidPackID(id) else {
            throw ModelPackError.unknownPack
        }
        let fm = FileManager.default
        let dir = packDirectory(for: id)
        let modelURL = dir.appendingPathComponent(Self.modelFilename)
        guard fm.fileExists(atPath: modelURL.path) else {
            throw ModelPackError.invalidArchiveOrBundle
        }

        let existing = metadata(for: id)
        let catalogEntry = ModelPackCatalog.entry(for: id)

        let sha256: String
        let sizeBytes: Int64
        if let existing, !existing.sha256.isEmpty, existing.sizeBytes > 0 {
            sha256 = existing.sha256
            sizeBytes = existing.sizeBytes
        } else {
            let digest = try Self.canonicalSHA256AndSize(at: modelURL)
            sha256 = digest.sha256
            sizeBytes = digest.sizeBytes
        }

        let updated = InstalledModelPackMeta(
            id: id,
            version: existing?.version ?? catalogEntry?.descriptor.version ?? "1.0.0",
            sha256: sha256,
            sizeBytes: sizeBytes,
            licenseAccepted: true,
            acceptedAt: Date.now.ISO8601Format(),
            weightsLicense: existing?.weightsLicense ?? catalogEntry?.descriptor.weightsLicense ?? "",
            attribution: existing?.attribution ?? catalogEntry?.descriptor.attribution ?? ""
        )

        let metaURL = dir.appendingPathComponent(Self.metadataFilename)
        try Self.writeMetadataAtomically(updated, to: metaURL)

        let existingConfig = Self.resolveExistingConfigURL(in: dir, for: id, fm: fm)
        return .ready(modelURL: modelURL, configURL: existingConfig)
    }

    public func importLocalModel(
        from sourceURL: URL,
        configURL: URL? = nil,
        for entry: ModelPackCatalogEntry,
        expectedSHA256: String? = nil,
        acceptLicense: Bool = false
    ) async throws -> ModelPackInstallState {
        let manager = self
        return try await Task.detached(priority: .userInitiated) {
            try manager.importLocalModelSync(
                from: sourceURL,
                configURL: configURL,
                for: entry,
                expectedSHA256: expectedSHA256,
                acceptLicense: acceptLicense
            )
        }.value
    }

    /// Downloads an optional `.tar.gz` model pack archive over HTTPS, extracts and SHA-256
    /// verifies it safely on-device, and stages it into the local model pack store.
    ///
    /// By default `acceptLicense` is `false`, placing the installed pack into
    /// `.installedPendingLicense` so the user explicitly reviews and accepts the weights
    /// license (e.g., `CC BY-NC-SA 4.0` or `MIT OR Apache-2.0`) before enabling it.
    public func downloadModelPack(
        for entry: ModelPackCatalogEntry,
        urlSession: URLSession = .shared,
        acceptLicense: Bool = false,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ModelPackInstallState {
        guard Self.isValidPackID(entry.id) else {
            throw ModelPackError.unknownPack
        }
        guard let url = entry.downloadURL else {
            throw ModelPackError.downloadUnavailable
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-dl-\(entry.id)-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let archiveURL = tempDir.appendingPathComponent("\(entry.id).tar.gz")
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120

        onProgress?(0.02)

        final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            private let lock = NSLock()
            private let fallbackExpectedBytes: Int64
            private let onProgress: (@Sendable (Double) -> Void)?
            private var lastReportedProgress = 0.02

            init(fallbackExpectedBytes: Int64, onProgress: (@Sendable (Double) -> Void)?) {
                self.fallbackExpectedBytes = max(fallbackExpectedBytes, 1)
                self.onProgress = onProgress
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didWriteData bytesWritten: Int64,
                totalBytesWritten: Int64,
                totalBytesExpectedToWrite: Int64
            ) {
                guard let onProgress else { return }
                let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackExpectedBytes
                let frac = min(0.92, max(0.02, Double(totalBytesWritten) / Double(max(expected, 1)) * 0.92))
                let shouldEmit: Bool = lock.withLock {
                    guard frac - lastReportedProgress >= 0.015 else { return false }
                    lastReportedProgress = frac
                    return true
                }
                if shouldEmit {
                    onProgress(frac)
                }
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didFinishDownloadingTo location: URL
            ) {}
        }

        let progressDelegate = DownloadProgressDelegate(
            fallbackExpectedBytes: entry.descriptor.sizeBytes,
            onProgress: onProgress
        )

        let downloadedTempURL: URL
        let response: URLResponse
        do {
            (downloadedTempURL, response) = try await urlSession.download(
                for: request,
                delegate: progressDelegate
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ModelPackError.downloadFailed(error.localizedDescription)
        }

        var movedTemp = false
        defer {
            if !movedTemp {
                try? fm.removeItem(at: downloadedTempURL)
            }
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ModelPackError.downloadFailed("HTTP \(http.statusCode)")
        }

        try Task.checkCancellation()
        do {
            if fm.fileExists(atPath: archiveURL.path) {
                try fm.removeItem(at: archiveURL)
            }
            try fm.moveItem(at: downloadedTempURL, to: archiveURL)
            movedTemp = true
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.stage_files_failed"))
        }

        onProgress?(0.94)

        let placeholderSHA = String(repeating: "0", count: 64)
        let configuredSHA = entry.descriptor.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let expectedSHA: String? = (configuredSHA.isEmpty || configuredSHA == placeholderSHA) ? nil : configuredSHA

        let state = try await importLocalModel(
            from: archiveURL,
            configURL: nil,
            for: entry,
            expectedSHA256: expectedSHA,
            acceptLicense: acceptLicense
        )
        onProgress?(1.0)
        return state
    }

    public func removePack(id: String) throws {
        guard Self.isValidPackID(id) else {
            throw ModelPackError.unknownPack
        }
        let fm = FileManager.default
        let dir = packDirectory(for: id)
        guard fm.fileExists(atPath: dir.path) else {
            return
        }
        do {
            try fm.removeItem(at: dir)
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.remove_failed"))
        }
    }

    /// Computes a deterministic SHA-256 digest and total regular-file byte size.
    ///
    /// - For a regular file, hashes the raw file bytes directly.
    /// - For a directory, enumerates all regular files recursively (skipping `.DS_Store`),
    ///   sorts by POSIX relative path in UTF-8 byte order, and streams
    ///   `<relPath>\0<size>\n<bytes>` for each file in 1 MiB chunks.
    public static func canonicalSHA256AndSize(at url: URL) throws -> (sha256: String, sizeBytes: Int64) {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.artifact_not_found"))
        }

        var hasher = SHA256()
        if !isDir.boolValue {
            let size = try streamRegularFile(at: root, into: &hasher, expectedSize: nil)
            return (hexDigest(hasher.finalize()), size)
        }

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.enumerate_failed"))
        }

        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var entries: [(relPath: String, fileURL: URL, size: Int64)] = []

        for case let itemURL as URL in enumerator {
            if itemURL.lastPathComponent == ".DS_Store" {
                continue
            }
            let values: URLResourceValues
            do {
                values = try itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            } catch {
                throw ModelPackError.ioFailure(L10n.tr("models.error.inspect_attributes_failed"))
            }
            if values.isSymbolicLink == true || values.isRegularFile != true {
                continue
            }
            let resolvedPath = itemURL.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolvedPath.hasPrefix(rootPrefix) else {
                throw ModelPackError.ioFailure(L10n.tr("models.error.entry_outside_root"))
            }
            let relPath = String(resolvedPath.dropFirst(rootPrefix.count))
            let size = Int64(values.fileSize ?? 0)
            entries.append((relPath: relPath, fileURL: itemURL, size: size))
        }

        entries.sort { lhs, rhs in
            lhs.relPath.utf8.lexicographicallyPrecedes(rhs.relPath.utf8)
        }

        var totalSize: Int64 = 0
        var zeroByte: UInt8 = 0
        for entry in entries {
            hasher.update(data: Data(entry.relPath.utf8))
            withUnsafeBytes(of: &zeroByte) { hasher.update(bufferPointer: $0) }
            hasher.update(data: Data("\(entry.size)\n".utf8))
            let streamed = try streamRegularFile(at: entry.fileURL, into: &hasher, expectedSize: entry.size)
            totalSize += streamed
        }

        return (hexDigest(hasher.finalize()), totalSize)
    }

    // MARK: - Private helpers

    private func importLocalModelSync(
        from sourceURL: URL,
        configURL: URL?,
        for entry: ModelPackCatalogEntry,
        expectedSHA256: String?,
        acceptLicense: Bool
    ) throws -> ModelPackInstallState {
        guard Self.isValidPackID(entry.id) else {
            throw ModelPackError.unknownPack
        }

        let fm = FileManager.default
        let standardizedSource = sourceURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: standardizedSource.path, isDirectory: &isDir) else {
            throw ModelPackError.invalidArchiveOrBundle
        }

        let resolvedModelURL: URL
        let resolvedConfigURL: URL?
        let lowerName = standardizedSource.lastPathComponent.lowercased()
        let isTarGz = !isDir.boolValue && (lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tgz"))
        let isAimodelExt = standardizedSource.pathExtension.lowercased() == "aimodel"

        var extractedTempDir: URL?
        defer {
            if let extractedTempDir {
                try? fm.removeItem(at: extractedTempDir)
            }
        }

        if isTarGz {
            let tempExtract = fm.temporaryDirectory.appendingPathComponent(
                "singee-unpack-\(entry.id)-\(UUID().uuidString)",
                isDirectory: true
            )
            try fm.createDirectory(at: tempExtract, withIntermediateDirectories: true)
            extractedTempDir = tempExtract
            try Self.extractTarGzSafely(at: standardizedSource, to: tempExtract)
            guard let foundModel = Self.locateModelInsideExtractedRoot(tempExtract, fm: fm) else {
                throw ModelPackError.invalidArchiveOrBundle
            }
            resolvedModelURL = foundModel
            if let configURL {
                resolvedConfigURL = configURL.standardizedFileURL
            } else {
                resolvedConfigURL = Self.resolveExistingConfigURL(
                    in: foundModel.deletingLastPathComponent(),
                    for: entry.id,
                    fm: fm
                )
            }
        } else if isDir.boolValue && !isAimodelExt {
            let nestedModel = standardizedSource.appendingPathComponent(Self.modelFilename)
            guard fm.fileExists(atPath: nestedModel.path) else {
                throw ModelPackError.invalidArchiveOrBundle
            }
            resolvedModelURL = nestedModel
            if let configURL {
                resolvedConfigURL = configURL.standardizedFileURL
            } else {
                resolvedConfigURL = Self.resolveExistingConfigURL(in: standardizedSource, for: entry.id, fm: fm)
            }
        } else if isAimodelExt {
            resolvedModelURL = standardizedSource
            resolvedConfigURL = configURL?.standardizedFileURL
        } else {
            throw ModelPackError.invalidArchiveOrBundle
        }

        if let explicitConfig = configURL?.standardizedFileURL,
           !fm.fileExists(atPath: explicitConfig.path) {
            throw ModelPackError.ioFailure(L10n.tr("models.error.config_not_found"))
        }

        try Task.checkCancellation()
        let (sha256, sizeBytes) = try Self.canonicalSHA256AndSize(at: resolvedModelURL)
        try Task.checkCancellation()

        let placeholderSHA = String(repeating: "0", count: 64)
        if let rawExpected = expectedSHA256 {
            let normalizedExpected = rawExpected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalizedExpected.isEmpty && normalizedExpected != placeholderSHA && normalizedExpected != sha256 {
                throw ModelPackError.checksumMismatch(expected: normalizedExpected, actual: sha256)
            }
        }

        do {
            try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.create_storage_dir_failed"))
        }

        let stagingDir = baseDirectory.appendingPathComponent(
            ".\(entry.id).\(UUID().uuidString).tmp",
            isDirectory: true
        )
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: stagingDir)
            }
        }

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let stagedModel = stagingDir.appendingPathComponent(Self.modelFilename)
            try fm.copyItem(at: resolvedModelURL, to: stagedModel)
            if let cfg = resolvedConfigURL {
                let stagedConfig = stagingDir.appendingPathComponent(Self.preferredConfigFilename(for: entry.id))
                try fm.copyItem(at: cfg, to: stagedConfig)
            }
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.stage_files_failed"))
        }

        let meta = InstalledModelPackMeta(
            id: entry.id,
            version: entry.descriptor.version,
            sha256: sha256,
            sizeBytes: sizeBytes,
            licenseAccepted: acceptLicense,
            acceptedAt: acceptLicense ? Date.now.ISO8601Format() : nil,
            weightsLicense: entry.descriptor.weightsLicense,
            attribution: entry.descriptor.attribution
        )
        try Self.writeMetadataAtomically(
            meta,
            to: stagingDir.appendingPathComponent(Self.metadataFilename)
        )

        let destinationDir = packDirectory(for: entry.id)
        do {
            if fm.fileExists(atPath: destinationDir.path) {
                _ = try fm.replaceItemAt(
                    destinationDir,
                    withItemAt: stagingDir,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            } else {
                try fm.moveItem(at: stagingDir, to: destinationDir)
            }
            committed = true
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.commit_pack_failed"))
        }

        return status(for: entry.id)
    }

    private static func isValidPackID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\")
    }

    private static func writeMetadataAtomically(_ meta: InstalledModelPackMeta, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(meta)
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.encode_metadata_failed"))
        }

        let dir = url.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        var committed = false
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }

        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.open_temp_metadata_failed"))
        }
        var writeFailed = false
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    writeFailed = true
                    break
                }
                offset += n
            }
        }
        let syncResult = writeFailed ? -1 : Darwin.fsync(fd)
        let closeResult = Darwin.close(fd)
        if writeFailed || syncResult != 0 || closeResult != 0 {
            throw ModelPackError.ioFailure(L10n.tr("models.error.flush_metadata_failed"))
        }

        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: url)
            }
            committed = true
        } catch {
            throw ModelPackError.ioFailure(L10n.tr("models.error.replace_metadata_failed"))
        }
    }

    private static func streamRegularFile(
        at url: URL,
        into hasher: inout SHA256,
        expectedSize: Int64?
    ) throws -> Int64 {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.open_hash_file_failed"))
        }
        defer { _ = Darwin.close(fd) }

        var buffer = [UInt8](repeating: 0, count: hashChunkSize)
        var total: Int64 = 0
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                while true {
                    let n = Darwin.read(fd, base, raw.count)
                    if n < 0 && errno == EINTR { continue }
                    return n
                }
            }
            if bytesRead < 0 {
                throw ModelPackError.ioFailure(L10n.tr("models.error.read_hash_file_failed"))
            }
            if bytesRead == 0 {
                break
            }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: raw.prefix(bytesRead)))
            }
            total += Int64(bytesRead)
        }
        if let expectedSize, total != expectedSize {
            throw ModelPackError.ioFailure(L10n.tr("models.error.file_size_changed_hashing"))
        }
        return total
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        var out = String()
        out.reserveCapacity(64)
        for byte in digest {
            let hi = byte >> 4
            let lo = byte & 0x0F
            out.append(hi < 10 ? Character(UnicodeScalar(0x30 + hi)) : Character(UnicodeScalar(0x61 + hi - 10)))
            out.append(lo < 10 ? Character(UnicodeScalar(0x30 + lo)) : Character(UnicodeScalar(0x61 + lo - 10)))
        }
        return out
    }

    // MARK: - Pure-Swift Cross-Platform `.tar.gz` Extraction (macOS 27 & iOS 27)

    private static let maxArchiveDecompressedBytes: Int = 300 * 1024 * 1024
    private static let maxSingleEntryBytes: Int = 256 * 1024 * 1024

    private static func locateModelInsideExtractedRoot(_ root: URL, fm: FileManager) -> URL? {
        let direct = root.appendingPathComponent(Self.modelFilename)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for child in children {
            let nested = child.appendingPathComponent(Self.modelFilename)
            if fm.fileExists(atPath: nested.path) {
                return nested
            }
        }
        return nil
    }

    /// Decompresses an RFC 1952 `.tar.gz` archive and extracts POSIX `ustar` entries safely,
    /// rejecting path traversal (`..`), absolute paths, symlinks/hardlinks, and oversized entries.
    internal static func extractTarGzSafely(at archiveURL: URL, to destinationDir: URL) throws {
        let compressedData: Data
        do {
            compressedData = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        } catch {
            throw ModelPackError.invalidArchiveOrBundle
        }
        let tarData = try gunzipRFC1952(compressedData)
        try untarSafely(tarData, to: destinationDir)
    }

    private static func gunzipRFC1952(_ data: Data) throws -> Data {
        guard data.count >= 18 else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
        }
        let bytes = [UInt8](data)
        // RFC 1952 header: ID1=0x1f, ID2=0x8b, CM=8 (deflate)
        guard bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
        }
        let flags = bytes[3]
        var offset = 10

        if (flags & 0x04) != 0 { // FEXTRA
            guard offset + 2 <= bytes.count else {
                throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
            }
            let xlen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if (flags & 0x08) != 0 { // FNAME
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x10) != 0 { // FCOMMENT
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x02) != 0 { // FHCRC
            offset += 2
        }
        guard offset < bytes.count - 8 else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
        }

        let deflatePayloadCount = (bytes.count - 8) - offset
        let dummySrc = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer {
            dummySrc.deallocate()
            dummyDst.deallocate()
        }

        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: dummySrc,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 65_536
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }

        var output = Data()
        try bytes.withUnsafeBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else {
                throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
            }
            stream.src_ptr = base.advanced(by: offset)
            stream.src_size = deflatePayloadCount

            while true {
                stream.dst_ptr = outBuffer
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > Self.maxArchiveDecompressedBytes {
                        throw ModelPackError.invalidArchiveOrBundle
                    }
                    output.append(outBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    break
                }
                if status == COMPRESSION_STATUS_ERROR {
                    throw ModelPackError.ioFailure(L10n.tr("models.error.invalid_gzip_or_tar"))
                }
                if produced == 0 && stream.src_size == 0 {
                    break
                }
            }
        }
        return output
    }

    private static func untarSafely(_ tarData: Data, to destinationDir: URL) throws {
        let fm = FileManager.default
        let rootURL = destinationDir.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        var offset = 0
        var pendingLongName: String?

        while offset + 512 <= tarData.count {
            let header = tarData[offset..<(offset + 512)]
            offset += 512

            // Two consecutive zero blocks mark EOF.
            if header.allSatisfy({ $0 == 0 }) {
                break
            }

            let rawName = parseTarString(header.prefix(100))
            let typeFlag = header[header.startIndex + 156]
            let sizeStr = parseTarString(header[(header.startIndex + 124)..<(header.startIndex + 136)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let entrySize = Int(sizeStr, radix: 8) ?? 0
            guard entrySize >= 0, entrySize <= Self.maxSingleEntryBytes, offset + entrySize <= tarData.count else {
                throw ModelPackError.invalidArchiveOrBundle
            }

            let prefixStr = parseTarString(header[(header.startIndex + 345)..<(header.startIndex + 500)])
            let payloadRange = offset..<(offset + entrySize)
            let paddedAdvance = ((entrySize + 511) / 512) * 512
            guard offset + paddedAdvance <= tarData.count else {
                throw ModelPackError.invalidArchiveOrBundle
            }
            offset += paddedAdvance

            // GNU LongName ('L')
            if typeFlag == 0x4C {
                pendingLongName = parseTarString(tarData[payloadRange])
                continue
            }
            // PAX extended headers ('x', 'g') — skip safely
            if typeFlag == 0x78 || typeFlag == 0x67 {
                continue
            }

            let combinedName: String
            if let longName = pendingLongName {
                combinedName = longName
                pendingLongName = nil
            } else if !prefixStr.isEmpty {
                combinedName = "\(prefixStr)/\(rawName)"
            } else {
                combinedName = rawName
            }

            // Reject symlinks ('2') and hardlinks ('1') outright
            if typeFlag == 0x31 || typeFlag == 0x32 {
                throw ModelPackError.invalidArchiveOrBundle
            }

            let trimmed = combinedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "." || trimmed == "./" {
                continue
            }
            let normalizedRel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
            if normalizedRel.hasPrefix("/") || normalizedRel.hasPrefix("\\") {
                throw ModelPackError.invalidArchiveOrBundle
            }
            let components = normalizedRel.split(separator: "/").map(String.init)
            if components.isEmpty || components.contains("..") || components.contains(".") {
                throw ModelPackError.invalidArchiveOrBundle
            }
            // Skip macOS AppleDouble metadata files if present
            if let last = components.last, last.hasPrefix("._") || last == ".DS_Store" {
                continue
            }

            let targetURL = components.reduce(rootURL) { acc, comp in
                acc.appendingPathComponent(comp)
            }.standardizedFileURL

            guard targetURL.path.hasPrefix(rootPrefix) else {
                throw ModelPackError.invalidArchiveOrBundle
            }

            let isDirectory = (typeFlag == 0x35) || trimmed.hasSuffix("/")
            if isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else if typeFlag == 0x30 || typeFlag == 0x00 {
                try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try tarData[payloadRange].write(to: targetURL, options: .atomic)
            }
        }
    }

    private static func parseTarString(_ slice: Data.SubSequence) -> String {
        if let nul = slice.firstIndex(of: 0) {
            return String(decoding: slice[slice.startIndex..<nul], as: UTF8.self)
        }
        return String(decoding: slice, as: UTF8.self)
    }
}
