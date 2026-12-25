import Foundation

/// The LUTs of this phone: the four in the app, and those imported or created.
///
/// On disk, per LUT: `<uuid>.lut` with the colours, already checked, and
/// `<uuid>.json` with name, origin and date. The `.lut` files are the truth: a
/// LUT exists when its file does. One that is damaged stays in the list, marked
/// (`LUTItem.isDamaged`); the others are not touched.
///
/// Any thread. The operations that write are quick but touch the disk: from a
/// screen use those of `CameraController`.
public final class LUTLibrary: @unchecked Sendable {
    // @unchecked: `items`, `tables` and `small` are touched only under `lock`,
    // which is never held while the disk works.
    public static let maxNameLength = 40
    /// The choice that is not a LUT; no LUT can take this name.
    public static let noneName = String(localized: "Nessuno")
    static let deletedName = String(localized: "LUT eliminato")

    public let root: URL
    private let write: @Sendable (Data, URL) throws -> Void
    private let read: @Sendable (URL) throws -> Data
    private let lock = NSLock()
    /// One change at a time, from the check of the name to the list. Taken
    /// before `lock`; recursive: `duplicate` adds.
    private let writer = NSRecursiveLock()
    private var items: [LUTItem] = []
    /// `table` is asked at every change of the settings. A table of 65 points
    /// is 4 MB: only the last ones used.
    private var tables = TableCache(limit: 4)
    /// For the thumbnails, 80 KB each: they never push out the ones above.
    private var small = TableCache(limit: 64)
    static let smallSize = 17

    public convenience init(root: URL) throws {
        try self.init(root: root, write: { try $0.write(to: $1, options: .atomic) }, read: { try Data(contentsOf: $0) })
    }

    /// - Parameters:
    ///   - write: tests fill the disk with this.
    ///   - read: the colours only; tests count and slow the reads.
    init(
        root: URL, write: @escaping @Sendable (Data, URL) throws -> Void,
        read: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) throws {
        self.root = root
        self.write = write
        self.read = read
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var found: [LUTItem] = []
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where file.pathExtension == "lut" {
            let id = file.deletingPathExtension().lastPathComponent
            let card = (try? Data(contentsOf: sidecar(id))).flatMap { try? JSONDecoder().decode(Card.self, from: $0) }
            found.append(
                LUTItem(
                    id: id, name: card?.name ?? String(localized: "LUT senza nome"), origin: card?.origin ?? .imported,
                    addedAt: card?.addedAt ?? .distantPast, isDamaged: !TableFile.isWhole(file)))
        }
        items = found.sorted { ($0.addedAt ?? .distantPast, $0.id) < ($1.addedAt ?? .distantPast, $1.id) }
    }

    // MARK: - Reading

    /// The app's own first, then the others from the oldest.
    public var all: [LUTItem] { LUTItem.builtIn + lock.withLock { items } }

    public func item(_ id: String) -> LUTItem? { all.first { $0.id == id } }

    /// The colours; `nil` = deleted, or the file cannot be read now
    /// (`LUTItem.isDamaged`): it is tried again at every call. The first time
    /// it reads the disk: not on the main thread.
    public func table(_ id: String) -> CubeLUT? {
        if let ready = readyTable(id) { return ready }
        guard let table = readFromDisk(id) else { return nil }
        return lock.withLock {
            // Deleted while it was being read.
            guard items.contains(where: { $0.id == id }) else { return nil }
            tables.keep(table, for: id)
            return table
        }
    }

    /// Without the disk; `nil` = ask `table`.
    func readyTable(_ id: String) -> CubeLUT? {
        if let builtIn = BuiltInLUT(rawValue: id) { return builtIn.table }
        return lock.withLock { tables.table(id) }
    }

