import CryptoKit
import Foundation
import zlib

enum ArchiveError: LocalizedError {
  case invalidZIP, invalidManifest, limit, changed, serverUpdate, accountChanged
  case conflict, invalidResponse, missingPhoto, unsupportedVersion(Int)

  var errorDescription: String? {
    switch self {
    case .invalidZIP: "This ZIP is damaged or uses an unsupported ZIP format."
    case .invalidManifest: "This archive has an invalid Organized Glitter manifest."
    case .limit: "This archive exceeds the supported size or record limits."
    case .changed: "Your library changed during export. Try again after edits finish."
    case .serverUpdate: "The server must be updated to restore this archive format."
    case .accountChanged: "The account session ended. Reopen Data to continue."
    case .conflict: "Existing records conflict with this restore. Their data was preserved."
    case .invalidResponse: "The server did not confirm this change. Retry the same ZIP."
    case .missingPhoto: "A referenced photo is missing from the ZIP."
    case .unsupportedVersion(let version): "Archive version \(version) is unsupported."
    }
  }
}

enum ArchiveLimits {
  static let zip = 512 * 1024 * 1024
  static let entry = 64 * 1024 * 1024
  static let expanded = 2 * 1024 * 1024 * 1024
  static let directory = 16 * 1024 * 1024
  static let entries = 10_000
  static let chunk = 64 * 1024

  static func safePath(_ path: String) -> Bool {
    guard let decoded = path.removingPercentEncoding,
      !decoded.contains("\\"),
      decoded.first != "/",
      decoded.split(separator: "/").first?.contains(":") != true,
      !decoded.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    else { return false }
    return decoded.split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }
}

struct ArchiveZIP: Sendable {
  struct Entry: Sendable {
    let path: String
    let flags: UInt16
    let method: UInt16
    let crc: UInt32
    let compressedSize: Int
    let size: Int
    let offset: Int
  }

  let url: URL
  let size: Int
  let entries: [String: Entry]

