import XCTest
@testable import WindowQueue

/// A setting that cannot be read, from a newer or older version or edited by hand, falls back to its
/// default alone; every other setting keeps the user's value.
final class PreferencesDamageTests: XCTestCase {
    func testOneUnreadableSettingLeavesTheOthersAlone() throws {
        var mine = Preferences()
        mine.cycleWrapsAround.toggle()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mine)) as? [String: Any])
        XCTAssertGreaterThan(fields.count, 20)
        let damage: [Any] = ["no such value", -7.5, NSNull(), ["x": 1], [1, "a"], true]
        for key in fields.keys.sorted() {
            for wrong in damage {
                var broken = fields
                broken[key] = wrong
                let data = try JSONSerialization.data(withJSONObject: broken)
                guard let read = try? JSONDecoder().decode(Preferences.self, from: data) else {
                    XCTFail("\(key) = \(wrong) makes every setting unreadable")
                    continue
                }
                let back = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any])
                for other in fields.keys where other != key {
                    // A set is written in any order.
                    let same = if let a = fields[other] as? [String], let b = back[other] as? [String] {
                        Set(a) == Set(b)
                    } else {
                        (fields[other] as AnyObject).isEqual(back[other] as AnyObject)
                    }
                    if !same {
                        XCTFail("\(key) = \(wrong) changed \(other)")
                    }
                }
            }
        }
    }
}