    /// The same colours with fewer points, for the thumbnails.
    func smallTable(_ id: String) -> CubeLUT? {
        if let ready = lock.withLock({ small.table(id) }) { return ready }
        guard let whole = readyTable(id) ?? readFromDisk(id) else { return nil }
        let reduced = whole.size <= Self.smallSize ? whole : CubeLUT(size: Self.smallSize) { whole.color(for: $0) }
        lock.withLock {
            if BuiltInLUT(rawValue: id) != nil || items.contains(where: { $0.id == id }) { small.keep(reduced, for: id) }
        }
        return reduced
    }

    /// A file that cannot be read marks its LUT, one that can clears the mark.
    /// The LUT goes only with its file.
    private func readFromDisk(_ id: String) -> CubeLUT? {
        guard lock.withLock({ items.contains { $0.id == id } }) else { return nil }
        let url = file(id)
        let table = (try? read(url)).flatMap(TableFile.table)
        let isGone = table == nil && !FileManager.default.fileExists(atPath: url.path)
        lock.withLock {
            guard let position = items.firstIndex(where: { $0.id == id }) else { return }
            if isGone { items.remove(at: position) } else { items[position].isDamaged = table == nil }
        }
        return table
    }

    /// How many whole tables are in memory (tests).
    var tablesInMemory: Int { lock.withLock { tables.count } }

    // MARK: - Names

    /// The name as it would be saved, or why it cannot be.
    /// - Parameter id: the LUT being renamed: its own name is not taken.
    public func checkedName(_ name: String, except id: String? = nil) throws(LUTError) -> String {
        let clean = Self.clean(name)
        guard !clean.isEmpty else { throw .emptyName }
        guard clean.count <= Self.maxNameLength else { throw .nameTooLong }
        guard !isTaken(clean, except: id) else { throw .nameTaken }
        return clean
    }

    /// The name to propose for a file: its own, made free.
    public func freeName(from fileName: String) -> String {
        let base = Self.clean((fileName as NSString).deletingPathExtension)
        return Names.free(base.isEmpty ? "LUT" : base, limit: Self.maxNameLength) { isTaken($0, except: nil) }
    }

    /// The name to propose for a LUT made here: «Il mio 1», «Il mio 2»...
    public var nextCreatedName: String {
        Names.numbered(String(localized: "Il mio"), from: 1) { isTaken($0, except: nil) }
    }

    private func isTaken(_ name: String, except id: String?) -> Bool {
        Names.same(name, Self.noneName) || all.contains { $0.id != id && Names.same($0.name, name) }
    }

    /// One line, no spaces around, nothing invisible.
    private static func clean(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Import

    /// Reads a `.cube` chosen in File, without keeping it: to show it on the
    /// picture before «Importa e usa». Opens the security scope by itself. The
    /// file is not trusted: its size is checked before it is read.
    public static func read(_ url: URL) throws(LUTError) -> CubeLUT {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true
        else { throw .unreadable }
        guard (values.fileSize ?? 0) <= CubeLUT.maxFileBytes else { throw .tooLarge }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw .unreadable }
        defer { try? handle.close() }
        // One byte past the limit is enough to refuse one that grew meanwhile.
        var data = Data()
        while data.count <= CubeLUT.maxFileBytes {
            let more: Data?
            do {
                more = try handle.read(upToCount: min(1 << 20, CubeLUT.maxFileBytes + 1 - data.count))
            } catch {
                throw .unreadable
            }
            guard let more, !more.isEmpty else { break }
            data.append(more)
        }
        do throws(CubeError) {
            return try CubeLUT(cube: data)
        } catch {
            throw LUTError(error)
        }
    }

    // MARK: - Changes

