import SwiftUI

extension CityCloud {
    func readout(at focus: GeoPoint) -> String {
        let p = focus.relative(to:origin) - offset
        var highest: CityBuilding?
        for block in blocks {
            let b = block.building
            guard b.box.contains(CGPoint(x:p.x,y:p.y)), b.contains(p) else { continue }
            if highest == nil || (b.height ?? 0) > (highest?.height ?? 0) { highest = b }
        }
        guard let highest else { return "BUILDING HEIGHT" }
        guard let h = highest.height else { return "HEIGHT UNKNOWN" }
        return (highest.estimated ? "EST. " : "LISTED ") + String(format:"%.1f m",h)
    }

    func draw(_ ctx: inout GraphicsContext, projection p: NavProjection, focus: GeoPoint, pitch: Double) {
        let delta = origin.relative(to:focus)
        let scale = p.radius/p.range
        let s = sin(pitch), c = cos(pitch)
        let xStep = p.cosine*scale, yStep = p.sine*scale
        let start = p.point(delta,pitch:pitch)
        let w = p.center.x*2, h = p.center.y*2
        let size = max(0.95,min(1.8,p.radius/120))
        var bands = [[CGRect]](repeating:[],count:25)
        points.withUnsafeBufferPointer { buffer in
            for block in blocks {
                let v = p.point(block.center+delta,pitch:pitch)
                let pad = block.radius*scale + size
                guard v.x >= -pad, v.x <= w+pad, v.y >= -pad,
                      v.y <= h + pad + (block.building.height ?? 0)*c*scale else { continue }
                for i in block.points {
                    let point = buffer[i]
                    let x = start.x + Double(point.x)*xStep - Double(point.y)*yStep
                    guard x >= 0, x <= w else { continue }
                    let y = start.y - (Double(point.x)*yStep + Double(point.y)*xStep)*s - Double(point.z)*c*scale
                    guard y >= 0, y <= h else { continue }
                    bands[Int(point.w)].append(CGRect(x:x-size/2,y:y-size/2,width:size,height:size))
                }
            }
        }
        ctx.withCGContext { cg in
            for i in bands.indices where !bands[i].isEmpty {
                let color = i == 0 ? Color(white:0.55,opacity:0.64) : TerrainPalette.color(Double(i-1)/23)
                guard let ink = color.cgColor else { continue }
                cg.setFillColor(ink)
                cg.fill(bands[i])
            }
        }
    }
}
