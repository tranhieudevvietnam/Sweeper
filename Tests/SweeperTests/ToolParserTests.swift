import Foundation
@testable import Sweeper
import Testing

// Output of `mo uninstall`, `mo purge`, `mo installer`, `mo slim` and
// `mo touchid` without a terminal, in the shapes Mole 1.70 prints. App
// names are made up.

@Test func moleSizesReadAndPrintInThousands() {
    #expect(MoleSize.bytes("4.7MB") == 4_700_000)
    #expect(MoleSize.bytes("1.23GB") == 1_230_000_000)
    #expect(MoleSize.bytes("303KB") == 303_000)
    #expect(MoleSize.bytes("0B") == 0)
    #expect(MoleSize.bytes("N/A") == nil)
    #expect(MoleSize.bytes("N/A (Steam-managed)") == nil)
    #expect(MoleSize.format(4_700_000) == "4.7MB")
    #expect(MoleSize.format(1_240_000_000) == "1.24GB")
    #expect(MoleSize.format(1_422_500_000) == "1.42GB")
    #expect(MoleSize.format(303_000) == "303KB")
    #expect(MoleSize.format(999) == "999B")
}

@Test func appListKeepsMolesOrderAndReadsSizes() throws {
    // A tab inside a name is a raw control byte in Mole's JSON.
    let json = """
    [{"name":"Retro\tArcade","bundle_id":"com.example.retroarcade","source":"App","uninstall_name":"Retro Arcade","path":"/Applications/Retro Arcade.app","size":"1.24GB"},
    {"name":"Markdown Pad","bundle_id":"com.example.markdownpad","source":"Homebrew","uninstall_name":"markdown-pad","path":"/Applications/Markdown Pad.app","size":"182.5MB"},
    {"name":"Steam Game","bundle_id":null,"source":"App","uninstall_name":"Steam Game","path":"/Users/me/Applications/Steam Game.app","size":"N/A (Steam-managed)"}]
    """
    let apps = try InstalledApp.decodeList(Data(json.utf8))
    #expect(apps.map(\.usageRank) == [0, 1, 2])
    #expect(apps[0].name == "Retro Arcade")
    #expect(apps[0].bytes == 1_240_000_000)
    #expect(apps[1].isHomebrew)
    #expect(apps[1].uninstallName == "markdown-pad")
    #expect(apps[2].bundleId == nil)
    #expect(apps[2].bytes == nil)
    #expect(apps[2].sortBytes == -1)
}

private let uninstallPreview = """

○ DRY RUN MODE, preview only, no deletions
◎ Matched 2 apps
1. Retro Arcade  |  Last: 2 years ago
2. Markdown Pad  |  Last: 8 months ago

Files to be removed:

◎ Retro Arcade , 1.24GB
  ✓ /Applications/Retro Arcade.app , 1.20GB
  ✓ ~/Library/Caches/com.example.retroarcade , 38.2MB
  ◎ Review only: ~/Library/Application Support/Arcade Shared

◎ Markdown Pad [Brew] , 182.5MB
  ✓ /Applications/Markdown Pad.app , 180.1MB
  ✓ ~/Library/Logs/Markdown Pad

Personal data kept:
  ⊙ ~/Library/Application Support/Retro Arcade

Dry run complete, no changes made
""".components(separatedBy: "\n")

@Test func uninstallPlanGroupsFilesByApp() {
    let plan = UninstallPlanParser.parse(uninstallPreview)
    #expect(plan.isComplete)
    #expect(plan.messages.isEmpty)
    #expect(plan.apps.map(\.name) == ["Retro Arcade", "Markdown Pad"])
    #expect(plan.apps.map(\.isHomebrew) == [false, true])
    #expect(plan.apps[0].size == "1.24GB")

    let retro = plan.apps[0].rows
    #expect(retro.map(\.kind) == [.remove, .remove, .review])
    #expect(retro[0].text == "/Applications/Retro Arcade.app")
    #expect(retro[0].size == "1.20GB")
    #expect(retro[2].text == "~/Library/Application Support/Arcade Shared")

    // A path Mole could not size has no size, and keeps its whole name.
    #expect(plan.apps[1].rows[1].text == "~/Library/Logs/Markdown Pad")
    #expect(plan.apps[1].rows[1].size == nil)

    #expect(plan.personalDataKept == ["~/Library/Application Support/Retro Arcade"])
    #expect(plan.totalBytes == 1_422_500_000)
}