    /// Keeps a table under a name. Nothing is left behind when it fails.
    @discardableResult
    public func add(
        _ table: CubeLUT, named name: String, origin: LUTItem.Origin, at date: Date = Date()
    ) throws(LUTError) -> LUTItem {
        writer.lock()
        defer { writer.unlock() }
        let item = LUTItem(id: UUID().uuidString, name: try checkedName(name), origin: origin, addedAt: date)
        do throws(LUTError) {
            // The table last: it is what makes the LUT exist.
            try save(card(of: item), to: sidecar(item.id))
            try save(TableFile.data(table), to: file(item.id))
        } catch {
            for url in [file(item.id), sidecar(item.id)] { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        lock.withLock {
            items.append(item)
            tables.keep(table, for: item.id)
        }
        return item
    }

    @discardableResult
    public func rename(_ id: String, to name: String) throws(LUTError) -> LUTItem {
        writer.lock()
        defer { writer.unlock() }
        let old = try editable(id)
        var item = LUTItem(id: id, name: try checkedName(name, except: id), origin: old.origin, addedAt: old.addedAt)
        try save(card(of: item), to: sidecar(id))
        lock.withLock {
            guard let position = items.firstIndex(where: { $0.id == id }) else { return }
            item.isDamaged = items[position].isDamaged
            items[position] = item
        }
        return item
    }

    /// «Il mio 1» → «Il mio 1 2».
    @discardableResult
    public func duplicate(_ id: String, at date: Date = Date()) throws(LUTError) -> LUTItem {
        writer.lock()
        defer { writer.unlock() }
        let source = try editable(id)
        guard let table = table(id) else { throw missing(id) }
        let name = Names.free(source.name, limit: Self.maxNameLength, always: true) { isTaken($0, except: nil) }
        return try add(table, named: name, origin: source.origin, at: date)
    }

    public func delete(_ id: String) throws(LUTError) {
        writer.lock()
        defer { writer.unlock() }
        _ = try editable(id)
        do {
            try FileManager.default.removeItem(at: file(id))
        } catch CocoaError.fileNoSuchFile {
        } catch {
            throw .cannotWrite
        }
        try? FileManager.default.removeItem(at: sidecar(id))
        lock.withLock {
            items.removeAll { $0.id == id }
            tables.forget(id)
            small.forget(id)
        }
    }

    /// Writes the `.cube` of a LUT made here, to share it. The caller deletes
    /// the file when done.
    /// - Returns: `<folder>/<name>.cube`, the name without what a file cannot have.
    public func export(_ id: String, to folder: URL) throws(LUTError) -> URL {
        guard let item = item(id) else { throw .notFound }
        guard item.origin == .created else { throw .notCreatedHere }
        guard let table = table(id) else { throw missing(id) }
        let url = folder.appendingPathComponent(Self.fileName(item.name))
        try save(table.cubeFile(title: item.name), to: url)
        return url
    }

    static func fileName(_ name: String) -> String {
        let clean = String(name.map { "/\\:*?\"<>|".contains($0) ? "-" : $0 })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        // not translated: a file name
        return "\(clean.isEmpty ? "LUT" : clean).cube"
    }

    // MARK: -

    private struct Card: Codable {
        var name: String
        var origin: LUTItem.Origin
        var addedAt: Date

        init(name: String, origin: LUTItem.Origin, addedAt: Date) {
            self.name = name
            self.origin = origin
            self.addedAt = addedAt
        }

        /// See `TolerantDecoding.swift`.
        init(from decoder: any Decoder) throws {
            let saved = try decoder.container(keyedBy: CodingKeys.self)
            name = try saved.decode(String.self, forKey: .name)
            origin = saved.tolerant(.origin, .imported)
            addedAt = saved.tolerant(.addedAt, .distantPast)
        }
    }

    private func card(of item: LUTItem) -> Data {
        // Strings and a date: it cannot fail.
        (try? JSONEncoder().encode(
            Card(name: item.name, origin: item.origin, addedAt: item.addedAt ?? .distantPast))) ?? Data()
    }

    /// Why there is no table.
    private func missing(_ id: String) -> LUTError { item(id) == nil ? .notFound : .damagedFile }

    private func editable(_ id: String) throws(LUTError) -> LUTItem {
        guard let item = item(id) else { throw .notFound }
        guard item.isEditable else { throw .builtIn }
        return item
    }

    private func save(_ data: Data, to url: URL) throws(LUTError) {
        do {
            try write(data, url)
        } catch {
            throw Self.isDiskFull(error) ? .diskFull : .cannotWrite
        }
    }

    private static func isDiskFull(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
    }

    private func file(_ id: String) -> URL { root.appendingPathComponent("\(id).lut") }
    private func sidecar(_ id: String) -> URL { root.appendingPathComponent("\(id).json") }
}

/// The last tables used.
private struct TableCache {
    let limit: Int
    /// From the one used longest ago.
    private var kept: [(id: String, table: CubeLUT)] = []

    init(limit: Int) { self.limit = limit }

    var count: Int { kept.count }

    mutating func table(_ id: String) -> CubeLUT? {
        guard let position = kept.firstIndex(where: { $0.id == id }) else { return nil }
        kept.append(kept.remove(at: position))
        return kept.last?.table
    }

    mutating func keep(_ table: CubeLUT, for id: String) {
        forget(id)
        kept.append((id, table))
        if kept.count > limit { kept.removeFirst() }
    }

    mutating func forget(_ id: String) { kept.removeAll { $0.id == id } }
}

/// The colours as the app keeps them: a header of eight 32-bit words (mark,
/// size, domain) and three 32-bit floats per entry, little endian. Reading a
/// `.cube` of 65 points at every launch would take a second.
private enum TableFile {
    static let mark: UInt32 = 0x314C_4D43  // "CML1"
    static let header = 32

    static func bytes(size: Int) -> Int { header + size * size * size * 12 }

    static func data(_ table: CubeLUT) -> Data {
        var words = [mark, UInt32(table.size)]
        words.reserveCapacity(bytes(size: table.size) / 4)
        for value in [table.domainMin, table.domainMax] + table.entries {
            words.append(value.x.bitPattern.littleEndian)
            words.append(value.y.bitPattern.littleEndian)
            words.append(value.z.bitPattern.littleEndian)
        }
        words[0] = words[0].littleEndian
        words[1] = words[1].littleEndian
        return words.withUnsafeBytes { Data($0) }
    }

    /// The mark and the length, without reading the rest.
    static func isWhole(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: header), let size = size(start),
            let length = try? handle.seekToEnd()
        else { return false }
        return length == UInt64(bytes(size: size))
    }

    private static func size(_ data: Data) -> Int? {
        guard data.count >= header else { return nil }
        return data.withUnsafeBytes { raw in
            guard UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self)) == mark else { return nil }
            let size = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            return CubeLUT.sizes.contains(size) ? size : nil
        }
    }

    static func table(_ data: Data) -> CubeLUT? {
        guard let size = size(data), data.count == bytes(size: size) else { return nil }
        return data.withUnsafeBytes { raw -> CubeLUT? in
            func triple(_ index: Int) -> SIMD3<Float> {
                func value(_ offset: Int) -> Float {
                    Float(
                        bitPattern: UInt32(
                            littleEndian: raw.loadUnaligned(fromByteOffset: 8 + index * 12 + offset, as: UInt32.self)))
                }
                return SIMD3(value(0), value(4), value(8))
            }
            let (low, high) = (triple(0), triple(1))
            guard low.x < high.x, low.y < high.y, low.z < high.z,
                (high - low).x.isFinite, (high - low).y.isFinite, (high - low).z.isFinite
            else { return nil }
            var entries: [SIMD3<Float>] = []
            entries.reserveCapacity(size * size * size)
            for index in 2..<(size * size * size + 2) {
                let entry = triple(index)
                // Also false for NaN.
                guard entry.min() >= 0, entry.max() <= 1, (entry.x + entry.y + entry.z).isFinite else { return nil }
                entries.append(entry)
            }
            return CubeLUT(size: size, domainMin: low, domainMax: high, entries: entries)
        }
    }
}
