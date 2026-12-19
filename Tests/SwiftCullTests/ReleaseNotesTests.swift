import Testing
@testable import SwiftCullKit

struct ReleaseNotesTests {
    private let changelog = """
    # 版本更新
    ## 1.10.0
    - 十
    ## 1.9.0
    - 九
    ## 1.8.0
    - 八
    ## 1.7.0
    - 七
    """

    @Test func selectsAllVersionsInUpgradeRange() {
        let sections = ReleaseNotes.sections(in: changelog, previous: "1.7.0", current: "1.9.0")
        #expect(sections.map(\.version) == ["1.9.0", "1.8.0"])
        #expect(sections.first?.content == "- 九")
    }

    @Test func firstLaunchShowsCurrentVersionOnly() {
        #expect(ReleaseNotes.sections(in: changelog, previous: nil, current: "1.9.0").map(\.version) == ["1.9.0"])
    }

    @Test func parsesUnorderedListItemsAndContinuationLines() {
        let section = ReleaseNotes.Section(version: "1.0.0", content: "- 第一条 `代码`\n  后续说明\n\n* 第二条")
        #expect(section.items == ["第一条 `代码`\n后续说明", "第二条"])
    }

    @Test func unchangedDowngradedAndMissingVersionsShowNothing() {
        #expect(ReleaseNotes.sections(in: changelog, previous: "1.9.0", current: "1.9.0").isEmpty)
        #expect(ReleaseNotes.sections(in: changelog, previous: "1.10.0", current: "1.9.0").isEmpty)
        #expect(ReleaseNotes.sections(in: changelog, previous: nil, current: "1.11.0").isEmpty)
        #expect(ReleaseNotes.sections(in: changelog, previous: "invalid", current: "1.9.0").isEmpty)
    }
}
