import Foundation

final class ReleaseStub: URLProtocol {
    static var responses: [String: (Int, Data)] = [:]
    static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.requests.append(url.absoluteString)
        let (status, data) = Self.responses[url.absoluteString] ?? (404, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct UpdateSmoke {
    static func main() async throws {
        let api = "https://api.github.com/repos/zzwh12/CarWithin/releases?per_page=30&page="
        let downloads = "https://github.com/zzwh12/CarWithin/releases/download/v1.0.5/"
        let checksum = String(repeating: "a", count: 64)
        let asset: [String: Any] = ["id": 1, "name": "CarWithin.ipa", "size": 100,
            "browser_download_url": downloads + "CarWithin.ipa", "digest": "sha256:" + checksum]
        var foreignAsset = asset
        foreignAsset["browser_download_url"] = "https://example.com/CarWithin.ipa"
        let release: [String: Any] = ["id": 1, "tag_name": "v1.0.5", "body": "Release notes",
            "draft": false, "prerelease": false, "assets": [foreignAsset, asset]]
        var draft = release, prerelease = release
        draft["draft"] = true
        prerelease["prerelease"] = true
        ReleaseStub.responses[api + "1"] = (200, try JSONSerialization.data(withJSONObject: [draft, release, prerelease]))
        ReleaseStub.responses[api + "2"] = (200, Data("[]".utf8))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleaseStub.self]
        let service = AppReleaseService(session: URLSession(configuration: configuration))
        precondition(ReleaseStub.requests.isEmpty)
        let first = try await service.history(page: 1)
        precondition(first.releases.map(\.tag_name) == ["v1.0.5"])
        let entry = first.releases[0]
        precondition(entry.body == "Release notes")
        precondition(entry.ipa?.browser_download_url.absoluteString == downloads + "CarWithin.ipa")
        precondition(entry.ipa?.sha256 == checksum)

        let second = try await service.history(page: 2)
        precondition(second.releases.isEmpty && !second.hasNext)
        precondition(ReleaseStub.requests == [api + "1", api + "2"])
        print("PASS: release history reads only the requested pages and uses this repository's IPA assets")

        try await verifyUpdates(service)
    }

    private static func verifyUpdates(_ service: AppReleaseService) async throws {
        let latestAPI = "https://api.github.com/repos/zzwh12/CarWithin/releases/latest"
        let downloads = "https://github.com/zzwh12/CarWithin/releases/download/1.0.6/"
        let manifestURL = downloads + "ios-update.json"
        let checksum = String(repeating: "a", count: 64)
        let ipa: [String: Any] = ["id": 1, "name": "CarWithin.ipa", "size": 100, "browser_download_url": downloads + "CarWithin.ipa"]
        let manifest: [String: Any] = ["id": 2, "name": "ios-update.json", "size": 400, "browser_download_url": manifestURL]
        var release: [String: Any] = ["id": 1, "tag_name": "1.0.6", "draft": false, "prerelease": false, "assets": [ipa]]
        var metadata: [String: Any] = ["schemaVersion": 1, "product": "CarWithin", "platform": "ios", "version": "1.0.6",
            "build": 24, "minimumOSVersion": "16.0", "releaseTag": "1.0.6", "ipaName": "CarWithin.ipa",
            "size": 100, "sha256": checksum, "notes": "更新摘要", "notesEn": "Release summary"]
        func publish() throws {
            ReleaseStub.responses[latestAPI] = (200, try JSONSerialization.data(withJSONObject: release))
            ReleaseStub.responses[manifestURL] = (200, try JSONSerialization.data(withJSONObject: metadata))
        }
        func expectInvalid() async throws {
            try publish()
            do { _ = try await service.latest(); preconditionFailure("Invalid release accepted") }
            catch ReleaseError.invalid {}
        }

        let suite = "CarWithin.UpdateSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = AppUpdatePolicy(defaults: defaults)
        precondition(policy.shouldCheck(now: 100))
        policy.failed(now: 100)
        precondition(!policy.shouldCheck(now: 999) && policy.shouldCheck(now: 1000))
        policy.succeeded(now: 1000)
        precondition(!policy.shouldCheck(now: 87_399) && policy.shouldCheck(now: 87_400))
        policy.snooze(now: 87_400)
        precondition(!policy.shouldCheck(now: 173_799) && policy.shouldCheck(now: 173_800))

        ReleaseStub.requests.removeAll()
        try publish()
        let tagOnly = try await service.latest()
        precondition(ReleaseStub.requests == [latestAPI] && tagOnly.ipa != nil)
        precondition(tagOnly.isNewer(than: "1.0.5", build: 23))
        precondition(!tagOnly.isNewer(than: "1.0.6", build: 23) && !tagOnly.isNewer(than: "1.0.10", build: 30))
        policy.ignore(tagOnly)
        precondition(policy.isIgnored(tagOnly))
        release["tag_name"] = "v1.0.10"
        try publish()
        let prefixed = try await service.latest()
        precondition(prefixed.isNewer(than: "1.0.9", build: 24) && !policy.isIgnored(prefixed))

        release["tag_name"] = "1.0.6"
        release["assets"] = [ipa, manifest]
        try publish()
        ReleaseStub.requests.removeAll()
        let verified = try await service.latest()
        precondition(ReleaseStub.requests == [latestAPI, manifestURL] && verified.ipa?.sha256 == checksum)
        precondition(verified.isNewer(than: "1.0.6", build: 23) && !verified.isNewer(than: "1.0.6", build: 24))
        precondition(!verified.isNewer(than: "1.0.7", build: 25))
        precondition(verified.update?.localizedNotes(english: true) == "Release summary")
        precondition(verified.update?.localizedNotes(english: false) == "更新摘要")
        policy.ignore(verified)
        metadata["build"] = 25
        try publish()
        let nextBuild = try await service.latest()
        precondition(policy.isIgnored(verified) && !policy.isIgnored(nextBuild))

        metadata["size"] = 99
        try await expectInvalid()
        metadata["size"] = 100
        var wrongDigest = ipa
        wrongDigest["digest"] = "sha256:" + String(repeating: "b", count: 64)
        release["assets"] = [wrongDigest, manifest]
        try await expectInvalid()
        var externalManifest = manifest
        externalManifest["browser_download_url"] = "https://example.com/ios-update.json"
        release["assets"] = [ipa, externalManifest]
        try await expectInvalid()
        release["assets"] = [ipa, manifest, manifest]
        try await expectInvalid()
        release["assets"] = [ipa]
        for key in ["draft", "prerelease"] {
            release[key] = true
            try await expectInvalid()
            release[key] = false
        }
        release["tag_name"] = "1.0.6-beta"
        try await expectInvalid()
        ReleaseStub.responses[latestAPI] = (429, Data())
        do { _ = try await service.latest(); preconditionFailure("Rate limit accepted") }
        catch ReleaseError.response(429) {}
        print("PASS: fork update discovery, numeric tags, verified build updates, ignore, snooze and retry")
    }
}
