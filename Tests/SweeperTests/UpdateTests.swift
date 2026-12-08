import Foundation
@testable import Sweeper
import Testing

/// `GET /repos/{owner}/{repo}/releases/latest`, trimmed to the fields Sweeper
/// reads plus a few it ignores, in the shape GitHub returned for v0.1.0.
private let releaseJSON = #"""
{"url":"https://api.github.com/repos/owner/Sweeper/releases/1","id":1,"tag_name":"v0.2.0",
"name":"Sweeper 0.2.0","draft":false,"immutable":false,"prerelease":false,
"created_at":"2026-12-20T04:40:00Z","published_at":"2026-12-20T04:43:37Z",
"html_url":"https://github.com/owner/Sweeper/releases/tag/v0.2.0",
"assets":[
{"name":"Mole-V1.70.0-source.tar.gz","size":8723731,"content_type":"application/x-gtar",
 "digest":"sha256:675e09cbcdd303b2baa5149795faf23e8492db6af45ebd7c565440152760e41c",
 "browser_download_url":"https://github.com/owner/Sweeper/releases/download/v0.2.0/Mole-V1.70.0-source.tar.gz"},
{"name":"Sweeper-0.2.0.dmg","size":19152072,"content_type":"application/x-apple-diskimage",
 "digest":"sha256:0D2BF7ACFF4C512DBF8434AD5EB3A63F175075DF69112E5ABECEE70B4BD7ACBC",
 "browser_download_url":"https://github.com/owner/Sweeper/releases/download/v0.2.0/Sweeper-0.2.0.dmg"}],
"body":"## What changed\n\n- **Updates**: Sweeper checks GitHub.\n- Faster `status`.\n"}
"""#

@Suite struct AppVersionTests {
    @Test func comparesNumbersNotText() throws {
        let v = { (text: String) in try #require(AppVersion(text)) }
        #expect(try v("v0.2.0") > v("0.1.0"))
        #expect(try v("1.10.0") > v("1.9.9"))
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("V2") == v("2.0.0"))
        #expect(try !(v("0.1.0") > v("0.1.0")))
    }

    @Test func preReleasesComeFirst() throws {
        let v = { (text: String) in try #require(AppVersion(text)) }
        #expect(try v("0.2.0-beta.1") < v("0.2.0"))
        #expect(try v("0.2.0-beta.2") < v("0.2.0-beta.10"))
        #expect(try v("0.2.0-beta.1") > v("0.1.9"))
        #expect(try v("0.2.0-rc.1").description == "0.2.0-rc.1")
    }

    @Test(arguments: ["", "v", "1..2", "1.a", "1.2-", ".1", "1.2.", "１.2", "1 .2", "latest"])
    func rejectsWhatIsNotAVersion(_ text: String) {
        #expect(AppVersion(text) == nil)
    }
}

@Suite struct UpdateReleaseTests {
    @Test func readsGitHubsAnswer() throws {
        let release = try UpdateRelease.decode(Data(releaseJSON.utf8))
        #expect(release.tagName == "v0.2.0")
        #expect(release.version?.description == "0.2.0")
        #expect(release.htmlUrl.absoluteString == "https://github.com/owner/Sweeper/releases/tag/v0.2.0")
        #expect(release.publishedAt == ISO8601DateFormatter().date(from: "2026-12-20T04:43:37Z"))
        #expect(release.assets.count == 2)
    }

    @Test func picksTheDiskImageForItsVersion() throws {
        let release = try UpdateRelease.decode(Data(releaseJSON.utf8))
        let image = try #require(release.diskImage)
        #expect(image.name == "Sweeper-0.2.0.dmg")
        #expect(image.size == 19_152_072)
        // GitHub writes lowercase hex; uppercase is accepted and normalized.
        #expect(image.sha256 == "0d2bf7acff4c512dbf8434ad5eb3a63f175075df69112e5abecee70b4bd7acbc")
    }

    @Test func noDiskImageWhenTheNameDoesNotMatchTheTag() throws {
        let json = releaseJSON.replacingOccurrences(of: "\"tag_name\":\"v0.2.0\"", with: "\"tag_name\":\"v0.2.1\"")
        #expect(try UpdateRelease.decode(Data(json.utf8)).diskImage == nil)
    }

    @Test(arguments: [nil, "", "sha256:", "sha256:abc", "md5:0d2bf7acff4c512dbf8434ad5eb3a63f",
                      "sha256:zz2bf7acff4c512dbf8434ad5eb3a63f175075df69112e5abecee70b4bd7acbc",
                      "0d2bf7acff4c512dbf8434ad5eb3a63f175075df69112e5abecee70b4bd7acbc"])
    func unusableDigestsGiveNoChecksum(_ digest: String?) throws {
        let asset = UpdateRelease.Asset(name: "Sweeper-0.2.0.dmg", size: 1,
                                        browserDownloadUrl: try #require(URL(string: "https://example.com/a.dmg")),
                                        digest: digest)
        #expect(asset.sha256 == nil)
    }

    @Test func repositoryNamesAreChecked() {
        #expect(UpdateFeed.isRepository("tranhieudevvietnam/Sweeper"))
        #expect(UpdateFeed.isRepository("a-b/c.d_e"))
        for bad in ["", "a", "a/", "/b", "a/b/c", "../b", "a/..", "a b/c", "a/b?x=1", "ä/b"] {
            #expect(!UpdateFeed.isRepository(bad), "\(bad)")
        }
        #expect(UpdateFeed.latestReleaseURL(repository: "a/b")?.absoluteString
            == "https://api.github.com/repos/a/b/releases/latest")
    }
}

@Suite struct ReleaseNotesTests {
    @Test func splitsTheBlocksGitHubNotesUse() {
        let notes = """
        Sweeper is a window for Mole.

        ## Install

        1. Download it,
           then open it.
        2. In Terminal:
           ```
           xattr -dr com.apple.quarantine /Applications/Sweeper.app
           ```
        - **Status**: live.
        * Clean
        """
        #expect(ReleaseNotes.blocks(notes) == [
            .paragraph("Sweeper is a window for Mole."),
            .heading("Install"),
            .bullet(marker: "1.", text: "Download it, then open it."),
            .bullet(marker: "2.", text: "In Terminal:"),
            .code("xattr -dr com.apple.quarantine /Applications/Sweeper.app"),
            .bullet(marker: "•", text: "**Status**: live."),
            .bullet(marker: "•", text: "Clean"),
        ])
    }

    @Test func anUnclosedCodeBlockKeepsItsText() {
        #expect(ReleaseNotes.blocks("```\nsh x\n") == [.code("sh x\n")])
        #expect(ReleaseNotes.blocks("#Not a heading") == [.paragraph("#Not a heading")])
    }
}

@Suite(.serialized) struct UpdateInstallerTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SweeperTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A bundle with only an Info.plist: enough for the identity checks,
    /// and unsigned, so the signature check must refuse it.
    @discardableResult
    private func fakeApp(_ url: URL, id: String = "local.sweeper.Sweeper", version: String = "0.2.0") throws -> URL {
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version,
                                   "CFBundleExecutable": "Sweeper", "CFBundlePackageType": "APPL"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    private func installer(_ folder: URL, current: String = "0.1.0") throws -> UpdateInstaller {
        UpdateInstaller(currentApp: folder.appendingPathComponent("Sweeper.app"),
                        bundleIdentifier: "local.sweeper.Sweeper",
                        currentVersion: try #require(AppVersion(current)))
    }

    private func failure(_ body: () throws -> Void) -> String {
        do {
            try body()
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }

    @Test func refusesAnotherAppAnotherVersionAnOlderOneAndAnUnsignedOne() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let installer = try installer(folder)
        let v020 = try #require(AppVersion("0.2.0"))

        let other = try fakeApp(folder.appendingPathComponent("Other.app"), id: "com.example.Other")
        #expect(failure { try installer.check(other, version: v020) } == "The app in the disk image is not Sweeper.")

        let mismatch = try fakeApp(folder.appendingPathComponent("A.app"), version: "0.1.9")
        #expect(failure { try installer.check(mismatch, version: v020) }
            == "The disk image holds Sweeper 0.1.9, but the release is 0.2.0.")

        let older = try fakeApp(folder.appendingPathComponent("B.app"), version: "0.1.0")
        let v010 = try #require(AppVersion("0.1.0"))
        #expect(failure { try installer.check(older, version: v010) }.contains("not newer than this copy"))

        let unsigned = try fakeApp(folder.appendingPathComponent("C.app"))
        #expect(failure { try installer.check(unsigned, version: v020) }.contains("signature"))
    }

    @Test func swapExchangesTheTwoFolders() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try fakeApp(folder.appendingPathComponent("Sweeper.app"), version: "0.1.0")
        let staged = try fakeApp(folder.appendingPathComponent(".Sweeper-update-X.app"), version: "0.2.0")

        try UpdateInstaller.swap(staged, with: app)
        #expect(UpdateInstaller.info(of: app)?["CFBundleShortVersionString"] as? String == "0.2.0")
        #expect(UpdateInstaller.info(of: staged)?["CFBundleShortVersionString"] as? String == "0.1.0")
    }

    @Test func leftoverCleanupRemovesOnlyHiddenCopiesOfThisApp() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try fakeApp(folder.appendingPathComponent("Sweeper.app"))
        let leftover = try fakeApp(folder.appendingPathComponent(".Sweeper-update-A.app"))
        let foreign = try fakeApp(folder.appendingPathComponent(".Sweeper-update-B.app"), id: "com.example.Other")
        let unrelated = try fakeApp(folder.appendingPathComponent(".Other-update.app"))
        let target = try fakeApp(folder.appendingPathComponent("Elsewhere.app"))
        let link = folder.appendingPathComponent(".Sweeper-update-C.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        UpdateInstaller.removeLeftovers(beside: app, bundleIdentifier: "local.sweeper.Sweeper")

        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        #expect(!exists(leftover))
        #expect(exists(app) && exists(foreign) && exists(unrelated) && exists(target))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func workFolderCleanupNeverReachesIntoAMountedImage() throws {
        let work = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        // A disk image that did not detach looks like a non-empty folder.
        let mounted = work.appendingPathComponent("mount/dmg.Ab12")
        try FileManager.default.createDirectory(at: mounted, withIntermediateDirectories: true)
        let inside = mounted.appendingPathComponent("Sweeper.app")
        try Data("x".utf8).write(to: inside)
        let detached = work.appendingPathComponent("mount/dmg.Cd34")
        try FileManager.default.createDirectory(at: detached, withIntermediateDirectories: true)
        let image = work.appendingPathComponent("Sweeper-0.2.0.dmg")
        try Data("image".utf8).write(to: image)

        UpdateInstaller.removeWorkDirectory(work)

        #expect(FileManager.default.fileExists(atPath: inside.path))
        #expect(!FileManager.default.fileExists(atPath: detached.path))
        #expect(!FileManager.default.fileExists(atPath: image.path))
    }

    @Test func checksumsAFile() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: file)
        #expect(try UpdateInstaller.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aDownloadWithoutAChecksumIsRefusedBeforeItStarts() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = UpdateRelease.Asset(name: "Sweeper-0.2.0.dmg", size: 1,
                                        browserDownloadUrl: try #require(URL(string: "https://invalid.example/a.dmg")),
                                        digest: nil)
        await #expect(throws: UpdateFailure.self) {
            _ = try await installer(folder).download(asset, into: folder) { _, _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
