import Foundation
@testable import Sweeper
import Testing

/// Shapes copied from what `mo clean --dry-run` and `mo optimize --dry-run`
/// print without a terminal (NO_COLOR, stdin on /dev/null), Mole 1.70.0.
private let cleanPreview = """

Clean Your Mac

Dry Run Mode, Preview only, no deletions

◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview

⚙ Apple Silicon | Free space: 362.27GB

➤ User essentials
  ○ User app cache · 27 items, 729.6MB dry
  ◎ Trash · skipped, grant Full Disk Access to your terminal

➤ Cloud & Office
  ✓ Nothing to clean

➤ Large files
  ⊙ Gradle caches · 14.27GB · ~/.gradle/caches


======================================================================
Dry run complete - no changes made
Potential space: 16.20GB · 209 items
Detailed file list: /Users/me/.config/mole/clean-list.txt
======================================================================

"""

private let optimizePreview = """
Optimize
○ DRY RUN MODE, No files will be modified

⚙ System  26/32 GB RAM | 562/926 GB Disk | Uptime 0d

Performance diagnosis
  ◎ Memory pressure: swap 2.92GB of 3.22GB used (90%), 36% free
    dart                        4.33GB
    java                        845.0MB

➤ Shared File Lists
  - Shared file lists not readable (check directory permissions and Full Disk Access)

➤ Login Items
  ◎ Failed to inspect login items

======================================================================
Dry Run Complete, No Changes Made
Would apply 2 optimizations
Run without --dry-run to apply these changes
======================================================================
"""

@Test func cleanPreviewParsesSectionsRowsAndSummary() {
    let report = ReportParser.parse(cleanPreview.components(separatedBy: "\n"))

    #expect(report.sections.map(\.title) == ["User essentials", "Cloud & Office", "Large files"])
    #expect(report.notes.map(\.label) == [
        "Dry Run Mode, Preview only, no deletions",
        "System caches need sudo, run sudo -v && mo clean --dry-run for full preview",
        "Apple Silicon | Free space: 362.27GB",
    ])

    let essentials = report.sections[0].rows
    #expect(essentials.count == 2)
    #expect(essentials[0].kind == .pending)
    #expect(essentials[0].label == "User app cache")
    #expect(essentials[0].detail == "27 items, 729.6MB dry")
    #expect(essentials[1].kind == .warning)

    #expect(report.sections[1].isEmptyResult)
    #expect(report.sections[2].rows[0].kind == .review)
    #expect(report.sections[2].rows[0].detail == "14.27GB · ~/.gradle/caches")

    #expect(report.headlineAmount?.label == "Potential space")
    #expect(report.headlineAmount?.value == "16.20GB · 209 items")
    #expect(report.detailedListPath == "/Users/me/.config/mole/clean-list.txt")
    #expect(report.summary.first == "Dry run complete - no changes made")
}

@Test func optimizePreviewKeepsPlainTitlesAndDetailLines() {
    let report = ReportParser.parse(optimizePreview.components(separatedBy: "\n"))

    // The "Optimize" banner is dropped; "Performance diagnosis" has rows, so
    // it becomes a section even without the arrow.
    #expect(report.sections.map(\.title) == ["Performance diagnosis", "Shared File Lists", "Login Items"])
    #expect(report.notes.map(\.label).first == "DRY RUN MODE, No files will be modified")

    let pressure = report.sections[0].rows[0]
    #expect(pressure.kind == .warning)
    #expect(pressure.extra.count == 2)
    #expect(pressure.extra[0].hasPrefix("dart"))

    #expect(report.sections[1].rows[0].kind == .skipped)
    #expect(report.headlineAmount == nil)
    #expect(report.summary.contains("Would apply 2 optimizations"))
}

@Test func lineSplitterHandlesSplitUTF8AndCarriageReturns() {
    let splitter = LineSplitter()
    let bytes = Array("➤ Browsers\r\n  ○ Cache\n".utf8)
    // Split inside the three-byte arrow.
    var lines = splitter.append(Data(bytes[0 ..< 2]))
    lines += splitter.append(Data(bytes[2...]))
    lines += splitter.flush()
    #expect(lines.filter { !$0.isEmpty } == ["➤ Browsers", "  ○ Cache"])
}

@Test func ansiCodesAndHyperlinksAreStripped() {
    let text = "\u{1B}[0;32m✓\u{1B}[0m \u{1B}]8;;file:///tmp\u{1B}\\Label\u{1B}]8;;\u{1B}\\ done"
    #expect(ANSI.strip(text) == "✓ Label done")
}

@Test func cleanListGroupsPathsBySection() {
    let text = """
    # Mole Cleanup Preview - 2026-12-08 09:43:19
    #
    # Example:
    #   /Users/*/Library/Caches/com.example.app

    === User essentials ===
    /Users/me/Library/Caches/Homebrew  # 40.0MB
    /Users/me/Library/Caches/a b  # 0B

    === Developer tools ===
    /Users/me/Library/Developer/Xcode/DerivedData/App-abc  # 1.2GB
    """
    let list = CleanList.parse(text)
    #expect(list.generated == "2026-12-08 09:43:19")
    #expect(list.sections.map(\.title) == ["User essentials", "Developer tools"])
    #expect(list.itemCount == 3)
    #expect(list.sections[0].items[1].path == "/Users/me/Library/Caches/a b")
    #expect(list.sections[0].items[1].size == "0B")
}

@Test func statusDecodesWithMissingAndExtraFields() throws {
    let json = """
    {"host":"mac","health_score":65,"cpu":{"usage":12.5,"p_core_count":8},
     "memory":{"used":1024,"total":2048,"pressure":"warn"},
     "disks":[{"mount":"/","used":1,"total":2,"external":false}],
     "thermal":{"cpu_temp":50.5,"fans":[{"name":"Left","rpm":2000,"max_rpm":6000}]},
     "brand_new_field":{"x":1}}
    """
    let snapshot = try StatusSnapshot.decode(Data(json.utf8))
    #expect(snapshot.healthScore == 65)
    #expect(snapshot.cpu?.pCoreCount == 8)
    #expect(snapshot.memory?.pressure == "warn")
    #expect(snapshot.thermal?.fans?.first?.maxRpm == 6000)
    #expect(snapshot.batteries == nil)
}
