// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeAssets
import XCTest

private final class MockArchiveURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class ModelPackDownloadAndDemoTests: XCTestCase {
    func testDemoAccompanimentGeneratorProducesValidStereo48kWav() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(
            "singee-demo-test-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tmp) }

        let wavURL = try DemoAccompanimentGenerator.ensureDemoTrackURL(baseDirectory: tmp)
        XCTAssertTrue(fm.fileExists(atPath: wavURL.path))
        XCTAssertFalse(DemoAccompanimentGenerator.displayName.isEmpty)

        let data = try Data(contentsOf: wavURL)
        // 44-byte header + 12s * 48000 * 2ch * 2 bytes = 2,304,044 bytes
        XCTAssertEqual(data.count, 44 + 12 * 48_000 * 2 * 2)
        XCTAssertEqual(String(decoding: data[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")

        // Verify non-silent audio payload
        let pcmSampleCount = 48_000
        var peak: Int32 = 0
        data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
            for i in 0..<pcmSampleCount {
                peak = max(peak, abs(Int32(ptr[i])))
            }
        }
        XCTAssertGreaterThan(peak, 500, "Demo WAV should contain audible synthesized accompaniment")
    }

    func testTarGzDownloadUnpackVerifyAndLicenseGate() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-pack-dl-test-\(UUID().uuidString)",
            isDirectory: true
        )
        let srcDir = workDir.appendingPathComponent("src_pack", isDirectory: true)
        let modelDir = srcDir.appendingPathComponent("model.aimodel", isDirectory: true)
        let storeDir = workDir.appendingPathComponent("store", isDirectory: true)
        let archiveURL = workDir.appendingPathComponent("mix-voxglue-v4-0.4.2-coreai.tar.gz")
        defer {
            MockArchiveURLProtocol.handler = nil
            try? fm.removeItem(at: workDir)
        }

        try fm.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("synthetic-coreai-weights-v4.2".utf8).write(to: modelDir.appendingPathComponent("weights.bin"))
        try Data("{\"version\":\"0.4.2\"}\n".utf8).write(to: srcDir.appendingPathComponent("voxglue_config.json"))

        let (expectedSHA, expectedBytes) = try ModelPackManager.canonicalSHA256AndSize(at: modelDir)

        // Package using system tar -czf (standard POSIX ustar + RFC 1952 gzip)
        let tarProc = Process()
        tarProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tarProc.arguments = ["-czf", archiveURL.path, "-C", srcDir.path, "model.aimodel", "voxglue_config.json"]
        try tarProc.run()
        tarProc.waitUntilExit()
        XCTAssertEqual(tarProc.terminationStatus, 0)

        let archiveData = try Data(contentsOf: archiveURL)
        let mockURL = URL(string: "https://example.invalid/singee/mix-voxglue-v4-0.4.2-coreai.tar.gz")!
        MockArchiveURLProtocol.handler = { req in
            XCTAssertEqual(req.url, mockURL)
            let resp = HTTPURLResponse(
                url: mockURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(archiveData.count)"]
            )!
            return (resp, archiveData)
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockArchiveURLProtocol.self]
        let session = URLSession(configuration: cfg)

        let entry = ModelPackCatalogEntry(
            descriptor: ModelAssetDescriptor(
                id: ModelPackCatalog.voxglueGeneralID,
                version: "0.4.2",
                format: .aimodel,
                sha256: expectedSHA,
                sizeBytes: expectedBytes,
                weightsLicense: "CC BY-NC-SA 4.0",
                attribution: "VoxGlue v4.2 Test",
                minOsVersion: "27.0",
                nonCommercialOnly: true,
                deliveryChannel: .httpsMirror
            ),
            displayName: "VoxGlue Test",
            summary: "Test",
            downloadURL: mockURL,
            convertHintCommand: ""
        )

        let manager = ModelPackManager(baseDirectory: storeDir)
        let downloadedState = try await manager.downloadModelPack(for: entry, urlSession: session)
        XCTAssertEqual(downloadedState, .installedPendingLicense)

        let meta = try XCTUnwrap(manager.metadata(for: entry.id))
        XCTAssertEqual(meta.sha256, expectedSHA)
        XCTAssertFalse(meta.licenseAccepted)

        let readyState = try manager.acceptLicense(for: entry.id)
        if case let .ready(readyModelURL, readyConfigURL) = readyState {
            XCTAssertTrue(fm.fileExists(atPath: readyModelURL.path))
            XCTAssertNotNil(readyConfigURL)
        } else {
            XCTFail("Expected .ready after license acceptance, got \(readyState)")
        }
    }

    func testTarGzRejectsPathTraversal() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-tar-traversal-\(UUID().uuidString)",
            isDirectory: true
        )
        let destDir = workDir.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Build a synthetic tar header with a "../escape.txt" member name and gzip it via /usr/bin/gzip
        var tar = Data(count: 1536)
        let badName = Array("../escape.txt".utf8)
        for (i, b) in badName.enumerated() { tar[i] = b }
        let sizeField = Array("00000000004\0".utf8)
        for (i, b) in sizeField.enumerated() { tar[124 + i] = b }
        tar[156] = 0x30 // regular file
        let payload = Array("evil".utf8)
        for (i, b) in payload.enumerated() { tar[512 + i] = b }

        let tarURL = workDir.appendingPathComponent("bad.tar")
        let gzURL = workDir.appendingPathComponent("bad.tar.gz")
        try tar.write(to: tarURL)

        let gzProc = Process()
        gzProc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzProc.arguments = ["-c", tarURL.path]
        let pipe = Pipe()
        gzProc.standardOutput = pipe
        try gzProc.run()
        let gzData = pipe.fileHandleForReading.readDataToEndOfFile()
        gzProc.waitUntilExit()
        try gzData.write(to: gzURL)

        let manager = ModelPackManager(baseDirectory: workDir.appendingPathComponent("store"))
        let entry = ModelPackCatalog.all[0]
        XCTAssertThrowsError(try {
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var caught: Error?
            Task {
                do {
                    _ = try await manager.importLocalModel(from: gzURL, for: entry)
                } catch {
                    caught = error
                }
                sem.signal()
            }
            sem.wait()
            if let caught { throw caught }
        }())
    }
}