  init(url: URL) throws {
    self.url = url
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let length = try file.seekToEnd()
    guard length <= ArchiveLimits.zip else { throw ArchiveError.limit }
    size = Int(length)
    let tailStart = max(0, size - 65_557)
    let tail = try file.readExact(size - tailStart, at: tailStart)
    guard tail.count >= 22,
      let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
        tail.u32($0) == 0x06054b50 && $0 + 22 + Int(tail.u16($0 + 20)) == tail.count
      }),
      tail.u16(end + 4) == 0, tail.u16(end + 6) == 0,
      tail.u16(end + 8) == tail.u16(end + 10)
    else { throw ArchiveError.invalidZIP }
    let count = Int(tail.u16(end + 10))
    let directorySize = Int(tail.u32(end + 12))
    let directoryOffset = Int(tail.u32(end + 16))
    guard count <= ArchiveLimits.entries, directorySize <= ArchiveLimits.directory else {
      throw ArchiveError.limit
    }
    guard directoryOffset + directorySize == tailStart + end else { throw ArchiveError.invalidZIP }
    let directory = try file.readExact(directorySize, at: directoryOffset)
    var offset = 0
    var total = 0
    var found: [String: Entry] = [:]
    var paths = Set<String>()
    var occupied: [Range<Int>] = []
    for _ in 0..<count {
      try Task.checkCancellation()
      guard offset + 46 <= directory.count, directory.u32(offset) == 0x02014b50,
        directory.u16(offset + 34) == 0
      else { throw ArchiveError.invalidZIP }
      let flags = directory.u16(offset + 8)
      let method = directory.u16(offset + 10)
      let compressed = Int(directory.u32(offset + 20))
      let expanded = Int(directory.u32(offset + 24))
      let nameLength = Int(directory.u16(offset + 28))
      let next = offset + 46 + nameLength + Int(directory.u16(offset + 30))
        + Int(directory.u16(offset + 32))
      let location = Int(directory.u32(offset + 42))
      let mode = (directory.u32(offset + 38) >> 16) & 0xf000
      guard next <= directory.count, flags & ~0x080e == 0, method == 0 || method == 8,
        method != 0 || compressed == expanded, mode == 0 || mode == 0x8000 || mode == 0x4000,
        location + 30 <= directoryOffset,
        let name = String(data: directory[(offset + 46)..<(offset + 46 + nameLength)], encoding: .utf8)
      else { throw ArchiveError.invalidZIP }
      let folder = name.hasSuffix("/")
      guard ArchiveLimits.safePath(folder ? String(name.dropLast()) : name),
        paths.insert(name.removingPercentEncoding ?? name).inserted,
        !folder || expanded == 0
      else { throw ArchiveError.invalidZIP }
      let crc = directory.u32(offset + 16)
      let header = try file.readExact(30, at: location)
      guard header.u32(0) == 0x04034b50, header.u16(6) == flags, header.u16(8) == method,
        header.u16(26) == nameLength,
        flags & 8 != 0 || (header.u32(14) == crc && header.u32(18) == compressed
          && header.u32(22) == expanded)
      else { throw ArchiveError.invalidZIP }
      let payload = location + 30 + nameLength + Int(header.u16(28))
      guard payload + compressed <= directoryOffset,
        try file.readExact(nameLength, at: location + 30) == Data(name.utf8)
      else { throw ArchiveError.invalidZIP }
      total += expanded
      guard total <= ArchiveLimits.expanded, expanded <= ArchiveLimits.entry,
        name == "manifest.json" || expanded <= compressed * 1_000
      else { throw ArchiveError.limit }
      occupied.append(location..<(payload + compressed))
      if !folder {
        found[name] = Entry(
          path: name, flags: flags, method: method, crc: crc,
          compressedSize: compressed, size: expanded, offset: payload)
      }
      offset = next
    }
    let ranges = occupied.sorted { $0.lowerBound < $1.lowerBound }
    guard offset == directory.count, found["manifest.json"] != nil,
      zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound })
    else { throw ArchiveError.invalidZIP }
    entries = found
  }

  func data(_ path: String, maximum: Int = ArchiveLimits.entry) throws -> Data {
    guard let entry = entries[path] else { throw ArchiveError.missingPhoto }
    var data = Data()
    try read(entry, maximum: maximum) { data.append($0) }
    return data
  }

  func digest(_ entry: Entry, maximum: Int = ArchiveLimits.entry) throws -> String {
    var hash = SHA256()
    try read(entry, maximum: maximum) { hash.update(data: $0) }
    return hash.finalize().archiveHex
  }

  private func read(_ entry: Entry, maximum: Int, consume: (Data) throws -> Void) throws {
    guard entry.size <= maximum else { throw ArchiveError.limit }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    try file.seek(toOffset: UInt64(entry.offset))
    var crc: UInt32 = 0
    var expanded = 0
    func output(_ chunk: Data) throws {
      expanded += chunk.count
      guard expanded <= entry.size else { throw ArchiveError.invalidZIP }
      crc = chunk.archiveCRC(previous: crc)
      try consume(chunk)
    }

    var remaining = entry.compressedSize
    if entry.method == 0 {
      while remaining > 0 {
        try Task.checkCancellation()
        let input = try file.readExact(min(remaining, ArchiveLimits.chunk))
        remaining -= input.count
        try output(input)
      }
    } else {
      var stream = z_stream()
      guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
      else { throw ArchiveError.invalidZIP }
      defer { inflateEnd(&stream) }
      var buffer = [UInt8](repeating: 0, count: ArchiveLimits.chunk)
      var ended = false
      while remaining > 0, !ended {
        try Task.checkCancellation()
        var input = try file.readExact(min(remaining, ArchiveLimits.chunk))
        remaining -= input.count
        let inputCount = input.count
        try input.withUnsafeMutableBytes { bytes in
          stream.next_in = bytes.bindMemory(to: UInt8.self).baseAddress
          stream.avail_in = uInt(inputCount)
          repeat {
            try Task.checkCancellation()
            let status = buffer.withUnsafeMutableBufferPointer { output in
              stream.next_out = output.baseAddress
              stream.avail_out = uInt(output.count)
              return inflate(&stream, Z_NO_FLUSH)
            }
            let produced = buffer.count - Int(stream.avail_out)
            guard status == Z_OK || status == Z_STREAM_END
              || (status == Z_BUF_ERROR && stream.avail_in == 0 && produced == 0)
            else { throw ArchiveError.invalidZIP }
            if produced > 0 { try output(Data(buffer.prefix(produced))) }
            if status == Z_STREAM_END {
              guard remaining == 0, stream.avail_in == 0 else { throw ArchiveError.invalidZIP }
              ended = true
            }
          } while !ended && (stream.avail_in > 0 || stream.avail_out == 0)
        }
      }
      guard ended else { throw ArchiveError.invalidZIP }
    }
    guard expanded == entry.size, crc == entry.crc else { throw ArchiveError.invalidZIP }
  }
}

