import Foundation
import simd
import CoreGraphics

enum CityError: Error { case invalid, unavailable, missing }

struct CityBytes {
    private let data: Data
    private(set) var index: Int
    var remaining: Int { data.endIndex - index }

    init(_ data: Data) {
        self.data = data
        index = data.startIndex
    }
    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw CityError.invalid }
        defer { index += count }
        return data[index..<(index + count)]
    }
    mutating func byte() throws -> Int {
        guard remaining > 0 else { throw CityError.invalid }
        defer { index += 1 }
        return Int(data[index])
    }
    mutating func little<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard remaining >= size else { throw CityError.invalid }
        defer { index += size }
        return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: index - data.startIndex, as: T.self)) }
    }
    mutating func double() throws -> Double { Double(bitPattern: try little(UInt64.self)) }
    mutating func number() throws -> Int {
        var result = 0
        for shift in stride(from: 0, through: 56, by: 7) {
            let b = try byte()
            result |= (b & 127) << shift
            if b < 128 { return result }
        }
        throw CityError.invalid
    }
    mutating func signed() throws -> Int {
        let n = try number()
        return (n >> 1) ^ -(n & 1)
    }
    mutating func bytes() throws -> Data { try take(number()) }
}

// A server that ignores Range can otherwise send an entire global archive.
private final class CityTransferLimit: NSObject, URLSessionDownloadDelegate {
    let limit: Int64
    init(_ count: Int) { limit = Int64(count) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

// Public archive ranges can identify an area. Never store fixes or credentials.
actor CityStore {
    static let shared = CityStore()
    static let local = CityStore(cacheOnly:true)
    private let folder: URL
    private let limit: Int
    private let cacheOnly: Bool
    private let client: URLSession
    private var bytesUsed: Int?
    private let files = FileManager.default
    static let catalog = "https://overturemaps-extras-us-west-2.s3.us-west-2.amazonaws.com"

    init(folder: URL = URL.cachesDirectory.appending(path: "Tricorder/City-v1"),
         limit: Int = 512 * 1024 * 1024, cacheOnly: Bool = false) {
        self.folder = folder
        self.limit = limit
        self.cacheOnly = cacheOnly
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 40
        client = URLSession(configuration: config)
    }

    private func store(_ data: Data, at url: URL) {
        guard data.count <= limit else { return }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let old = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try data.write(to: url, options: .atomic)
            if let total = bytesUsed, total + data.count - old <= limit {
                bytesUsed = total + data.count - old
                return
            }
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let items = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                .compactMap { file -> (URL, Date, Int)? in
                    guard let info = try? file.resourceValues(forKeys: keys),
                          let size = info.fileSize, let date = info.contentModificationDate else { return nil }
                    return (file, date, size)
                }
            var total = items.reduce(0) { $0 + $1.2 }
            if total > limit {
                for (file, _, size) in items.sorted(by: { $0.1 < $1.1 }) where file.lastPathComponent != url.lastPathComponent && file.lastPathComponent != "release" {
                    try files.removeItem(at: file)
                    total -= size
                    if total <= limit * 9 / 10 { break }
                }
            }
            bytesUsed = total
        } catch { bytesUsed = nil }
    }

    // Overture retires old archives. Refresh the release identifier once a
    // week and keep using the last local one if the catalog cannot be reached.
    func release() async throws -> String {
        let file = folder.appending(path: "release")
        let prior = (try? String(contentsOf: file, encoding: .utf8)).flatMap {
            $0.range(of: #"^\d{4}-\d{2}-\d{2}\.\d+$"#, options:.regularExpression) != nil ? $0 : nil
        }
        if let prior, let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           cacheOnly || date.timeIntervalSinceNow > -604800 { return prior }
        do {
            guard !cacheOnly else { throw CityError.unavailable }
            let url = URL(string: Self.catalog + "/?list-type=2&prefix=tiles%2F&delimiter=%2F")!
            let (data, _) = try await client.data(from: url)
            let xml = String(decoding: data, as: UTF8.self)
            let versions = xml.components(separatedBy: "tiles/").compactMap { text -> String? in
                guard let range = text.range(of: #"^\d{4}-\d{2}-\d{2}\.\d+(?=/)"#, options: .regularExpression) else { return nil }
                return String(text[range])
            }
            guard let version = versions.max() else { throw CityError.invalid }
            store(Data(version.utf8), at: file)
            return version
        } catch {
            try Task.checkCancellation()
            guard let prior else { throw error }
            return prior
        }
    }

    func read(_ url: URL, key: String, offset: Int, length: Int) async throws -> Data {
        try Task.checkCancellation()
        guard (1...16_777_216).contains(length), offset >= -length, offset < 1 << 50 else { throw CityError.invalid }
        let file = folder.appending(path: "\(key)_\(offset)_\(length)")
        if let data = try? Data(contentsOf: file), data.count == length {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -86400 {
                try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            }
            return data
        }
        guard !cacheOnly else { throw CityError.unavailable }
        let range = offset < 0 ? "-\(length)" : "\(offset)-\(offset + length - 1)"
        var request = URLRequest(url: url)
        request.setValue("bytes=" + range, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (temp, response) = try await client.download(for: request, delegate:CityTransferLimit(length))
        defer { try? files.removeItem(at: temp) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CityError.unavailable }
        if http.statusCode == 404 { throw CityError.missing }
        guard http.statusCode == 206, let header = http.value(forHTTPHeaderField: "Content-Range"),
              let size = Int(header.split(separator: "/").last ?? ""), size >= length,
              header == "bytes \(offset < 0 ? "\(size-length)-\(size-1)" : range)/\(size)",
              try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize == length else { throw CityError.invalid }
        let data = try Data(contentsOf: temp)
        store(data, at: file)
        return data
    }
}

struct CityArea: Sendable {
    let center: GeoPoint
    let radius: Double
    var sw: GeoPoint { center.offset(east: -radius, north: -radius) }
    var ne: GeoPoint { center.offset(east: radius, north: radius) }
    var bounds: CGRect { CGRect(x: -radius, y: -radius, width: radius*2, height: radius*2) }
}

struct CityBuilding: Sendable {
    typealias XY = SIMD2<Double>
    let rings: [[XY]]
    let box: CGRect
    let id: String
    let parent: String?
    let base: Double
    var height: Double?
    var estimated: Bool

    init?(_ rings: [[XY]], height: Double?, base: Double = 0, id: String = "", parent: String? = nil, estimated: Bool = false) {
        guard let first = rings.first?.first else { return nil }
        var lo = first, hi = first
        for ring in rings {
            for p in ring {
                guard p.x.isFinite, p.y.isFinite else { return nil }
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }
        guard hi.x > lo.x, hi.y > lo.y, hi.x-lo.x < 10000, hi.y-lo.y < 10000 else { return nil }
        self.rings = rings
        box = CGRect(x: lo.x, y: lo.y, width: hi.x-lo.x, height: hi.y-lo.y)
        self.id = id
        self.parent = parent
        let validatedBase = base.isFinite && base >= 0 && base < 1000 ? base : 0
        self.base = validatedBase
        self.height = height.flatMap { $0 > validatedBase && $0 <= 1000 ? $0 : nil }
        self.estimated = estimated
    }
}

struct CityBatch: Sendable {
    var buildings: [CityBuilding] = []
    var partial = false
}
