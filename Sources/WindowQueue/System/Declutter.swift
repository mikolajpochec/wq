import CoreGraphics

/// Works out how to make every window visible while changing as little as possible.
///
/// Tiling throws the windows' own frames away; decluttering keeps them as the starting point. The
/// area is cut in two again and again — a vertical or horizontal line, wherever it crosses the
/// windows least — until every window has a cell of its own. A window that already fits its cell
/// stays exactly where it is, one that pokes out is slid back in, and only one that is larger than
/// its cell is made smaller, and then only along the side that does not fit.
enum Declutter {
    /// - Parameters:
    ///   - frames: the windows' current frames, all in one coordinate space.
    ///   - area: the room to keep them in, in that same space.
    ///   - gap: room to leave between two windows that had to be pulled apart.
    ///   - minimumSize: the smallest a window is made, room permitting.
    ///   - preferred: the size each window should have if there is room, which its frame is taken to
    ///     have already: the other windows give way first.
    ///   - limits: the sizes each window accepts. They are kept to whenever the windows can all have
    ///     them side by side; where they cannot, all shrink alike, below what they accept.
    /// - Returns: a frame for each window, in the same order; none of them overlap.
    static func arrange(_ frames: [CGRect], in area: CGRect, gap: CGFloat = 0,
                        minimumSize: CGSize = CGSize(width: 320, height: 220),
                        preferred: [PreferredSize?] = [], limits: [SizeLimits] = []) -> [CGRect] {
        guard !frames.isEmpty, area.width > 0, area.height > 0 else { return frames }
        let limits = frames.indices.map { limits[safe: $0] ?? .none }
        let aims = frames.indices.map { preferred[safe: $0] ?? nil }
        let fitted = zip(frames, limits).map { fit(accepted($0, limits: $1), into: area, preferred: nil, limits: $1) }
        // Nothing covers anything: whatever needed pulling on screen has been, and the rest stays.
        guard overlaps(fitted) else { return fitted }
        var job = Job(frames: fitted, limits: limits, preferred: aims, gap: gap, minimumSize: minimumSize)
        job.settleNeeds(in: area)

        let first = job.arranged(in: area)
        // The cheapest cuts can leave slivers of windows that would all be a good size in a grid.
        guard let even = job.evenNeeds(in: area), job.scale(of: first) < 0.75 * even.scale else { return first }
        job.packing = even.packing
        let second = job.arranged(in: area)
        return job.scale(of: second) > job.scale(of: first) && job.shortfall(second) <= job.shortfall(first) + 1 ? second : first
    }

    /// The windows that take part, out of those asked for. The ones on screen, on a desktop. A
    /// window on a space that is not one of the desktops is in macOS fullscreen or Split View. It
    /// has that screen to itself and does not take another size.
    static func candidates(_ windows: [ManagedWindow], onScreen: Set<CGWindowID>, spaceOrder: [UInt64]) -> [ManagedWindow] {
        windows.filter { window in
            guard !window.isMinimized, onScreen.contains(window.id) else { return false }
            guard let space = window.spaceID, !spaceOrder.isEmpty else { return true }
            return spaceOrder.contains(space)
        }
    }

    /// The frame a window is taken to have before anything is moved, in Cocoa screen coordinates.
    /// - Parameter cell: for a window filling the screen on a visit from its layout, its place in
    ///   that layout. The size of the screen is not one to keep.
    static func start(_ frame: CGRect, preferred: PreferredSize?, isTiled: Bool, cell: CGRect?, in area: CGRect) -> CGRect {
        // A tiled window already has as much of its preferred size as its layout could give it.
        if isTiled, cell == nil { return frame }
        let home = isTiled ? cell ?? frame : frame
        return preferred?.applied(to: home, in: area) ?? home
    }

    /// The frame to ask for so that a window that will come out bigger than its cell, or smaller,
    /// still lies inside the area.
    static func kept(_ frame: CGRect, limits: SizeLimits, in area: CGRect) -> CGRect {
        fit(accepted(frame, limits: limits), into: area)
    }

