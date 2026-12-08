import Foundation
@testable import Sweeper
import Testing

private let home = "/Users/me"

/// ~/.config/mole/purge_paths as Mole writes it after discovering folders.
private let moleFile = """
# Mole Purge Paths - Auto-discovered project directories
# Edit this file to customize, or run: mo purge --paths
# Add one path per line (supports ~ for home directory)

~/Development
~/code
"""

@Test func folderListReadsPathsAndKeepsComments() {
    // The last line has no line break, and one path is indented.
    let list = ProjectFolderList.parse(moleFile + "\n  /Volumes/Work/dev  \n   \n# mine\n~/fvm")
    #expect(list.paths == ["~/Development", "~/code", "/Volumes/Work/dev", "~/fvm"])
    #expect(list.render() == moleFile + "\n/Volumes/Work/dev\n   \n# mine\n~/fvm\n")
}

@Test func folderListAddsUnderHomeWithTilde() {
    var list = ProjectFolderList.parse(moleFile + "\n")
    let added1 = list.add("/Users/me/Documents/GitHub", home: home)
    #expect(added1)
    let added2 = list.add("/Volumes/Work/dev", home: home)
    #expect(added2)
    #expect(list.paths == ["~/Development", "~/code", "~/Documents/GitHub", "/Volumes/Work/dev"])
    // A sibling of home is not under it.
    let added3 = list.add("/Users/me2/src", home: home)
    #expect(added3)
    #expect(list.paths.last == "/Users/me2/src")
}

@Test func folderListRefusesAFolderItAlreadyHas() {
    var list = ProjectFolderList.parse(moleFile + "\n")
    let added4 = list.add("/Users/me/Code", home: home)
    #expect(!added4)
    let added5 = list.add("/Users/me/Development/", home: home)
    #expect(!added5)
    let added6 = list.add("/Users/me/x/../code", home: home)
    #expect(!added6)
    #expect(list.contains("~/CODE", home: home))
    #expect(list.paths.count == 2)
}

@Test func folderListRemovesOneOrAllAndKeepsComments() {
    var list = ProjectFolderList.parse(moleFile + "\n# mine\n~/fvm\n")
    list.removePath(at: 1)
    #expect(list.paths == ["~/Development", "~/fvm"])
    #expect(list.render().contains("# mine"))
    list.removeAllPaths()
    #expect(list.paths.isEmpty)
    #expect(list.render().hasPrefix("# Mole Purge Paths"))
    #expect(list.render().contains("# mine"))
}

@Test func folderListStartsANewFileWithAHeader() {
    var list = ProjectFolderList()
    list.add("/Users/me/Documents/GitHub", home: home)
    #expect(list.render() == """
    # Mole Purge Paths - project directories
    # Edit this file to customize, or run: mo purge --paths
    # Add one path per line (supports ~ for home directory)

    ~/Documents/GitHub

    """)
}

@Test func folderPathsExpandTheWayMoleDoes() {
    #expect(ProjectFolderList.expand("~/code", home: home) == "/Users/me/code")
    #expect(ProjectFolderList.expand("~", home: home) == "/Users/me")
    #expect(ProjectFolderList.expand("/opt/src", home: home) == "/opt/src")
}

@Test func folderFileRoundTripsAndKeepsLinksAndPermissions() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweeper-folders-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("mole/purge_paths")

    // No file yet: nothing to read, and saving creates it, private.
    #expect(try ProjectFolderFile.load(from: file) == nil)
    var list = ProjectFolderList()
    list.add("/Users/me/code", home: home)
    try ProjectFolderFile.save(list, to: file)
    #expect(try ProjectFolderFile.load(from: file) == list)
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)

    // A linked file is written through and stays a link.
    let real = dir.appendingPathComponent("dotfiles/purge_paths")
    try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(moleFile.utf8).write(to: real)
    let link = dir.appendingPathComponent("linked/purge_paths")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    var linked = try #require(try ProjectFolderFile.load(from: link))
    linked.add("/Users/me/Documents/GitHub", home: home)
    try ProjectFolderFile.save(linked, to: link)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
    #expect(try String(contentsOf: real, encoding: .utf8).hasSuffix("~/code\n~/Documents/GitHub\n"))
}

@Test func folderFileThatIsNotTextIsNeverReplaced() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweeper-folders-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("purge_paths")
    try Data([0x7E, 0x2F, 0xFF, 0xFE, 0x0A]).write(to: file)
    #expect(throws: (any Error).self) { try ProjectFolderFile.load(from: file) }
}

@Test func folderStatusSkipsFoldersMacOSGuards() {
    #expect(ProjectFolderFile.exists("/Users/me/Documents/GitHub", home: home) == nil)
    #expect(ProjectFolderFile.exists("/Users/me/Library/CloudStorage/Drive", home: home) == nil)
    #expect(ProjectFolderFile.exists("/Volumes/Work/dev", home: home) == nil)
    #expect(ProjectFolderFile.exists("/private/tmp", home: home) == true)
    #expect(ProjectFolderFile.exists("/no/such/folder", home: home) == false)
}
