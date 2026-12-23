import ApplicationServices
import XCTest
@testable import WindowQueue

final class PopupFilterTests: XCTestCase {
    private let big = CGRect(x: 0, y: 0, width: 1400, height: 900)
    private let small = CGRect(x: 900, y: 80, width: 380, height: 90)

    private func window(_ id: CGWindowID, pid: pid_t = 1, space: UInt64? = 6, frame: CGRect,
                        title: String = "", parent: CGWindowID? = nil) -> PopupFilter.Window {
        .init(id: id, pid: pid, spaceID: space, frame: frame, title: title, parentID: parent)
    }

    private func popups(_ windows: [PopupFilter.Window], standard: Set<CGWindowID> = [], listing: Set<pid_t> = [],
                        ever: Set<pid_t> = [], shown: Set<UInt64> = [6]) -> Set<CGWindowID> {
        PopupFilter.popups(in: windows, standard: standard, listing: listing, everListed: ever, shownSpaces: shown)
    }

    func testAWindowAttachedToAnotherOfItsAppIsAPopupWhateverTheAppLists() {
        let all = [window(1, frame: big, title: "Page"), window(2, frame: small, title: "Find in page", parent: 1)]
        XCTAssertEqual(popups(all, standard: [1], listing: [1], ever: [1]), [2])
        XCTAssertEqual(popups(all), [2])
        XCTAssertEqual(popups(all, ever: [1], shown: [7]), [2], "also on a desktop out of view")
    }

    func testAnAttachedWindowTheAppCallsStandardIsKept() {
        let all = [window(1, frame: big), window(2, frame: small, parent: 1)]
        XCTAssertEqual(popups(all, standard: [1, 2], listing: [1], ever: [1]), [])
    }

    func testAParentThatIsNotAWindowOfTheSameAppMeansNothing() {
        let all = [window(1, frame: big, title: "A"), window(2, pid: 2, frame: small, title: "B", parent: 1),
                   window(3, frame: small, title: "C", parent: 99)]
        XCTAssertEqual(popups(all), [])
    }

    /// The old filter let everything through once its app had listed any window at all.
    func testAnUntitledWindowInsideAnotherIsAPopupWhenTheAppListsItsWindowsButNotThisOne() {
        let all = [window(1, frame: big, title: "Page"), window(2, frame: small)]
        XCTAssertEqual(popups(all, standard: [1], listing: [1], ever: [1]), [2])
    }

    /// A terminal leaves the windows of a hidden desktop out of its list; a small one there is real.
    func testAnUnlistedWindowOnAHiddenDesktopIsKept() {
        let all = [window(1, space: 7, frame: big), window(2, space: 7, frame: small)]
        XCTAssertEqual(popups(all, listing: [1], ever: [1], shown: [6]), [])
        XCTAssertEqual(popups(all, ever: [1], shown: [6]), [])
    }

    func testAnAppListingNothingRightNowIsNotJudgedByGeometryIfItHasListedBefore() {
        XCTAssertEqual(popups([window(1, frame: big), window(2, frame: small)], ever: [1]), [])
    }

    func testAnAppThatNeverListsAnythingIsJudgedByGeometry() {
        XCTAssertEqual(popups([window(1, frame: big), window(2, frame: small)]), [2])
    }

    func testATitledOrLargeOrOutsideWindowIsNoPopup() {
        XCTAssertEqual(popups([window(1, frame: big), window(2, frame: small, title: "Notes")]), [])
        XCTAssertEqual(popups([window(1, frame: big), window(2, frame: big.insetBy(dx: 100, dy: 50))]), [])
        XCTAssertEqual(popups([window(1, frame: big), window(2, frame: small.offsetBy(dx: 400, dy: 0))]), [])
        XCTAssertEqual(popups([window(1, frame: big), window(2, space: 7, frame: small)]), [])
    }