    /// Arranges the windows and puts them in place. One that lands at another size than asked shows
    /// what it accepts, and the arrangement is made again with that, a few times at most, since
    /// making room can squeeze another window below its own limits in turn.
    /// - Parameters:
    ///   - current: where the windows are now.
    ///   - starts: the frames to change as little as possible.
    ///   - place: gives a window a frame, and returns where it landed if that can be told.
    ///   - learn: takes in the size a window took instead of the one asked for, and returns its
    ///     limits when that told anything new or the window has to be put in place again.
    /// - Returns: the windows that were given another frame.
    @discardableResult
    static func settle(_ current: [CGRect], starts: [CGRect], in area: CGRect, gap: CGFloat,
                       preferred: [PreferredSize?] = [], limits: [SizeLimits],
                       place: (Int, CGRect) -> CGRect?,
                       learn: (Int, CGSize, CGSize) -> SizeLimits?) -> Set<Int> {
        var current = current, limits = limits
        var moved = Set<Int>()
        for pass in 0...3 {
            let targets = arrange(starts, in: area, gap: gap, preferred: preferred, limits: limits)
            var refused: [(index: Int, asked: CGSize, landed: CGSize)] = []
            for (index, cell) in targets.enumerated() {
                let target = kept(cell, limits: limits[index], in: area)
                guard !WindowTiler.matches(current[index], target) else { continue }
                moved.insert(index)
                let landed = place(index, target)
                current[index] = landed ?? target
                if let landed, SizeLimits.isRefusal(asked: target.size, landed: landed.size) {
                    refused.append((index, target.size, landed.size))
                }
            }
            guard pass < 3 else { break }
            var learnt = false
            for (index, asked, landed) in refused {
                guard let more = learn(index, asked, landed) else { continue }
                limits[index] = more
                learnt = true
                // Finding out may have resized it, so it is put in place again in any case.
                current[index] = .null
            }
            guard learnt else { break }
        }
        return moved
    }

    /// Whether any two frames cover a visible part of each other; touching edges do not count.
    static func overlaps(_ frames: [CGRect]) -> Bool {
        for i in frames.indices {
            for j in frames.indices where j > i {
                let common = frames[i].intersection(frames[j])
                if !common.isNull, common.width > 1, common.height > 1 { return true }
            }
        }
        return false
    }

    /// The frame moved the least it takes to lie inside the cell, shrunk only where it is too big.
    static func fit(_ frame: CGRect, into cell: CGRect) -> CGRect {
        let width = min(frame.width, cell.width)
        let height = min(frame.height, cell.height)
        let x = min(max(frame.minX, cell.minX), cell.maxX - width)
        let y = min(max(frame.minY, cell.minY), cell.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The same for a window that prefers a size, or accepts only some. One that had to be shrunk
    /// keeps its proportions, and stops at its smallest if the cell has room for that.
    private static func fit(_ frame: CGRect, into cell: CGRect, preferred: PreferredSize?, limits: SizeLimits) -> CGRect {
        let plain = fit(frame, into: cell)
        guard plain.size != frame.size else { return plain }
        var size = plain.size
        if let preferred, preferred.ratio != nil { size = preferred.box(in: size) }
        if limits.aspect != nil { size = limits.fitted(in: size) }
        size = CGSize(width: max(size.width, limits.min.width), height: max(size.height, limits.min.height))
        return fit(CGRect(x: frame.minX, y: frame.minY, width: size.width, height: size.height), into: cell)
    }

    /// The frame at the nearest size the window accepts.
    private static func accepted(_ frame: CGRect, limits: SizeLimits) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY,
               width: max(min(frame.width, limits.max.width), limits.min.width),
               height: max(min(frame.height, limits.max.height), limits.min.height))
    }

    /// How much more a change to a window with a preferred size weighs than to one without.
    private static let preferredWeights: [CGFloat] = [20, 1000]

    private enum Axis: CaseIterable { case x, y }

    /// Answers how little room windows can be packed into, given the least each needs.
    private struct Packing {
        let needs: [CGSize]
        let gap: CGFloat
        /// Which of the different needs each window has, and how much one of them adds to a key of `fronts`.
        private var steps: [Int] = []
        /// For every mix of needs, the smallest boxes that hold it, from narrow to wide. Empty when
        /// packing into rows and columns, which is quicker, is good enough.
        private var fronts: [[CGSize]] = []

        /// The biggest number of mixes that is searched in full. Eight windows, all different.
        private static let mostMixes = 256
        /// Rounding that does not count.
        private static let slack: CGFloat = 1e-6

