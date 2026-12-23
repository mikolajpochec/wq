import XCTest
@testable import WindowQueue

/// Native tabs switched through every reading a look can give.
final class TabSwitchTests: XCTestCase {
    func w(_ id: CGWindowID, pid: pid_t = 1, x: CGFloat = 0, space: UInt64 = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid, appName: "App\(pid)", bundleID: nil, title: "w\(id)", isMinimized: false,
                      spaceID: space, frame: CGRect(x: x, y: 0, width: 800, height: 600))
    }
    func model() -> WindowQueueModel {
        let m = WindowQueueModel()
        m.isAppHidden = { _ in false }; m.existing = { $0 }
        m.spaceOrder = [10, 20]; m.currentSpaceID = 10
        return m
    }
    /// Tab 4 -> 2 seen well while X (hidden) remembers 4; then 2 -> nothing -> 4.
    func run(hiddenX: Bool, members: [CGWindowID]) -> WindowQueueModel {
        let m = model()
        var hidden: Set<pid_t> = []
        m.isAppHidden = { hidden.contains($0) }
        let a = w(1, pid: 2, x: 900), c = w(3, pid: 3, x: 900), d = w(5, pid: 5, x: 900), x = w(9, pid: 9, x: 900)
        m.reconcile(with: [a, w(4), c, d, x])
        m.select(id: 4, announce: false)
        m.makeGroup(members)
        if hiddenX { hidden = [9] }
        m.reconcile(with: [a, w(4), c, d])
        m.reconcile(with: [a, w(2), c, d])
        m.reconcile(with: [a, c, d])
        m.reconcile(with: [a, w(4), c, d])
        check(m)
        hidden = []
        m.reconcile(with: [a, w(4), c, d, x])
        return m
    }
    func testDuplicateHidden3() { let m = run(hiddenX: true, members: [4, 3, 5, 9]); check(m) }
    func testDuplicateHidden2() { let m = run(hiddenX: true, members: [4, 3, 9]); check(m) }
    func testNoGroup() { let m = run(hiddenX: true, members: []); check(m) }
    func check(_ m: WindowQueueModel) {
        for g in m.groups { XCTAssertEqual(Set(g.ids).count, g.ids.count, "duplicate \(g.ids)") }
        XCTAssertEqual(Set(m.windows.map(\.id)).count, m.windows.count)
    }
    /// 2 and 4 were windows of their own once, merged into tabs: 4 went absent long ago.
    func testTabThatWasAWindowOnce() {
        let m = model()
        let a = w(1, pid: 2, x: 900), c = w(3, pid: 3, x: 900)
        m.reconcile(with: [a, w(2), c, w(4, x: 300)])
        m.select(id: 2, announce: false)
        m.reconcile(with: [a, w(2), c])       // merged
        Thread.sleep(forTimeInterval: 1.1)
        m.reconcile(with: [a, c])
        m.reconcile(with: [a, w(4), c])
        XCTAssertEqual(m.windows.map(\.id), [1, 4, 3]); XCTAssertEqual(m.selectedID, 4)
    }
    /// A tab missed once (gap over a second) is never matched again?
    func testOldAbsenceBlocks() {
        let m = model()
        let a = w(1, pid: 2, x: 900), c = w(3, pid: 3, x: 900)
        m.reconcile(with: [a, w(2), c]); m.select(id: 2, announce: false)
        m.reconcile(with: [a, c]); Thread.sleep(forTimeInterval: 1.1)
        m.reconcile(with: [a, w(4), c]); m.select(id: 4, announce: false)
        m.makeGroup([4, 3])
        var renamed: [[CGWindowID]] = []; m.onHandoff = { renamed.append([$0, $1]) }
        m.reconcile(with: [a, c]); m.reconcile(with: [a, w(2), c])
        XCTAssertEqual(renamed, [[4, 2]]); XCTAssertEqual(m.selectedID, 2)
    }
    /// The one the selection went to is a tab switched too.
    func testNeighbourSwitchedToo() {
        let m = model()
        let a = w(1, pid: 2, x: 900)
        m.reconcile(with: [a, w(2), w(3, pid: 3)]); m.select(id: 2, announce: false)
        m.reconcile(with: [a, w(3, pid: 3)])
        let n = m.selectedID!
        m.reconcile(with: n == 1 ? [w(11, pid: 2, x: 900), w(4), w(3, pid: 3)] : [a, w(4), w(13, pid: 3)])
        XCTAssertEqual(m.selectedID, 4)
    }
    /// New window 4 beside maximized 2, grouped by the user with 3; 2 closed 3 s later, kept by its app.
    func testNewWindowGroupedThenOldClosed() {
        let m = model(); let a = w(1, pid: 2, x: 900), c = w(3, pid: 3, x: 900)
        m.reconcile(with: [w(2), a, c]); m.select(id: 2, announce: false)
        var renamed: [[CGWindowID]] = []; m.onHandoff = { renamed.append([$0, $1]) }
        m.reconcile(with: [w(2), a, c, w(4)]); m.select(id: 4, announce: false); m.makeGroup([4, 3])
        Thread.sleep(forTimeInterval: 3)
        m.reconcile(with: [a, c, w(4)])
        XCTAssertEqual(m.groups.map(\.ids), [[4, 3]])
        XCTAssertEqual(renamed, [])
    }

    struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }

    /// Slots, some of them windows with tabs. Every switch goes through a random reading; one switch at a time.
    func testFuzz() {
        var bad: [String: Int] = [:], first: [String: String] = [:]
        for seed in 0..<(ProcessInfo.processInfo.environment["ROUNDS"].flatMap(Int.init) ?? 1000) {
            var r = RNG(s: UInt64(seed) &* 7919 &+ 1)
            let m = model()
            var hidden: Set<pid_t> = []
            m.isAppHidden = { hidden.contains($0) }
            // slot i. Pid; tabs; all at the same frame (maximized)
            let n = Int.random(in: 3...5, using: &r)
            let tabs: [[CGWindowID]] = (0..<n).map { i in (0..<(i < 2 ? 3 : 1)).map { CGWindowID(i * 10 + $0 + 1) } }
            let pids: [pid_t] = (0..<n).map { i in i < 2 && seed % 2 == 0 ? 1 : pid_t(i + 1) }
            var front = tabs.map { $0[0] }
            var order = Array(0..<n)
            func win(_ s: Int, _ id: CGWindowID) -> ManagedWindow { w(id, pid: pids[s], x: s == 1 && seed % 4 == 0 ? 40 : 0) }
            func shown() -> [ManagedWindow] { (0..<n).filter { !hidden.contains(pids[$0]) }.map { win($0, front[$0]) }.sorted { $0.id < $1.id } }
            m.reconcile(with: shown())
            var log: [String] = []
            var sel = Int.random(in: 0..<n, using: &r)
            m.select(id: front[sel], announce: false)
            let gsize = Int.random(in: 0...n, using: &r)
            let group = gsize > 1 ? Array((0..<n).shuffled(using: &r).prefix(gsize)) : []
            if gsize > 1 { m.makeGroup(group.map { front[$0] }) }
            order = m.windows.map { win in (0..<n).first { front[$0] == win.id }! }
            log.append("front \(front) group \(group) sel \(sel)")
            func fail(_ k: String) { bad[k, default: 0] += 1; if first[k] == nil { first[k] = "seed \(seed): " + log.joined(separator: " | ") + " => \(m.windows.map(\.id)) \(m.groups.map(\.ids)) sel \(m.selectedID ?? 0)" } }
            steps: for _ in 0..<6 {
                switch Int.random(in: 0..<5, using: &r) {
                case 0:
                    let s = Int.random(in: 0..<n, using: &r)
                    guard !hidden.contains(pids[s]) else { continue }
                    sel = s; m.select(id: front[s], announce: false); log.append("select \(front[s])")
                    continue
                case 1 where n > 2:
                    let p = pids[n - 1]
                    if hidden.contains(p) { hidden.remove(p) } else if sel != n - 1 { hidden.insert(p) }
                    m.reconcile(with: shown()); log.append("hidden \(hidden)")
                default:
                    let s = Int.random(in: 0..<2, using: &r)
                    let old = front[s], new = tabs[s].filter { $0 != old }.randomElement(using: &r)!
                    let rest = shown().filter { $0.id != old }
                    let kind = ProcessInfo.processInfo.environment["NOGAP"] != nil ? [0,2][Int.random(in: 0..<2, using: &r)] : Int.random(in: 0..<3, using: &r)
                    if kind == 1 { m.reconcile(with: rest) }
                    if kind == 2 { m.reconcile(with: rest + [win(s, old), win(s, new)]) }
                    front[s] = new
                    m.reconcile(with: shown())
                    log.append("\(old)->\(new) \(["direct", "neither", "both"][kind])")
                }
                let ids = m.windows.map(\.id)
                if Set(ids).count != ids.count { fail("dup queue"); break steps }
                if m.groups.contains(where: { Set($0.ids).count != $0.ids.count }) { fail("dup group"); break steps }
                let want = order.filter { !hidden.contains(pids[$0]) }.map { front[$0] }
                if m.selectedID != front[sel] { fail("selection"); break steps }
                if Set(ids) != Set(want) { fail("contents"); break steps }
                if ids != want { fail("order"); break steps }
                let g = Set(group.filter { !hidden.contains(pids[$0]) }.map { front[$0] })
                let have = Set(m.groups.flatMap(\.ids))
                if g.count > 1 ? have != g : !have.isEmpty { fail("group"); break steps }
            }
        }
        for (k, v) in bad.sorted(by: { $0.key < $1.key }) { print("FUZZ \(k): \(v) first \(first[k]!)") }
        XCTAssertTrue(bad.isEmpty)
    }
}
