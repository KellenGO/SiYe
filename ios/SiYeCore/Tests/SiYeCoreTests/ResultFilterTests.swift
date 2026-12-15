import XCTest
@testable import SiYeCore

final class ResultFilterTests: XCTestCase {
    private let post = makeItem(.xhs, id: "p", title: "周末去哪儿", snippet: "步行三公里", author: "Blue", type: .note)
    private let video = makeItem(.bilibili, id: "v", title: "周末去哪儿", snippet: "骑行 4K", author: "Blue")
    private var group: ResultGroup { ResultGroup(representative: post, sources: [post, video]) }

    func testHiddenSourceBecomesVisibleWhenPlatformOrFormatChanges() {
        for filter in [ResultFilter(platform: .bilibili), ResultFilter(format: .video), ResultFilter(text: "骑行")] {
            let groups = filter.apply(to: [group])
            XCTAssertEqual(groups.first?.representative, video)
            XCTAssertEqual(groups.first?.sources, [video])
        }
        XCTAssertEqual(ResultFilter().apply(to: [group]), [group])
    }

    func testAllTermsMustMatchOneSourceAndExclusionsOnlyRemoveMatchingSources() {
        XCTAssertTrue(ResultFilter(text: "步行 骑行").apply(to: [group]).isEmpty)
        let visible = ResultFilter(text: "Ｂｌｕｅ　周末", excluding: "步行   下雨").apply(to: [group])
        XCTAssertEqual(visible.first?.sources, [video])
        XCTAssertTrue(ResultFilter(platform: .xhs, format: .video).apply(to: [group]).isEmpty)
        XCTAssertFalse(ResultFilter(text: "　\t").isActive)
    }

    func testNotesAndFolderNamesAreAvailableForLocalSearchOnly() {
        let filter = ResultFilter(text: "清单 山里")
        XCTAssertFalse(filter.matches(post))
        XCTAssertTrue(filter.matches(post, note: "周末清单", folders: ["山里"]))
        XCTAssertFalse(ResultFilter(excluding: "清单").matches(post, note: "周末清单"))
    }
}