        /// Nil when the windows are not known to fit in the area.
        init?(needs: [CGSize], gap: CGFloat, in area: CGSize, thorough: Bool = true) {
            self.needs = needs
            self.gap = gap
            guard needs.allSatisfy({ $0.width <= area.width + Self.slack && $0.height <= area.height + Self.slack }),
                  needs.reduce(0, { $0 + ($1.width + gap) * ($1.height + gap) }) <= (area.width + gap) * (area.height + gap) + 1
            else { return nil }
            if fits(Array(needs.indices), in: area) { return }
            guard thorough, search(within: area), fits(Array(needs.indices), in: area) else { return nil }
        }

        func fits(_ members: [Int], in size: CGSize) -> Bool {
            extent(members, along: .x, across: size.height) <= size.width + Self.slack
                || extent(members, along: .y, across: size.width) <= size.height + Self.slack
        }

        /// The least room the windows need along the axis with `across` to share the other way;
        /// infinite when they do not fit in that at all.
        func extent(_ members: [Int], along axis: Axis, across: CGFloat) -> CGFloat {
            guard fronts.isEmpty else {
                let front = fronts[members.reduce(0) { $0 + steps[$1] }]
                return axis == .x ? front.first { $0.height <= across + Self.slack }?.width ?? .infinity
                    : front.last { $0.width <= across + Self.slack }?.height ?? .infinity
            }
            guard let lines = lines(members, along: axis, across: across) else { return .infinity }
            return lines.reduce(-gap) { $0 + length($1[0], axis) + gap }
        }

        private func length(_ index: Int, _ axis: Axis) -> CGFloat {
            axis == .x ? needs[index].width : needs[index].height
        }

        /// The windows in lines across the axis, the longest first and each in the first line with
        /// room for it.
        func lines(_ members: [Int], along axis: Axis, across: CGFloat) -> [[Int]]? {
            let other: Axis = axis == .x ? .y : .x
            var lines: [[Int]] = [], used: [CGFloat] = []
            for index in members.sorted(by: { (length($0, axis), $1) > (length($1, axis), $0) }) {
                let need = length(index, other)
                guard need <= across + Self.slack else { return nil }
                if let line = used.firstIndex(where: { $0 + gap + need <= across + Self.slack }) {
                    lines[line].append(index)
                    used[line] += gap + need
                } else {
                    lines.append([index])
                    used.append(need)
                }
            }
            return lines
        }

        /// Every way to take some of the windows, those with the same need being interchangeable. Nil
        /// where the mixes of needs have not been worked out.
        func parts(of members: [Int]) -> [[Int]]? {
            guard !fronts.isEmpty else { return nil }
            var parts: [[Int]] = [[]]
            for kind in Dictionary(grouping: members, by: { steps[$0] }).sorted(by: { $0.key < $1.key }) {
                parts = parts.flatMap { part in (0...kind.value.count).map { part + kind.value.prefix($0) } }
            }
            return parts.filter { !$0.isEmpty && $0.count < members.count }
        }

        /// Works out every way to put two boxes side by side or one above the other, from single
        /// windows up. Windows with the same need are interchangeable, which keeps the mixes few.
        private mutating func search(within area: CGSize) -> Bool {
            var kinds: [CGSize] = [], counts: [Int] = []
            let kindOf = needs.map { need -> Int in
                if let kind = kinds.firstIndex(of: need) {
                    counts[kind] += 1
                    return kind
                }
                kinds.append(need)
                counts.append(1)
                return kinds.count - 1
            }
            var places: [Int] = [], mixes = 1
            for count in counts {
                places.append(mixes)
                mixes *= count + 1
                guard mixes <= Self.mostMixes else { return false }
            }
            func isPart(_ part: Int, of mix: Int) -> Bool {
                counts.indices.allSatisfy { part / places[$0] % (counts[$0] + 1) <= mix / places[$0] % (counts[$0] + 1) }
            }
            var found = [[CGSize]](repeating: [], count: mixes)
            for (kind, place) in places.enumerated() { found[place] = [kinds[kind]] }
            var boxes: [CGSize] = []
            for mix in 1..<mixes where found[mix].isEmpty {
                boxes.removeAll(keepingCapacity: true)
                for part in 1..<max(mix / 2 + 1, 1) where isPart(part, of: mix) {
                    for a in found[part] {
                        for b in found[mix - part] {
                            let beside = CGSize(width: a.width + gap + b.width, height: max(a.height, b.height))
                            if beside.width <= area.width + Self.slack { boxes.append(beside) }
                            let below = CGSize(width: max(a.width, b.width), height: a.height + gap + b.height)
                            if below.height <= area.height + Self.slack { boxes.append(below) }
                        }
                    }
                }
                boxes.sort { ($0.width, $0.height) < ($1.width, $1.height) }
                var front: [CGSize] = []
                for box in boxes where box.height < (front.last?.height ?? .infinity) { front.append(box) }
                found[mix] = front
            }
            steps = kindOf.map { places[$0] }
            fronts = found
            return true
        }
    }