    func testAnObserverTheAppDidNotAnswerForIsNotKept() {
        let ok = AXError.success, unsupported = AXError.notificationUnsupported
        XCTAssertTrue(ObserverRegistration.isUsable([ok, unsupported, ok]))
        XCTAssertTrue(ObserverRegistration.isUsable([ok, AXError.notificationAlreadyRegistered]))
        XCTAssertFalse(ObserverRegistration.isUsable([ok, AXError.cannotComplete]))
        XCTAssertFalse(ObserverRegistration.isUsable([AXError.invalidUIElement]))
        XCTAssertFalse(ObserverRegistration.isUsable([unsupported, unsupported]))
        XCTAssertFalse(ObserverRegistration.isUsable([]))
    }

    func testAWindowOnceCalledStandardStaysSoWhileItExists() {
        var vouched = PopupFilter.Vouched()
        vouched.add([1, 2], existing: [1, 2, 3])
        vouched.add([1], existing: [1, 2, 3])
        XCTAssertEqual(vouched.ids, [1, 2], "its desktop went out of view")
        vouched.add([], existing: [1, 3])
        XCTAssertEqual(vouched.ids, [1], "a closed one is forgotten, ids are used again")
    }

    /// An app too busy to list its windows is not judged by geometry, which let its popup back in.
    func testAPopupStaysOneWhenItsAppStopsListingItsWindows() {
        let all = [window(1, frame: big, title: "Page"), window(2, frame: small)]
        var remembered = PopupFilter.Remembered()
        remembered.update(with: popups(all, standard: [1], listing: [1], ever: [1]), guesses: [], vouched: [1], existing: [1, 2])
        remembered.update(with: popups(all, standard: [1], ever: [1]), guesses: [], vouched: [1], existing: [1, 2])
        XCTAssertEqual(remembered.ids, [2])
    }

    func testAPopupItsAppVouchesForIsLetIn() {
        var remembered = PopupFilter.Remembered()
        remembered.update(with: [2, 3], guesses: [], vouched: [], existing: [1, 2, 3])
        remembered.update(with: [], guesses: [], vouched: [2], existing: [1, 2, 3])
        XCTAssertEqual(remembered.ids, [3])
    }

    func testAPopupThatIsGoneIsForgotten() {
        var remembered = PopupFilter.Remembered()
        remembered.update(with: [2, 3], guesses: [], vouched: [], existing: [1, 2, 3])
        remembered.update(with: [], guesses: [], vouched: [], existing: [1, 3])
        XCTAssertEqual(remembered.ids, [3])
        remembered.update(with: [], guesses: [], vouched: [], existing: [1, 2, 3])
        XCTAssertEqual(remembered.ids, [3], "the id was used again for a new window")
    }

    func testAnObserverIsKeptWhenTheAppOnlyTurnsSomeNoticesDown() {
        XCTAssertTrue(ObserverRegistration.isUsable([.success, .failure, .success]))
    }

    /// Right after launch nothing has listed its windows. A small one on a hidden desktop looks like a
    /// popup then, and must come back as soon as its app turns out to list windows.
    func testAMereGuessIsNotRemembered() {
        let all = [window(1, space: 7, frame: big), window(2, space: 7, frame: small), window(3, space: 7, frame: small, parent: 1),
                   window(4, frame: big)]
        var remembered = PopupFilter.Remembered()
        func look(ever: Set<pid_t>, listed: Set<CGWindowID> = []) -> Set<CGWindowID> {
            remembered.look(at: all, listed: listed, vouched: [], listing: listed.isEmpty ? [] : [1], everListed: ever,
                            shownSpaces: [6], existing: [1, 2, 3, 4])
        }
        XCTAssertEqual(look(ever: []), [2, 3])
        XCTAssertEqual(look(ever: [], listed: [4]), [3])
        XCTAssertEqual(look(ever: [1]), [3])
    }

    /// A busy app may list a window without saying what it is. That is enough to let it back in.
    func testAWindowItsAppListsIsNotKeptOut() {
        let all = [window(1, frame: big), window(2, frame: small)]
        var remembered = PopupFilter.Remembered()
        XCTAssertEqual(remembered.look(at: all, listed: [1], vouched: [1], listing: [1], everListed: [1], shownSpaces: [6], existing: [1, 2]), [2])
        XCTAssertEqual(remembered.look(at: all, listed: [1, 2], vouched: [1], listing: [1], everListed: [1], shownSpaces: [6], existing: [1, 2]), [])
    }
}