@Test func uninstallPlanKeepsMolesOwnMessages() {
    let plan = UninstallPlanParser.parse([
        "✗ No installed app matches: Nonexistent",
        "◎ Finder is a system app and cannot be removed",
    ])
    #expect(plan.apps.isEmpty)
    #expect(plan.messages.count == 2)
    #expect(plan.totalBytes == nil)
    #expect(!plan.isComplete)
}

private let purgePreview = """

Purge Project Artifacts

✓ [DRY RUN] ~/Projects/rust-cli/target, 1.84GB
✓ [DRY RUN] [cloud] ~/Library/Mobile Documents/com~apple~CloudDocs/notes, app/node_modules, 214.0MB
◎ Could not inspect ~/Projects/locked/node_modules; kept

======================================================================
Dry run complete - no changes made
Would free approximately: 2.05GB | Items: 2 | Free: 346.18GB
======================================================================
""".components(separatedBy: "\n")

@Test func purgePreviewListsFoldersAndKeepsNotes() {
    let preview = ToolPreviewParser.purge(purgePreview)
    #expect(preview.items.count == 2)
    #expect(preview.items[0].name == "~/Projects/rust-cli/target")
    #expect(preview.items[0].tag == nil)
    // A comma in a folder name stays in the name; the size is after the last one.
    #expect(preview.items[1].name == "~/Library/Mobile Documents/com~apple~CloudDocs/notes, app/node_modules")
    #expect(preview.items[1].tag == "Cloud")
    #expect(preview.totalBytes == 2_054_000_000)
    #expect(preview.messages.map(\.kind) == [.warning])

    let report = ReportParser.parse(purgePreview)
    #expect(report.headlineAmount?.label == "Potential")
    #expect(report.headlineAmount?.value == "2.05GB · Items: 2 · Free: 346.18GB")
}

@Test func purgeRunReportsWhatItRemoved() {
    let report = ReportParser.parse([
        "=====",
        "Purge complete",
        "Estimated space freed: 1.84GB | Items: 1 | Free: 348.02GB",
        "=====",
    ])
    #expect(report.headlineAmount?.label == "Removed")
    #expect(report.headlineAmount?.value == "1.84GB · Items: 1 · Free: 348.02GB")
}

@Test func installerPreviewReadsOneMenuPage() {
    let preview = ToolPreviewParser.installer("""
    Select Installers to Remove - 3 found
    ➤ ○ Retro-Arcade-2.3.dmg                     1.24GB | Downloads
      ○ Photo Slicer 4.1 (Universal).zip         310.2MB | Desktop
      ○ printer-driver.pkg                       42.0MB |
    ↑↓ Navigate  |  Space Select  |  Enter Confirm  |  Q Quit
    """.components(separatedBy: "\n"))
    #expect(preview.items.map(\.name) == ["Retro-Arcade-2.3.dmg", "Photo Slicer 4.1 (Universal).zip", "printer-driver.pkg"])
    #expect(preview.items.map(\.size) == ["1.24GB", "310.2MB", "42.0MB"])
    #expect(preview.items.map(\.tag) == ["Downloads", "Desktop", nil])
    #expect(preview.messages.isEmpty)
}

@Test func installerPreviewSaysNothingFoundOnce() {
    let preview = ToolPreviewParser.installer([
        "✓ No installer files to clean",
        "",
        "✓ No installer files to clean",
    ])
    #expect(preview.items.isEmpty)
    #expect(preview.messages.count == 1)
    #expect(preview.messages[0].kind == .success)
}

@Test func slimPreviewListsAppsAndTotal() {
    let preview = ToolPreviewParser.slim("""

      Code Editor                 232.8MB
      Clipboard Kit                 6.4MB

    2 apps, 239.2MB of Intel code
    """.components(separatedBy: "\n"))
    #expect(preview.items.map(\.name) == ["Code Editor", "Clipboard Kit"])
    #expect(preview.items.map(\.size) == ["232.8MB", "6.4MB"])
    #expect(preview.totalLine == "2 apps, 239.2MB of Intel code")
    #expect(preview.totalBytes == 239_200_000)
    #expect(preview.messages.isEmpty)
}

@Test func touchIDStatusReadsMolesWords() {
    #expect(TouchIDState.parse("✓ Touch ID is enabled for sudo\n") == .enabled)
    #expect(TouchIDState.parse("◎ Touch ID is not configured for sudo\n") == .disabled)
    #expect(TouchIDState.parse("") == .failed("mo touchid printed nothing."))
    #expect(TouchIDState.parse("Touch ID hardware not found\n") == .failed("Touch ID hardware not found"))
}