    /// One arrangement being worked out.
    private struct Job {
        let frames: [CGRect]
        let limits: [SizeLimits]
        let preferred: [PreferredSize?]
        var gap: CGFloat
        let minimumSize: CGSize
        /// What each window gets at the very least, every cut leaving room for it on both sides.
        var packing: Packing!
        /// Whether that includes the preferred sizes in full.
        private var keepsPreferred = false
        private var weight: CGFloat = 1

        init(frames: [CGRect], limits: [SizeLimits], preferred: [PreferredSize?], gap: CGFloat, minimumSize: CGSize) {
            self.frames = frames
            self.limits = limits
            self.preferred = preferred
            self.gap = gap
            self.minimumSize = minimumSize
        }

        /// The least to give each window. What it accepts, and `scale` times the smallest useful size
        /// unless the window is smaller than that already.
        private func needs(_ scale: CGFloat, keepingPreferred: Bool, in area: CGRect) -> [CGSize] {
            frames.indices.map { index in
                let frame = frames[index].size
                if keepingPreferred, preferred[index] != nil { return frame }
                return CGSize(width: max(min(limits[index].min.width, area.width), min(minimumSize.width * scale, frame.width)),
                              height: max(min(limits[index].min.height, area.height), min(minimumSize.height * scale, frame.height)))
            }
        }

        /// Settles on the most that can be promised to every window.
        mutating func settleNeeds(in area: CGRect) {
            if preferred.contains(where: { $0 != nil }) {
                packing = Packing(needs: needs(1, keepingPreferred: true, in: area), gap: gap, in: area.size)
                keepsPreferred = packing != nil
            }
            // What windows accept comes before a useful size for the ones that take any.
            let least: CGFloat = 0.05
            if packing == nil, Packing(needs: needs(least, keepingPreferred: false, in: area), gap: gap, in: area.size) != nil {
                for scale in [1, 0.8, 0.6, 0.4, 0.2, least] where packing == nil {
                    packing = Packing(needs: needs(scale, keepingPreferred: false, in: area), gap: gap, in: area.size)
                }
            }
            guard packing == nil else { return }
            // Not even that. All shrink alike.
            let whole = needs(1, keepingPreferred: false, in: area)
            func shrunk(_ scale: CGFloat) -> Packing? {
                Packing(needs: whole.map { CGSize(width: $0.width * scale, height: $0.height * scale) },
                        gap: gap, in: area.size, thorough: false)
            }
            // An area too small for the gaps alone does without them.
            if shrunk(0.001) == nil { gap = 0 }
            packing = Job.largest(from: 0, to: 1, shrunk)?.packing ?? shrunk(0)
        }

        /// The largest scale, near enough, at which there is a packing.
        private static func largest(from low: CGFloat, to high: CGFloat,
                                    _ packing: (CGFloat) -> Packing?) -> (scale: CGFloat, packing: Packing)? {
            if let all = packing(high) { return (high, all) }
            var low = low, high = high
            var best: (scale: CGFloat, packing: Packing)?
            for _ in 0..<12 {
                let middle = (low + high) / 2
                if let found = packing(middle) {
                    best = (middle, found)
                    low = middle
                } else {
                    high = middle
                }
            }
            return best
        }

        /// How large all the windows free to give way could be at once, and what to promise each
        /// for them to come close to it. Nil where a preferred size is not to be had in full. The
        /// windows without one are then the ones to shrink.
        func evenNeeds(in area: CGRect) -> (scale: CGFloat, packing: Packing)? {
            guard keepsPreferred || preferred.allSatisfy({ $0 == nil }) else { return nil }
            func packing(_ scale: CGFloat) -> Packing? {
                Packing(needs: needs(scale, keepingPreferred: keepsPreferred, in: area), gap: gap, in: area.size, thorough: false)
            }
            let most = frames.map { max($0.width / minimumSize.width, $0.height / minimumSize.height) }.max() ?? 1
            guard most > 1, let best = Job.largest(from: 1, to: most, packing), let close = packing(best.scale * 0.95)
            else { return nil }
            return (best.scale, close)
        }

