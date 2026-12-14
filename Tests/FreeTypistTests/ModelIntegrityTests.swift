import Combine
import XCTest
@testable import FreeTypist

final class ModelIntegrityTests: XCTestCase {
    func testEveryCatalogDownloadPinsRevisionAndDigest() throws {
        for model in LocalModelInfo.catalog {
            let url = try XCTUnwrap(URL(string: model.downloadURLString))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "huggingface.co")
            let revision = url.deletingLastPathComponent().lastPathComponent
            XCTAssertNotNil(revision.wholeMatch(of: /[a-f0-9]{40}/), model.id)
            let digest = try XCTUnwrap(model.expectedSHA256, model.id)
            XCTAssertNotNil(digest.wholeMatch(of: /[a-f0-9]{64}/), model.id)
        }
    }

    private func model(_ response: String) -> LocalModelInfo {
        LocalModelInfo(id: "fixture", name: "Fixture", sizeText: "1 MB",
                       expectedSizeBytes: 1_048_580,
                       expectedSHA256: "ad79760239aa4688b043c8162e849e650ea8bbd6a5d66ec6165c699650983c55",
                       filename: "fixture.gguf", downloadURLString: "https://models.invalid/\(response)",
                       minRAMGigabytes: 0)
    }

    @MainActor
    private func manager(for model: LocalModelInfo) throws -> LocalModelManager {
        let suite = "com.freetypist.modeltests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelFixtureProtocol.self]
        return LocalModelManager(models: [model], directory: directory, sessionConfiguration: config, defaults: defaults)
    }

    func testKnownDigestSpansMultipleChunks() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try ModelFixtureProtocol.validData.write(to: file)
        try LocalModelManager.verifyDownload(at: file, model: model("valid"))
    }

    @MainActor
    func testCorruptDownloadPreservesInstalledModel() async throws {
        let incoming = model("corrupt")
        let manager = try manager(for: incoming)
        let destination = manager.freeTypistModelsDirectory.appendingPathComponent(incoming.filename)
        let installed = Data("GGUF existing local model".utf8)
        try installed.write(to: destination)
        manager.scanLocalModels()
        manager.startDownload(model: incoming)
        for _ in 0..<200 where manager.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(manager.isDownloading)
        XCTAssertEqual(manager.downloadError, LocalModelManager.VerificationError.mismatch.localizedDescription)
        XCTAssertEqual(try Data(contentsOf: destination), installed)
        XCTAssertEqual(manager.activeModelPath(), destination.path)
        XCTAssertEqual(manager.downloadProgress, 0)
    }

    @MainActor
    func testCancellationDuringVerificationDoesNotInstallOrPublish() async throws {
        let incoming = model("valid")
        let manager = try manager(for: incoming)
        let subscription = manager.$downloadStatusMessage.sink { message in
            if message == "Verifying…" {
                Task { @MainActor in manager.cancelDownload() }
            }
        }
        defer { subscription.cancel() }
        manager.startDownload(model: incoming)
        for _ in 0..<200 where manager.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        // Let the original URLSession and verification callbacks finish.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(manager.isDownloading)
        XCTAssertEqual(manager.downloadStatusMessage, "Download cancelled.")
        XCTAssertNil(manager.downloadError)
        XCTAssertFalse(manager.isModelDownloaded(incoming))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.freeTypistModelsDirectory.appendingPathComponent(incoming.filename).path))
    }
}

private final class ModelFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let validData = Data("GGUF".utf8) + Data(repeating: 42, count: 1_048_576)

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "models.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var data = Self.validData
        // Keep the size and header unchanged. Corrupt only the final chunk.
        if url.lastPathComponent == "corrupt" { data[data.count - 1] ^= 1 }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(data.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
