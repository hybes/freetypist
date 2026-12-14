import XCTest
import os
@testable import FreeTypist

@MainActor
final class OllamaTests: XCTestCase {
    private static let status = Data(#"""
    {
      "BackendState":"Running", "TUN":true,
      "Self":{"ID":"here","Online":true,"TailscaleIPs":["100.64.1.1"]},
      "Peer": {
        "one":{"ID":"chosen","HostName":"Server","Online":true,"TailscaleIPs":["100.80.2.3"]},
        "two":{"ID":"not-chosen","HostName":"Other","Online":true,"TailscaleIPs":["fd7a:115c:a1e0::4"]},
        "three":{"ID":"expired","Online":true,"Expired":true,"TailscaleIPs":["100.80.2.5"]},
        "four":{"ID":"offline","Online":false,"TailscaleIPs":["100.80.2.6"]},
        "five":{"ID":"here","Online":true,"TailscaleIPs":["100.80.2.7"]},
        "six":{"ID":"again","Online":true,"TailscaleIPs":["100.64.1.1"]},
        "seven":{"ID":"bad","Online":true,"TailscaleIPs":["100.64.1.2@example.org","192.168.1.1","127.0.0.1","100.128.1.1","100.63.1.2","::1","fd7a:115c:a1e1::4"]},
        "eight":{"ID":"gone","Online":true,"InNetworkMap":false,"TailscaleIPs":["100.80.2.8"]}
      }
    }
    """#.utf8)

    override class func setUp() {
        super.setUp()
        let id = UUID().uuidString
        setenv("FREETYPIST_DATA_DIRECTORY", "/tmp/freetypist-ollama-tests-\(id)", 1)
        setenv("FREETYPIST_DEFAULTS_SUITE", "com.freetypist.ollama.\(id)", 1)
    }

    private func discovery(_ status: Data? = nil) -> OllamaDiscovery {
        let input = status ?? Self.status
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OllamaFixture.self]
        OllamaFixture.requests.withLock { $0.removeAll() }
        OllamaStatus.shared.reset()
        return OllamaDiscovery(session: URLSession(configuration: config)) { input }
    }

    private func settings() -> AppSettings {
        let suite = "com.freetypist.ollama-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.activeProvider = .tailscale
        settings.tailscalePeerID = "chosen"
        settings.modelName = "writer:latest"
        return settings
    }

    func testDiscoveryIsReadOnlyAndOnlyVisitsOnlineTailnetAddresses() async throws {
        let servers = try await discovery().discoverTailnet()
        XCTAssertEqual(servers, [
            OllamaServer(id: "not-chosen", name: "Other", models: ["writer:latest"]),
            OllamaServer(id: "chosen", name: "Server", models: ["writer:latest"])
        ])
        let requests = OllamaFixture.requests.withLock { $0 }
        XCTAssertEqual(requests.map { $0.url!.absoluteString }.sorted(), [
            "http://100.80.2.3:11434/api/tags", "http://[fd7a:115c:a1e0::4]:11434/api/tags"
        ])
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
        XCTAssertThrowsError(try TailscalePeer.onlinePeers(from: Data(#"{"BackendState":"Stopped"}"#.utf8)))
    }

    func testOnlyInstalledModelsCanBeUsedEvenAfterSelection() async throws {
        let directory = discovery()
        for name in ["writer:cloud", "alias", "writer:10b-cloud", "unknown", "hosted:latest"] {
            do {
                _ = try await directory.endpoint(peerID: "chosen", model: name)
                XCTFail("Unexpected model \(name)")
            } catch OllamaError.missingModel {}
        }
        XCTAssertTrue(OllamaFixture.requests.withLock { $0.allSatisfy { $0.httpMethod == "GET" } })
    }

    func testStaleIDNeverFollowsAnotherPeerAndFailuresBackOff() async throws {
        let status = String(decoding: Self.status, as: UTF8.self).replacingOccurrences(of: "chosen", with: "new")
        let directory = discovery(Data(status.utf8))
        let provider = OllamaProvider(discovery: directory)
        let settings = settings()
        let context = PromptContext(precedingText: "Thank you for ", bundleIdentifier: "test.editor")
        let result = try await provider.complete(context: context, settings: settings)
        XCTAssertTrue(result.text.hasPrefix("your help"))
        XCTAssertNotNil(OllamaStatus.shared.fallbackReason)
        let retry = OllamaDiscovery(session: directory.session) {
            XCTFail("Offline peers should back off before trying again.")
            return Data()
        }
        _ = try await OllamaProvider(discovery: retry).complete(context: context, settings: settings)
        XCTAssertTrue(OllamaFixture.requests.withLock { $0.isEmpty })
        OllamaStatus.shared.reset()
    }

    func testLocalOllamaNeverNeedsTailscale() async throws {
        let local = OllamaDiscovery(session: discovery().session) {
            XCTFail("Loopback must not call the Tailscale CLI.")
            return Data()
        }
        let settings = settings()
        settings.activeProvider = .ollama
        let result = try await OllamaProvider(discovery: local).complete(
            context: PromptContext(precedingText: "Thank you for "), settings: settings)
        XCTAssertEqual(result.text, "your help.")
        XCTAssertEqual(OllamaFixture.requests.withLock { $0.compactMap { $0.url?.host } }, ["127.0.0.1", "127.0.0.1"])
    }

    func testRemotePromptAndStreaming() async throws {
        let provider = OllamaProvider(discovery: discovery())
        let context = PromptContext(precedingText: "Private first line\nThank you for ", followingText: "Private following",
            appName: "Private app", bundleIdentifier: "test.private", domain: "private.invalid", windowTitle: "Private title",
            clipboardSnippet: "Private clipboard", deepContextSummary: "Private background", personaDescription: "Private instructions",
            toneInstruction: "Private tone", dictionary: ["Private": "word"], learnedSamples: ["Private sample"])
        let progress = OSAllocatedUnfairLock(initialState: [String]())
        let result = try await provider.complete(context: context, settings: settings()) { text, _ in
            progress.withLock { $0.append(text) }
        }
        XCTAssertEqual(result.text, "your help.")
        XCTAssertEqual(progress.withLock { $0 }, ["your "])
        let requests = OllamaFixture.requests.withLock { $0 }
        XCTAssertEqual(requests.map { $0.url!.absoluteString }, [
            "http://100.80.2.3:11434/api/tags", "http://100.80.2.3:11434/api/generate"
        ])
        let data = try XCTUnwrap(requests.last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["prompt"] as? String, "Draft: Thank you for ")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("private"))
        let long = PromptContext(precedingText: "start " + String(repeating: "😊", count: 400))
        let clipped = await OllamaProvider.promptContext(long, remote: true)
        XCTAssertEqual(clipped?.precedingText.count, 320)
    }

    func testSecretsAndRestrictedAppsNeverContactAPeer() async throws {
        let provider = OllamaProvider(discovery: discovery())
        let settings = settings()
        let secret = PromptContext(precedingText: "password=" + String(repeating: "x", count: 400), bundleIdentifier: "test.editor")
        let prompt = await OllamaProvider.promptContext(secret, remote: true)
        XCTAssertNil(prompt)
        _ = try await provider.complete(context: secret, settings: settings)
        _ = try await provider.complete(context: PromptContext(precedingText: "Thank you for "), settings: settings)
        var rule = AppRule(bundleIdentifier: "editor", appName: "Editor", isExcluded: false)
        rule.localOnly = true
        settings.appRules = [rule]
        _ = try await provider.complete(context: PromptContext(precedingText: "Thank you for ", bundleIdentifier: "editor"),
                                        settings: settings)
        XCTAssertTrue(OllamaFixture.requests.withLock { $0.isEmpty })
    }

    func testChangingHostsDuringDiscoveryCancelsBeforeSendingADraft() async throws {
        let settings = settings()
        let data = Self.status
        let directory = OllamaDiscovery(session: discovery().session) {
            await MainActor.run { settings.tailscalePeerID = "not-chosen" }
            return data
        }
        do {
            _ = try await OllamaProvider(discovery: directory).complete(
                context: PromptContext(precedingText: "Thank you for ", bundleIdentifier: "test.editor"), settings: settings)
            XCTFail("The original request should have been cancelled.")
        } catch is CancellationError {}
        XCTAssertTrue(OllamaFixture.requests.withLock { $0.allSatisfy { $0.httpMethod == "GET" } })
        XCTAssertNil(OllamaStatus.shared.fallbackReason)
    }

    func testMalformedOrTruncatedStreamNeverOffersAnUnfinishedWord() throws {
        var stream = OllamaStream()
        let context = PromptContext(precedingText: "Thank you for ")
        XCTAssertThrowsError(try stream.consume(Data(#"{"error":"unavailable"}"#.utf8), context: context))
        let line = Data(#"{"response":"your he","done":true,"done_reason":"length"}"#.utf8)
        XCTAssertEqual(try stream.consume(line, context: context)?.trimmingCharacters(in: .whitespaces), "your")
        XCTAssertTrue(stream.finished)
    }

    func testPartialDraftEchoNeverFlashesAsASuggestion() throws {
        var stream = OllamaStream()
        let context = PromptContext(precedingText: "We need to improve the perform")
        XCTAssertNil(try stream.consume(Data(#"{"response":"We need ","done":false}"#.utf8), context: context))
        XCTAssertNil(try stream.consume(Data(#"{"response":"to improve the perf","done":false}"#.utf8), context: context))
        let last = Data(#"{"response":"ormance of the system.","done":true}"#.utf8)
        XCTAssertEqual(try stream.consume(last, context: context), "ance of the system.")
    }

    func testInferenceSessionDoesNotFollowRedirectsOrPersistData() async throws {
        let session = PrivateInferenceSession.shared
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.urlCredentialStorage)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertEqual(session.configuration.connectionProxyDictionary?.count, 0)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
        let delegate = try XCTUnwrap(session.delegate as? PrivateInferenceSession)
        let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let target = URLRequest(url: URL(string: "https://example.org/")!)
        let redirect: URLRequest? = await withCheckedContinuation { continuation in
            delegate.urlSession(session, task: session.dataTask(with: request), willPerformHTTPRedirection: response,
                                newRequest: target) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(redirect)
    }
}

/// Intercept every request, including unexpected destinations. No peer is contacted.
private final class OllamaFixture: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { recorded.httpBody = Data(buffer.prefix(count)) }
        }
        Self.requests.withLock { [recorded] in $0.append(recorded) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let text = request.httpMethod == "GET" ? #"""
        {"models":[{"name":"writer:latest"},{"name":"writer:cloud"},{"name":"alias","remote_model":"remote"},
                   {"name":"writer:10b-cloud"},{"name":"hosted:latest","remote_host":"https://example.org"}]}
        """# : #"""
        {"response":"yo","done":false}
        {"response":"ur he","done":false}
        {"response":"lp.","done":false}
        {"response":"","done":true}
        """#
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