        /// How large the smallest window came out, in terms of the smallest useful size. One that
        /// kept its own size does not count.
        func scale(of out: [CGRect]) -> CGFloat {
            frames.indices.filter { preferred[$0] == nil }.reduce(CGFloat.infinity) { least, index in
                let old = frames[index].size, new = out[index].size
                return min(least, new.width < old.width - 1 ? new.width / minimumSize.width : .infinity,
                           new.height < old.height - 1 ? new.height / minimumSize.height : .infinity)
            }
        }

        /// How much of the preferred sizes was lost.
        func shortfall(_ out: [CGRect]) -> CGFloat {
            preferred.indices.filter { preferred[$0] != nil }.reduce(0) {
                $0 + max(0, frames[$1].width - out[$1].width) + max(0, frames[$1].height - out[$1].height)
            }
        }

        mutating func arranged(in area: CGRect) -> [CGRect] {
            // Where that does not get them their size, once more at the others' greater expense.
            var best: [CGRect]?
            for weight in preferredWeights {
                self.weight = weight
                var out = frames
                place(Array(frames.indices), in: area, into: &out)
                if best == nil || shortfall(out) < shortfall(best!) - 1 { best = out }
                if shortfall(best!) <= 1 { break }
            }
            return best ?? frames
        }

        private func fitted(_ index: Int, in cell: CGRect) -> CGRect {
            fit(frames[index], into: cell, preferred: preferred[index], limits: limits[index])
        }

        private func place(_ indices: [Int], in cell: CGRect, into out: inout [CGRect]) {
            guard indices.count > 1 else {
                if let only = indices.first { out[only] = fitted(only, in: cell) }
                return
            }
            // Cells that already hold their windows without a clash need no cutting at all.
            if !overlaps(indices.map { fitted($0, in: cell) }) {
                for index in indices { out[index] = fitted(index, in: cell) }
                return
            }
            guard let split = bestSplit(indices, in: cell) else { return }
            let (first, second) = halves(of: cell, along: split.axis, at: split.line, gap: gap)
            place(split.before, in: first, into: &out)
            place(split.after, in: second, into: &out)
        }

