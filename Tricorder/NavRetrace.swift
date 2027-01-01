import Foundation
import simd

// Each recorded break is a hard boundary. A single fix can be shown on the
// overview, but cannot provide a line to follow.
struct TrailLeg: Identifiable {
    let id: Int
    let points: ArraySlice<NavFix>
    let distances: [Double]
    var length: Double { distances.last ?? 0 }
    var date: Date { points[points.startIndex].date }

    static func split(_ trail: Trail) -> [TrailLeg] {
        let samples = trail.samples
        var legs: [TrailLeg] = []
        var start = 0
        for end in 0...samples.count where end == samples.count || samples[end].newSegment {
            guard end > start else { continue }
            var distances = [0.0]
            for i in (start + 1)..<end {
                distances.append(distances[i - start - 1] + samples[i-1].point.vector(to: samples[i].point).meters)
            }
            legs.append(TrailLeg(id: legs.count, points: samples[start..<end], distances: distances))
            start = end
        }
        return legs
    }

    func point(at distance: Double) -> GeoPoint {
        var low = 0, high = distances.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if distances[mid] < distance { low = mid } else { high = mid }
        }
        let a = points[points.startIndex + low].point
        let b = points[points.startIndex + high].point
        let span = distances[high] - distances[low]
        let t = span > 0 ? min(1, max(0, (distance - distances[low]) / span)) : 0
        let v = b.relative(to: a) * t
        return a.offset(east: v.x, north: v.y)
    }
}

struct Retrace {
    enum State: Equatable { case waiting, following, offTrail, choose, arrived, gap }
    struct Match: Identifiable {
        let id: Int         // Index of the end of the matched edge in the outward recording
        let remaining: Double
        let offset: Double
    }

    let leg: TrailLeg
    private(set) var state: State = .waiting
    private(set) var match: Match?
    private(set) var choices: [Match] = []
    private var previous: Match?
    private var lastDate: Date?
    private var anchored = false

    init(leg: TrailLeg) { self.leg = leg }

    var nextPoint: GeoPoint? {
        guard state == .following, let match else { return nil }
        // Stay on the path and avoid aiming through a hairpin. A short
        // lookahead gives a useful heading even with closely spaced points.
        return leg.point(at: max(0, match.remaining - 12))
    }

    mutating func choose(_ candidate: Match) {
        guard choices.contains(where: { $0.id == candidate.id }) else { return }
        previous = candidate
        anchored = true
        choices = []
    }

    mutating func update(_ fix: NavFix, now: Date) {
        match = nil
        choices = []
        state = .waiting
        guard fix.usable(at: now), fix.accuracy <= 25, leg.length > 0 else { return }
        let tolerance = max(4, fix.accuracy)
        var nearest = Double.infinity
        var nearby: [Match] = []
        let start = leg.points.startIndex
        var a = leg.points[start].point.relative(to: fix.point)
        for i in 1..<leg.points.count {
            let b = leg.points[start + i].point.relative(to: fix.point)
            let delta = b - a
            let squared = simd_length_squared(delta)
            let t = squared > 0 ? min(1, max(0, -simd_dot(a, delta) / squared)) : 0
            let offset = simd_length(a + delta * t)
            a = b
            nearest = min(nearest, offset)
            if offset > nearest + tolerance { continue }
            let along = leg.distances[i-1] + t * (leg.distances[i] - leg.distances[i-1])
            nearby.append(Match(id: start + i, remaining: along, offset: offset))
        }
        // Keep distinct local minima along the recording, not a candidate for
        // every adjacent GPS sample on a straight stretch.
        let slack = max(3, tolerance * 0.6)
        let separation = max(22, tolerance * 2)
        var options: [Match] = []
        for m in nearby where m.offset <= nearest + slack {
            if let last = options.last, m.remaining - last.remaining < separation {
                if m.offset < last.offset { options[options.count - 1] = m }
            } else { options.append(m) }
        }
        guard let best = options.min(by: { $0.offset < $1.offset }) else { return }
        guard best.offset <= max(20, tolerance * 1.5) else {
            match = best
            state = .offTrail
            return
        }
        var selected = best
        if let previous {
            let travel = max(0, fix.date.timeIntervalSince(lastDate ?? fix.date))
            let limit = max(separation, min(120, travel * 3 + tolerance * 2))
            let local = options.filter { abs($0.remaining - previous.remaining) <= limit }
            if let same = local.min(by: { abs($0.remaining - previous.remaining) < abs($1.remaining - previous.remaining) }),
               anchored || local.count == 1 || abs(same.remaining - previous.remaining) < separation / 2 {
                selected = same
            } else {
                choices = options
                state = .choose
                return
            }
        } else if options.count > 1 {
            choices = options
            state = .choose
            return
        }
        anchored = false
        previous = selected
        lastDate = fix.date
        match = selected
        let arrival = min(10, max(5, tolerance))
        if selected.remaining <= arrival && selected.offset <= arrival {
            state = leg.id == 0 ? .arrived : .gap
        } else {
            state = .following
        }
    }
}
