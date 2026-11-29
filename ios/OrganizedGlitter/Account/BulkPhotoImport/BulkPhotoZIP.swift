import Foundation
import zlib

/// A bounded ZIP32 reader for user-selected imports. Entry paths are metadata only.
struct BulkPhotoZIP {
  struct Entry {
    let path: String
    let flags: Int
    let method: Int
    let crc: UInt32
    let compressedBytes: Int
    let expandedBytes: Int
    let offset: Int
    let isDirectory: Bool
  }

  let entries: [Entry]
  private let file: FileHandle
  private let directoryOffset: Int

  init(url: URL, isManifest: (String) -> Bool) throws {
    let file = try FileHandle(forReadingFrom: url)
    let size = Int(try file.seekToEnd())
    guard size <= 512 * 1_024 * 1_024 else {
      throw BulkPhotoInputError("Choose a ZIP of 512 MiB or less.")
    }
    let tailSize = min(size, 65_557)
    let tail = try Self.read(file, offset: size - tailSize, count: tailSize)
    guard tailSize >= 22, let end = stride(from: tailSize - 22, through: 0, by: -1).first(where: {
      Self.uint32(tail, $0) == 0x06054b50 && $0 + 22 + Self.uint16(tail, $0 + 20) == tailSize
    }) else { throw Self.invalid }

    let count = Self.uint16(tail, end + 10)
    let bytes = Int(Self.uint32(tail, end + 12))
    let offset = Int(Self.uint32(tail, end + 16))
    guard Self.uint16(tail, end + 4) == 0, Self.uint16(tail, end + 6) == 0,
      Self.uint16(tail, end + 8) == count, offset + bytes == size - tailSize + end
    else { throw Self.invalid }
    guard count <= 10_000, bytes <= 16 * 1_024 * 1_024 else {
      throw BulkPhotoInputError("The ZIP contains too many entries or its directory is too large.")
    }

    let directory = try Self.read(file, offset: offset, count: bytes)
    var entries: [Entry] = []
    var paths = Set<String>()
    var cursor = 0
    var total = 0
    while cursor < bytes {
      try Task.checkCancellation()
      guard entries.count < count, cursor + 46 <= bytes,
        Self.uint32(directory, cursor) == 0x02014b50,
        Self.uint16(directory, cursor + 34) == 0
      else { throw Self.invalid }
      let nameEnd = cursor + 46 + Self.uint16(directory, cursor + 28)
      let next = nameEnd + Self.uint16(directory, cursor + 30) + Self.uint16(directory, cursor + 32)
      guard next <= bytes,
        let path = String(data: directory[(cursor + 46)..<nameEnd], encoding: .utf8),
        Self.safePath(path), paths.insert(path).inserted
      else { throw Self.invalid }

      let compressed = Int(Self.uint32(directory, cursor + 20))
      let expanded = Int(Self.uint32(directory, cursor + 24))
      let localOffset = Int(Self.uint32(directory, cursor + 42))
      let flags = Self.uint16(directory, cursor + 8)
      let method = Self.uint16(directory, cursor + 10)
      guard localOffset + 30 + compressed <= offset,
        flags & 0x2041 == 0, method == 0 || method == 8, method != 0 || compressed == expanded
      else { throw Self.invalid }
      guard expanded <= 64 * 1_024 * 1_024,
        isManifest(path) || expanded <= 1_000 * max(1, compressed)
      else { throw BulkPhotoInputError("A ZIP entry exceeds the expansion limits.") }
      total += expanded
      guard total <= 2 * 1_024 * 1_024 * 1_024 else {
        throw BulkPhotoInputError("The ZIP expands beyond 2 GiB.")
      }
      let attributes = Self.uint32(directory, cursor + 38)
      entries.append(Entry(path: path, flags: flags, method: method,
        crc: Self.uint32(directory, cursor + 16), compressedBytes: compressed,
        expandedBytes: expanded, offset: localOffset,
        isDirectory: path.hasSuffix("/") || attributes & 0x10 != 0))
      cursor = next
    }
    guard entries.count == count else { throw Self.invalid }
    self.entries = entries
    self.file = file
    self.directoryOffset = offset
  }

  func data(for entry: Entry, limit: Int) throws -> Data {
    try Task.checkCancellation()
    guard entry.expandedBytes <= limit else {
      throw BulkPhotoInputError("A ZIP entry exceeds its size limit.")
    }
    let header = try Self.read(file, offset: entry.offset, count: 30)
    let nameBytes = Self.uint16(header, 26)
    let start = entry.offset + 30 + nameBytes + Self.uint16(header, 28)
    guard Self.uint32(header, 0) == 0x04034b50,
      Self.uint16(header, 6) == entry.flags, Self.uint16(header, 8) == entry.method,
      start + entry.compressedBytes <= directoryOffset,
      nameBytes == entry.path.utf8.count,
      try Self.read(file, offset: entry.offset + 30, count: nameBytes) == Data(entry.path.utf8)
    else { throw Self.invalid }

    // Deflate can grow slightly for incompressible input. Bound the input allocation too.
    guard entry.compressedBytes <= limit + 1_024 * 1_024 else { throw Self.invalid }
    let compressed = try Self.read(file, offset: start, count: entry.compressedBytes)
    let data = entry.method == 0 ? compressed : try Self.inflate(compressed, size: entry.expandedBytes)
    let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
    guard crc == entry.crc else { throw Self.invalid }
    return data
  }

  private static func inflate(_ input: Data, size: Int) throws -> Data {
    var stream = z_stream()
    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
      throw invalid
    }
    defer { inflateEnd(&stream) }

    var output = Data(count: size + 1)
    let outputCapacity = output.count
    let status = input.withUnsafeBytes { source in
      output.withUnsafeMutableBytes { destination in
        stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
        stream.avail_in = uInt(input.count)
        stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
        stream.avail_out = uInt(outputCapacity)
        return zlib.inflate(&stream, Z_FINISH)
      }
    }
    guard status == Z_STREAM_END, stream.total_out == size, stream.avail_in == 0 else { throw invalid }
    output.removeLast()
    return output
  }

  private static var invalid: BulkPhotoInputError {
    BulkPhotoInputError("The ZIP is damaged or uses an unsupported format.")
  }

  private static func read(_ file: FileHandle, offset: Int, count: Int) throws -> Data {
    if count == 0 { return Data() }
    try file.seek(toOffset: UInt64(offset))
    guard let bytes = try file.read(upToCount: count), bytes.count == count else { throw invalid }
    return bytes
  }

  private static func uint16(_ data: Data, _ offset: Int) -> Int {
    Int(data[offset]) | Int(data[offset + 1]) << 8
  }

  private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(uint16(data, offset)) | UInt32(uint16(data, offset + 2)) << 16
  }

  private static func safePath(_ path: String) -> Bool {
    let normalized = path.replacingOccurrences(of: "\\", with: "/")
    return !normalized.isEmpty && !normalized.hasPrefix("/") && !normalized.contains("\0")
      && normalized.range(of: "^[A-Za-z]:", options: .regularExpression) == nil
      && !normalized.split(separator: "/").contains("..")
  }
}
