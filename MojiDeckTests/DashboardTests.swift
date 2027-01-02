import XCTest
@testable import MojiDeck

@MainActor
final class DashboardTests: XCTestCase {
    func testDashboardUsesRolesInOrderAndLimitsShelfItems() async throws {
        let f = try MediaFixture(self)
        let cats = try await f.store.saveGroup(title: "呆猫", icon: "cat.fill")
        let dogs = try await f.store.saveGroup(title: "小豆泥", icon: "dog.fill")
        for index in 0..<25 {
            let url = try f.image("cat-\(index).gif", kind: .gif, width: 120, height: 120, frames: 2, variant: index)
            _ = try await f.store.importFile(url, groupID: cats)
        }
        for index in 0..<3 {
            let url = try f.image("dog-\(index).png", kind: .png, width: 120, height: 120, variant: index * 40)
            _ = try await f.store.importFile(url, groupID: dogs)
        }
        _ = try await f.store.importKaomoji("(๑•᎑•๑)\n(*ˊᵕˋ*)ﾉ")

        let data = try await f.store.dashboardData(limitPerShelf: 18)
        XCTAssertEqual(data.shelves.map(\.group.id), [cats, dogs])
        XCTAssertEqual(data.shelves.map(\.group.title), ["呆猫", "小豆泥"])
        XCTAssertEqual(data.shelves[0].group.count, 25)
        XCTAssertEqual(data.shelves[0].items.count, 18)
        XCTAssertEqual(data.shelves[1].items.count, 3)
        XCTAssertTrue(data.shelves[0].items.allSatisfy { $0.media?.animated == true })
        XCTAssertEqual(Set(data.customKaomoji.map(\.text)), ["(๑•᎑•๑)", "(*ˊᵕˋ*)ﾉ"])
        XCTAssertEqual(data.builtinKaomoji.count, 24)

        let model = DashboardModel()
        await model.load(store: f.store)
        XCTAssertEqual(model.shelves.count, 2)
        XCTAssertEqual(model.totalMedia, 28)
        XCTAssertTrue(model.showsCustomKaomoji)
        XCTAssertEqual(model.kaomojiTotal, 2)
        XCTAssertEqual(Set(model.kaomoji.map(\.text)), ["(๑•᎑•๑)", "(*ˊᵕˋ*)ﾉ"])
        XCTAssertNil(model.error)
    }

    func testDashboardFallsBackToBuiltinKaomojiAndEmptyRoles() async throws {
        let f = try MediaFixture(self)
        let data = try await f.store.dashboardData()
        XCTAssertTrue(data.shelves.isEmpty)
        XCTAssertTrue(data.customKaomoji.isEmpty)
        XCTAssertEqual(data.builtinKaomoji.count, 24)

        let model = DashboardModel()
        await model.load(store: f.store)
        XCTAssertTrue(model.shelves.isEmpty)
        XCTAssertFalse(model.showsCustomKaomoji)
        XCTAssertEqual(model.kaomoji.count, 18)
        XCTAssertEqual(model.kaomojiTotal, 24)
        XCTAssertEqual(model.totalMedia, 0)
    }
}
