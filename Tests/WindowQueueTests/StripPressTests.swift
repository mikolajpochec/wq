import SwiftUI
import XCTest
@testable import WindowQueue

/// Presses and drags on the real strip, in a panel off the screen, while the strip changes under them.
@MainActor final class StripPressTests: XCTestCase {
    private var model = WindowQueueModel()
    private var store = PreferencesStore(unsaved: Preferences())
    private var panel: OverlayPanel!
    private var host: NSView!
    private var picked: [CGWindowID] = []
    /// The orders the strip has drawn.
    private var drawn: [[CGWindowID]] = []

    private func window(_ id: CGWindowID, space: UInt64 = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "App", bundleID: nil, title: "w\(id)", isMinimized: false, spaceID: space)
    }

    private func show(_ windows: [ManagedWindow]) {
        _ = NSApplication.shared
        picked = []
        var prefs = Preferences()
        prefs.stripSide = .left
        prefs.stripAlignment = .center
        store = PreferencesStore(unsaved: prefs)
        model = WindowQueueModel()
        model.scope = .global
        model.spaceOrder = [10, 20]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        model.select(id: 1, announce: false)
        let view = StripView(model: model, store: store, screen: StripScreenState(), onSelect: { [weak self] in self?.picked.append($0.id) }, onHold: { _, _ in },
                             onDraw: { [weak self] in self?.drawn.append($0) })
        panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 90, height: 1000))
        host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setFrame(NSRect(x: 0, y: 0, width: 90, height: 1000), display: false)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        spin(0.4)
    }

    override func tearDown() {
        panel?.orderOut(nil)
        panel = nil
        host = nil
    }

    private func spin(_ time: TimeInterval) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(time))
        host.layoutSubtreeIfNeeded()
    }

    /// Where the middle of a window's icon is, from the top of the panel.
    private func place(_ index: Int, collapsed: Set<CGWindowID> = []) -> CGFloat {
        var numbers: [CGWindowID: Int] = [:]
        for group in model.groups { for id in group.ids { numbers[id] = group.id } }
        let layout = StripLayout(windows: model.visibleWindows, prefs: store.prefs, slot: model.slotPlacement(onMonitor: nil),
                                 collapsed: collapsed, groups: numbers)
        let margin = store.prefs.stripMargin
        return StripLayout.start(inPanel: 1000, content: layout.totalHeight, leading: margin, trailing: margin, fraction: 0.5)
            + layout.centreOffset(ofWindowAt: index)
    }

    private func send(_ type: NSEvent.EventType, _ y: CGFloat) {
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 25, y: 1000 - y), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        panel.sendEvent(event)
        spin(0.03)
    }

    private func drag(from start: CGFloat, to end: CGFloat) {
        send(.leftMouseDown, start)
        send(.leftMouseDragged, (start + end) / 2)
        send(.leftMouseDragged, end)
        send(.leftMouseUp, end)
        spin(0.4)
    }

    private var order: [CGWindowID] { model.windows.map(\.id) }

    func testAClickPicksItsWindow() {
        show((1...6).map { window($0) })
        let y = place(3)
        send(.leftMouseDown, y)
        send(.leftMouseUp, y)
        XCTAssertEqual(picked, [4])
    }

    func testAWindowOpeningDuringAClickDoesNotSpoilIt() {
        for moved in [0, 1] as [CGFloat] {
            show((1...6).map { window($0) })
            let y = place(3)
            send(.leftMouseDown, y)
            model.reconcile(with: (1...7).map { window($0) })
            spin(0.35)
            if moved > 0 { send(.leftMouseDragged, y + moved) }
            send(.leftMouseUp, y + moved)
            spin(0.3)
            XCTAssertEqual(picked, [4], "moved \(moved)")
            XCTAssertEqual(order, [1, 7, 2, 3, 4, 5, 6], "moved \(moved)")
        }
    }

    func testATinyDragBesideAFullscreenTileMovesNothing() {
        for covered in [1, 2, 4] as [CGWindowID] {
            let all = (1...covered + 1).map { window($0) } + (covered + 2...covered + 5).map { window($0, space: 20) }
            show(all)
            model.beginFocus(on: 1)
            spin(0.4)
            let before = order
            let y = place(Int(covered) + 2, collapsed: Set(1...covered + 1))
            send(.leftMouseDown, y)
            send(.leftMouseDragged, y + 5)
            spin(0.35)
            send(.leftMouseDragged, y + 5)
            send(.leftMouseUp, y + 5)
            spin(0.3)
            XCTAssertEqual(order, before, "\(covered) covered")
        }
    }

    /// The strip grows and shrinks on a spring, and the icon under the pointer is the one meant.
    func testAClickWhileTheStripGrowsOrShrinks() {
        for begins in [true, false] {
            for index in 2...5 {
                show((1...6).map { window($0) })
                if !begins {
                    model.beginAiming()
                    spin(0.6)
                }
                let resting = place(index), middle: CGFloat = 500
                let y = begins ? resting : middle + (resting - middle) * store.prefs.aimingScale
                if begins { model.beginAiming() } else { model.endAiming() }
                send(.leftMouseDown, y)
                send(.leftMouseUp, y)
                XCTAssertEqual(picked, [CGWindowID(index + 1)], "begins \(begins)")
            }
        }
    }

    func testADropOnAGroupIsDrawnWhereItLands() {
        show((1...6).map { window($0) })
        model.makeGroup([3, 4])
        spin(0.4)
        let start = place(1), end = place(2)
        send(.leftMouseDown, start)
        send(.leftMouseDragged, (start + end) / 2)
        send(.leftMouseDragged, end)
        drawn = []
        send(.leftMouseUp, end)
        spin(0.4)
        XCTAssertEqual(order, [1, 3, 4, 2, 5, 6])
        XCTAssertTrue(drawn.allSatisfy { $0 == [1, 3, 4, 2, 5, 6] }, "\(drawn)")
    }

    func testADragStillReorders() {
        show((1...6).map { window($0) })
        drag(from: place(0), to: place(2))
        XCTAssertEqual(order, [2, 3, 1, 4, 5, 6])
        XCTAssertEqual(picked, [])
    }

    func testAClickRightAfterADropPicks() {
        show((1...6).map { window($0) })
        let y = place(0)
        send(.leftMouseDown, y)
        send(.leftMouseDragged, y + 60)
        send(.leftMouseUp, y + 60)
        let next = place(4), id = model.visibleWindows[4].id, before = order
        send(.leftMouseDown, next)
        send(.leftMouseUp, next)
        spin(0.3)
        XCTAssertEqual(picked, [id])
        XCTAssertEqual(order, before)
    }

    func testAGroupDroppedOnAnotherGoesPastAllOfIt() {
        show((1...6).map { window($0) })
        model.makeGroup([2, 3])
        model.makeGroup([4, 5])
        spin(0.4)
        drag(from: place(1), to: place(3))
        XCTAssertEqual(order, [1, 4, 5, 2, 3, 6])
    }

    // MARK: Places beside a group whose windows are apart

    private func model(_ count: CGWindowID, groups: [[CGWindowID]]) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.scope = .global
        model.spaceOrder = [10]
        model.currentSpaceID = 10
        model.reconcile(with: (1...count).map { window($0) })
        for ids in groups { model.makeGroup(ids) }
        return model
    }

    func testADropOnAScatteredGroupLandsRightAfterItsTile() {
        let m = model(6, groups: [[2, 5]])
        m.move(id: 1, toVisiblePosition: m.dropPlace(of: 1, at: 1))
        XCTAssertEqual(m.windows.map(\.id), [2, 1, 3, 4, 5, 6])
        m.move(id: 6, toVisiblePosition: m.dropPlace(of: 6, at: 0))
        XCTAssertEqual(m.windows.map(\.id), [6, 2, 1, 3, 4, 5])
        let last = model(3, groups: [[2, 3]])
        last.move(id: 1, toVisiblePosition: last.dropPlace(of: 1, at: 1))
        XCTAssertEqual(last.windows.map(\.id), [2, 3, 1])
    }

    func testABlockLandsBesideWhatItIsDroppedOn() {
        let m = model(6, groups: [[1, 2], [3, 5]])
        XCTAssertEqual(m.blockPlace(of: [1, 2], at: 2, from: 0), 1, "before 4, which is drawn after the group")
        XCTAssertEqual(m.blockPlace(of: [1, 2], at: 3, from: 0), 2)
        XCTAssertEqual(m.blockPlace(of: [1, 2], at: 5, from: 0), 4)
        XCTAssertEqual(m.blockPlace(of: [3, 5], at: 1, from: 2), 0, "in front of the whole group")
        XCTAssertEqual(m.blockPlace(of: [3, 5], at: 0, from: 2), 0)
    }
}