        /// The cut, along either axis and between any two neighbours in order, that disturbs the
        /// windows least. Two things are weighed. How much each window changes to fit its side, and how
        /// crowded each side is left, since windows wanting more room than their side has will have to
        /// share it later. The crowding term is lowest when each side gets room in proportion to what its
        /// windows want, which is what spreads a pile of maximized windows out evenly.
        ///
        /// Only cuts that leave every window what it needs count. Where the order the windows stand in
        /// allows none, they change places.
        private func bestSplit(_ indices: [Int], in cell: CGRect) -> Split? {
            var best: Split?
            let yields = indices.contains { preferred[$0] != nil }
            var wanted = [CGFloat](repeating: 0, count: frames.count)
            for index in indices { wanted[index] = area(fit(frames[index], into: cell)) }

            func consider(_ axis: Axis, _ before: [Int], _ after: [Int], isThorough: Bool) {
                let lower = { (r: CGRect) in axis == .x ? r.minX : r.minY }
                let upper = { (r: CGRect) in axis == .x ? r.maxX : r.maxY }
                let start = lower(cell), end = upper(cell)
                let across = axis == .x ? cell.height : cell.width
                let low = start + packing.extent(before, along: axis, across: across) + gap / 2
                guard low < end else { return }
                let last = end - packing.extent(after, along: axis, across: across) - gap / 2
                guard low <= last + 1e-5 else { return }
                // Equal in exact arithmetic when the cell is only just big enough; keep rounding out.
                let high = max(low, last)
                let wantBefore = before.reduce(0) { $0 + wanted[$1] }
                let wantAfter = after.reduce(0) { $0 + wanted[$1] }
                // Window edges, where a window stops having to move; the share in proportion to what
                // each side wants; and a spread between the bounds for everything in between.
                var lines = isThorough ? (0...16).map { low + (high - low) * CGFloat($0) / 16 } : [low, high]
                lines.append(start + (end - start) * wantBefore / max(wantBefore + wantAfter, 1))
                if isThorough {
                    lines += before.map { upper(frames[$0]) + gap / 2 }
                    lines += after.map { lower(frames[$0]) - gap / 2 }
                    // Where a window with a preferred size just gets it, against either end of the cell.
                    for index in indices where preferred[index] != nil {
                        let side = axis == .x ? frames[index].width : frames[index].height
                        lines += [start + side + gap / 2, end - side - gap / 2]
                    }
                }
                for candidate in lines {
                    let line = min(max(candidate, low), high)
                    let (first, second) = halves(of: cell, along: axis, at: line, gap: gap)
                    var cost: CGFloat = 0
                    for (side, members, want) in [(first, before, wantBefore), (second, after, wantAfter)] {
                        for index in members {
                            let disturbed = change(frames[index], fitted(index, in: side))
                            cost += disturbed * (preferred[index] == nil ? 1 : weight)
                        }
                        let room = max(area(side), 1)
                        let crowding = max(0, want - room)
                        // Windows with no preferred size are the ones to be squeezed next to one that has.
                        let givesWay = yields && members.allSatisfy { preferred[$0] == nil }
                        cost += crowding * crowding / room / (givesWay ? weight : 1)
                    }
                    if best == nil || cost < best!.cost - 0.5 {
                        best = Split(axis: axis, line: line, before: before, after: after, cost: cost)
                    }
                }
            }

            for axis in Axis.allCases {
                let middle = { (i: Int) in axis == .x ? frames[i].minX + frames[i].maxX : frames[i].minY + frames[i].maxY }
                let sorted = indices.sorted { (middle($0), $0) < (middle($1), $1) }
                for k in 1..<sorted.count {
                    consider(axis, Array(sorted[..<k]), Array(sorted[k...]), isThorough: true)
                }
            }
            if best != nil { return best }
            for (axis, before) in regroupings(indices, in: cell) {
                consider(axis, before, indices.filter { !before.contains($0) }, isThorough: false)
            }
            return best
        }

        /// Ways to part the windows with no regard to where they are. All of them for a few windows,
        /// for more the ones their packing is made of or tells apart.
        private func regroupings(_ indices: [Int], in cell: CGRect) -> [(Axis, [Int])] {
            if let parts = packing.parts(of: indices) { return parts.flatMap { [(.x, $0), (.y, $0)] } }
            guard indices.count > 8 else {
                return (1..<(1 << indices.count) - 1).flatMap { mask -> [(Axis, [Int])] in
                    let part = indices.indices.filter { mask >> $0 & 1 == 1 }.map { indices[$0] }
                    return [(.x, part), (.y, part)]
                }
            }
            var parts: [(Axis, [Int])] = []
            for axis in Axis.allCases {
                let other: Axis = axis == .x ? .y : .x
                guard let lines = packing.lines(indices, along: axis, across: axis == .x ? cell.height : cell.width) else { continue }
                // A part and the rest, either way round.
                let ways = lines.count > 1 ? lines.map { (axis, $0) } : indices.map { (other, [$0]) }
                for (way, part) in ways { parts += [(way, part), (way, indices.filter { !part.contains($0) })] }
            }
            return parts
        }
    }

    /// The two cells either side of a cut, a gap apart.
    private static func halves(of cell: CGRect, along axis: Axis, at line: CGFloat,
                               gap: CGFloat) -> (CGRect, CGRect) {
        let half = gap / 2
        switch axis {
        case .x:
            return (CGRect(x: cell.minX, y: cell.minY, width: line - half - cell.minX, height: cell.height),
                    CGRect(x: line + half, y: cell.minY, width: cell.maxX - line - half, height: cell.height))
        case .y:
            return (CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: line - half - cell.minY),
                    CGRect(x: cell.minX, y: line + half, width: cell.width, height: cell.maxY - line - half))
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : max(0, rect.width) * max(0, rect.height)
    }

    /// How much of the screen changes for a window going from one frame to the other: what it
    /// leaves plus what it newly covers. Moving and shrinking are measured alike.
    private static func change(_ from: CGRect, _ to: CGRect) -> CGFloat {
        area(from) + area(to) - 2 * area(from.intersection(to))
    }

    private struct Split {
        let axis: Axis
        let line: CGFloat
        let before: [Int]
        let after: [Int]
        let cost: CGFloat
    }
}