final class ArchiveZIPWriter {
  private let file: FileHandle
  private var directory = Data()
  private var paths = Set<String>()
  private var offset = 0

  init(url: URL) throws {
    try Data().write(to: url, options: [.completeFileProtection])
    file = try FileHandle(forWritingTo: url)
  }

  deinit { try? file.close() }

  func add(_ path: String, _ data: Data) throws {
    try Task.checkCancellation()
    let name = Data(path.utf8)
    guard ArchiveLimits.safePath(path), paths.insert(path).inserted,
      name.count <= UInt16.max, paths.count <= ArchiveLimits.entries,
      data.count <= ArchiveLimits.entry
    else { throw ArchiveError.limit }
    let localSize = 30 + name.count + data.count
    let directorySize = directory.count + 46 + name.count
    guard directorySize <= ArchiveLimits.directory,
      offset + localSize + directorySize + 22 <= ArchiveLimits.zip
    else { throw ArchiveError.limit }

    let crc = data.archiveCRC()
    let size = UInt32(data.count)
    var header = Data()
    header.put(UInt32(0x04034b50))
    header.put(UInt16(20))
    let start = header.count
    for field: UInt16 in [0x0800, 0, 0, 33] { header.put(field) }
    for field in [crc, size, size] { header.put(field) }
    header.put(UInt16(name.count))
    header.put(UInt16(0))

    directory.put(UInt32(0x02014b50))
    directory.put(UInt16(20))
    directory.put(UInt16(20))
    directory.append(header[start...])
    for _ in 0..<3 { directory.put(UInt16(0)) }
    directory.put(UInt32(0))
    directory.put(UInt32(offset))
    directory.append(name)

    try file.write(contentsOf: header)
    try file.write(contentsOf: name)
    try file.write(contentsOf: data)
    offset += localSize
  }

  func finish() throws {
    var end = Data()
    end.put(UInt32(0x06054b50))
    for field: UInt16 in [0, 0, UInt16(paths.count), UInt16(paths.count)] { end.put(field) }
    end.put(UInt32(directory.count))
    end.put(UInt32(offset))
    end.put(UInt16(0))
    try file.write(contentsOf: directory)
    try file.write(contentsOf: end)
    try file.close()
  }
}

extension Digest {
  var archiveHex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension FileHandle {
  func readExact(_ count: Int, at offset: Int? = nil) throws -> Data {
    if let offset { try seek(toOffset: UInt64(offset)) }
    guard count > 0 else { return Data() }
    guard let data = try read(upToCount: count), data.count == count else {
      throw ArchiveError.invalidZIP
    }
    return data
  }
}

private extension Data {
  func u16(_ offset: Int) -> UInt16 {
    withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
  }

  func u32(_ offset: Int) -> UInt32 {
    withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
  }

  mutating func put<T: FixedWidthInteger>(_ value: T) {
    var little = value.littleEndian
    Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
  }

  func archiveCRC(previous: UInt32 = 0) -> UInt32 {
    withUnsafeBytes { UInt32(crc32(uLong(previous), $0.bindMemory(to: UInt8.self).baseAddress, uInt(count))) }
  }
}
