import Foundation

@main struct CityChecks {
    static let center = GeoPoint(lat:30.65735, lon:104.07891)
    static func main() async throws {
        let area = CityArea(center:center,radius:2500)
        typealias XY = CityBuilding.XY
        func square(_ x: Double, _ y: Double = 0, _ side: Double = 20) -> [XY] {
            [XY(x,y),XY(x+side,y),XY(x+side,y+side),XY(x,y+side)]
        }
        let joined = CityOverture.stitch(CityBuilding([square(0)],height:42,id:"split")!,
                                         CityBuilding([square(15)],height:42,id:"split")!)
        precondition(joined.height == 42 && joined.box.width == 35 && joined.id == "split")
        precondition([5.0,17.0,28.0].allSatisfy { joined.contains(XY($0,10)) })
        let buildings = [
            CityBuilding([square(0)],height:248,id:"tower")!,
            CityBuilding([square(25)],height:nil,id:"missing")!,
            CityBuilding([square(50)],height:nil,id:"unknown")!,
            CityBuilding([square(75)],height:nil,id:"parent")!,
            CityBuilding([square(78,1,15)],height:98,base:15,id:"part",parent:"parent")!,
            CityBuilding([square(105),square(110,5,10)],height:36,id:"yard")!
        ]
        let fallback = [0.2,25.1,75.0,140.0].map { CityBuilding([square($0)],height:92,estimated:true)! }
        let merged = try CityDistrict.merge(buildings,fallback)
        precondition(merged.count == 7 && merged[0].height == 248 && !merged[0].estimated)
        precondition(merged[1].height == 92 && merged[1].estimated && merged[2].height == nil)
        precondition(merged[3].height == nil && merged[4].height == 98 && merged[4].base == 15)
        precondition(merged[5].contains(XY(107,5)) && !merged[5].contains(XY(113,7)))
        precondition(merged[6].estimated && merged[6].box.minX == 140)
        let district = CityDistrict(area:area, buildings:merged,partial:false)
        let cloud = try await CityCloud.sample(district,center:center,range:100,extent:300)
        precondition(cloud.listed == 3 && cloud.estimated == 2 && cloud.outlines == 2)
        precondition(cloud.points.contains { $0.z == 248 } && cloud.points.contains { $0.z == 92 })
        precondition(cloud.points.allSatisfy { $0.w != 0 || $0.z == 0 })
        precondition(!cloud.points.contains { $0.x > 110 && $0.x < 120 && $0.y > 5 && $0.y < 15 && $0.z == 36 })
        precondition(CityAtlas.name(west:100,north:35) == "e100_n35_e105_n30")
        precondition(CityAtlas.name(west:-5,north:-5) == "w005_s05_e000_s10")
        let tile = CityOverture.Tile(center)
        precondition(tile.x == 12928 && tile.y == 6724)
        for bytes in [Data(),Data([255]),Data(repeating:255,count:32)] {
            precondition((try? CityOverture.inflateGzip(bytes)) == nil)
        }
        let folder = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let miss = try await CityDistrict.load(area,store:CityStore(folder:folder,cacheOnly:true))
        precondition(miss.partial && miss.buildings.isEmpty)
        print("PASS height precedence, parts, courtyard, missing heights, point colours, tile names, empty cache")
        guard CommandLine.arguments.contains("--online") else { return }

        let live = try await CityDistrict.load(area,store:CityStore(folder:folder))
        precondition(!live.partial && live.buildings.count > 1000)
        let local = try await CityDistrict.load(area,store:CityStore(folder:folder,cacheOnly:true))
        precondition(!local.partial && live.buildings.count == local.buildings.count)
        let sample = try await CityCloud.sample(local,center:center,range:500,extent:2000)
        precondition(sample.estimated > 0 && sample.listed > 0 && sample.outlines > 0 && !sample.limited)
        let tower = GeoPoint(lat:30.658334,lon:104.079328).relative(to:center)
        let matches = local.buildings.filter { $0.contains(tower) }
        precondition(matches.contains { $0.height == 248 && !$0.estimated })
        precondition(!matches.contains { $0.estimated })
        print("PASS live and cache-only Chengdu 5 × 5 km, \(local.buildings.count) shapes, IFS Tower 1 at 248 m")
    }
}
