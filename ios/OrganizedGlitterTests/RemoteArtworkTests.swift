import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import OrganizedGlitter

struct RemoteArtworkTests {
  @Test func changingThumbnailSizesPreservesPreviouslyViewedArtworkOffline() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PrivateArtworkStore(root: root)
    let backend = URL(string: "https://artwork.example.invalid")!
    let owner = LocalAccountScope(backendURL: backend, userID: "owner")
    let file = backend.appending(path: "api/files/coloring_pages/record/page.jpg")
    let gallery = file.appending(queryItems: [URLQueryItem(name: "thumb", value: ArtworkThumb.gallery)])

    let keychain = KeychainSessionStore(service: "PrivateArtworkTests.\(UUID().uuidString)")
    let client = PocketBaseClient(baseURL: backend, sessionStore: keychain, artworkStore: store)
    await client.prepareOfflineSession(StoredSession(token: "fictional", userID: "owner"))
    let previous = try jpegData(width: 40, height: 30, orientation: .up)
    let current = try jpegData(width: 80, height: 60, orientation: .up)

    for size in ["320x420", "160x160"] {
      let loader = RemoteArtworkLoader(session: .shared)
      let old = file.appending(queryItems: [URLQueryItem(name: "thumb", value: size)])
      if size == "160x160" {
        let damaged = file.appending(queryItems: [URLQueryItem(name: "thumb", value: "320x420")])
        try await store.save(Data("incomplete".utf8), for: damaged, scope: owner)
      }
      try await store.save(previous, for: old, scope: owner)
      try await store.retain([gallery], scope: owner)
      let offline = try await loader.load(from: gallery, maxPixelDimension: 100, client: client)
      #expect(offline.cgImage.width == 40)
      #expect(try await store.data(for: file, scope: owner) == nil)
      #expect(try await store.data(for: gallery, scope: owner) == nil)

      try await store.save(current, for: gallery, scope: owner)
      let online = gallery.appending(queryItems: [URLQueryItem(name: "token", value: "renewed")])
      let refreshed = try await loader.load(from: online, maxPixelDimension: 100, client: client)
      #expect(refreshed.cgImage.width == 80)
      try await store.retain([], scope: owner)
      #expect(try await store.data(for: old, scope: owner) == nil)
      #expect(try await store.data(for: gallery, scope: owner) == nil)
    }
  }

  #if DEBUG
  @Test
  func fixtureRunUsesFixtureTransportAndDecodesArtwork() async throws {
    // The fixture transport shares this session across loads and test repetitions.
    let session = RemoteArtworkLoader.sessionForDebugRun(isFixtureRun: true)
    let loader = RemoteArtworkLoader(session: session)

    let image = try await loader.load(
      from: URL(
        string:
          "https://overview.example.invalid/api/files/projects/design-project/design-page-1.jpg"
      )!,
      maxPixelDimension: 660
    ).cgImage

    #expect(image.width > 0)
    #expect(image.height > 0)
    #expect(max(image.width, image.height) <= 660)
  }
  #endif

  @Test
  func concurrentAndRepeatedLoadsReuseOneFetch() async throws {
    let store = RemoteArtworkDataStore(maximumByteCount: 1_024)
    let gate = ArtworkFetchGate(data: Data(repeating: 7, count: 128))
    let url = URL(string: "https://artwork.example.test/shared.jpg")!

    async let first = store.data(for: url) { try await gate.fetch() }
    async let second = store.data(for: url) { try await gate.fetch() }
    let sharedFetch = await waitForTwoWaiters(in: store, for: url)
    await gate.finish()

    let (firstData, secondData) = try await (first, second)
    let repeatedData = try await store.data(for: url) { try await gate.fetch() }
    let fetchCount = await gate.fetchCount

    #expect(sharedFetch)
    #expect(firstData == Data(repeating: 7, count: 128))
    #expect(firstData == secondData)
    #expect(repeatedData == firstData)
    #expect(fetchCount == 1)
  }

  @Test
  func renewedTokenReusesArtworkCacheAndInflightFetch() async throws {
    let store = RemoteArtworkDataStore(maximumByteCount: 1_024)
    let gate = ArtworkFetchGate(data: Data(repeating: 5, count: 128))
    let firstURL = URL(
      string: "https://artwork.example.test/image.jpg?thumb=160x160&token=first")!
    let renewedURL = URL(
      string: "https://artwork.example.test/image.jpg?thumb=160x160&token=renewed")!
    let otherThumb = URL(
      string: "https://artwork.example.test/image.jpg?thumb=320x420&token=renewed")!

    let first = Task { try await store.data(for: firstURL) { try await gate.fetch() } }
    while await store.inFlightWaiterCount(for: firstURL) < 1 {
      await Task.yield()
    }
    let second = Task { try await store.data(for: renewedURL) { try await gate.fetch() } }
    while await store.inFlightWaiterCount(for: renewedURL) < 2 {
      await Task.yield()
    }
    await gate.finish()

    let firstData = try await first.value
    let secondData = try await second.value
    let cachedData = try await store.data(for: renewedURL) { try await gate.fetch() }
    #expect(firstData == secondData)
    #expect(cachedData == firstData)
    #expect(await gate.fetchCount == 1)
    #expect(await store.cachedEntryCount == 1)
    #expect(RemoteArtworkCacheKey.url(for: firstURL) == RemoteArtworkCacheKey.url(for: renewedURL))
    #expect(RemoteArtworkCacheKey.url(for: firstURL) != RemoteArtworkCacheKey.url(for: otherThumb))
  }

  @Test
  func cancellingOneWaiterReturnsPromptlyWithoutCancellingTheSharedFetch() async throws {
    let store = RemoteArtworkDataStore(maximumByteCount: 1_024)
    let gate = ArtworkFetchGate(data: Data(repeating: 9, count: 128))
    let url = URL(string: "https://artwork.example.test/coalesced.jpg")!
    let firstFinished = TestSignal()
    let first = Task {
      defer { firstFinished.signal() }
      return try await store.data(for: url) { try await gate.fetch() }
    }
    let second = Task {
      try await store.data(for: url) { try await gate.fetch() }
    }
    let sharedFetch = await waitForTwoWaiters(in: store, for: url)

    first.cancel()
    let cancelledBeforeFetchFinished = await firstFinished.arrives()
    let remainingWaiters = await store.inFlightWaiterCount(for: url)
    await gate.finish()

    #expect(sharedFetch)
    #expect(cancelledBeforeFetchFinished)
    #expect(remainingWaiters == 1)
    await #expect(throws: CancellationError.self) { _ = try await first.value }

    let secondData = try await second.value
    let fetchCount = await gate.fetchCount
    let cachedByteCount = await store.cachedByteCount
    #expect(secondData == Data(repeating: 9, count: 128))
    #expect(fetchCount == 1)
    #expect(await gate.fetchWasCancelled == false)
    #expect(cachedByteCount == 128)
  }

  @Test
  func encodedCacheStaysWithinItsMemoryLimit() async throws {
    let store = RemoteArtworkDataStore(maximumByteCount: 10)

    for index in 0..<3 {
      let url = URL(string: "https://artwork.example.test/\(index).jpg")!
      _ = try await store.data(for: url) {
        Data(repeating: UInt8(index), count: 6)
      }
    }

    let cachedByteCount = await store.cachedByteCount
    let cachedEntryCount = await store.cachedEntryCount
    #expect(cachedByteCount <= 10)
    #expect(cachedEntryCount == 1)
  }

  @Test
  func purgeCancelsAndPreventsAnOldFetchFromRepopulatingMemory() async throws {
    let store = RemoteArtworkDataStore(maximumByteCount: 1_024)
    let gate = ArtworkFetchGate(data: Data(repeating: 3, count: 128))
    let fetchStarted = TestSignal()
    let fetchCancelled = TestSignal()
    let loadFinished = TestSignal()
    let requestFinished = TestSignal()
    let url = URL(string: "https://artwork.example.test/private.jpg")!
    let load = Task {
      defer { loadFinished.signal() }
      return try await ArtworkRequestLifetime.$current.withValue(
        ArtworkRequestLifetime(finished: requestFinished)
      ) {
        try await store.data(for: url) {
          try await withTaskCancellationHandler {
            fetchStarted.signal()
            return try await gate.fetch()
          } onCancel: {
            fetchCancelled.signal()
          }
        }
      }
    }
    let started = await fetchStarted.arrives()

    await store.removeAll()
    let cancelled = await fetchCancelled.arrives()
    await gate.finish()

    #expect(started)
    #expect(cancelled)

    try #require(await loadFinished.arrives(), "Purge did not resume the caller")
    await #expect(throws: CancellationError.self) {
      try await load.value
    }
    try #require(await requestFinished.arrives(), "The store did not finish the stale request")
    let cachedByteCount = await store.cachedByteCount
    let cachedEntryCount = await store.cachedEntryCount
    #expect(cachedByteCount == 0)
    #expect(cachedEntryCount == 0)
  }

  @Test
  func downsampleBoundsDecodedPixelsAndAppliesOrientation() throws {
    let data = try jpegData(width: 2_400, height: 1_200, orientation: .right)

    let image = try RemoteArtworkLoader.downsample(
      data: data,
      maxPixelDimension: 660
    ).cgImage

    #expect(max(image.width, image.height) <= 660)
    #expect(image.height > image.width)
    #expect(abs(Double(image.width) / Double(image.height) - 0.5) < 0.02)
  }

  @Test
  func cancellingLoadStopsAnOutstandingRequest() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    let started = TestSignal()
    let stopped = TestSignal()
    NeverCompletingArtworkURLProtocol.signals.withLock { $0 = (started, stopped) }
    defer { NeverCompletingArtworkURLProtocol.signals.withLock { $0 = nil } }
    configuration.protocolClasses = [NeverCompletingArtworkURLProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let loader = RemoteArtworkLoader(session: session)
    let finished = TestSignal()
    let task = Task {
      defer { finished.signal() }
      return try await loader.load(
        from: URL(string: "https://artwork.example.test/image.jpg")!,
        maxPixelDimension: 660
      )
    }

    defer { task.cancel() }
    try #require(await started.arrives(), "The artwork request did not reach the transport")
    task.cancel()
    try #require(await stopped.arrives(), "The transport did not stop loading")
    try #require(await finished.arrives(), "Cancellation did not resume the caller")

    await #expect(throws: CancellationError.self) {
      try await task.value
    }
  }

  @Test
  func decodedCacheReusesTheDownsampledImage() async throws {
    let decoded = RemoteArtworkDecodedStore(maximumEntryCount: 4)
    let url = URL(string: "https://artwork.example.test/reuse.jpg?token=first")!
    let renewedURL = URL(string: "https://artwork.example.test/reuse.jpg?token=renewed")!
    let image = try RemoteArtworkLoader.downsample(
      data: jpegData(width: 40, height: 40, orientation: .up),
      maxPixelDimension: 32
    )

    let generation = await decoded.generation
    await decoded.insert(image, for: url, maxPixelDimension: 32, generation: generation)
    let cached = await decoded.image(for: renewedURL, maxPixelDimension: 32)

    #expect(cached?.cgImage.width == image.cgImage.width)
    #expect(cached?.cgImage.height == image.cgImage.height)
  }

  @Test
  func purgeRejectsDecodedImageFromAnEarlierLoad() async throws {
    let decoded = RemoteArtworkDecodedStore()
    let url = URL(string: "https://artwork.example.test/private.jpg")!
    let image = try RemoteArtworkLoader.downsample(
      data: jpegData(width: 40, height: 40, orientation: .up),
      maxPixelDimension: 32
    )
    let generation = await decoded.generation

    await decoded.removeAll()
    await decoded.insert(image, for: url, maxPixelDimension: 32, generation: generation)

    #expect(await decoded.image(for: url, maxPixelDimension: 32)?.cgImage.width == nil)
  }

  private func waitForTwoWaiters(in store: RemoteArtworkDataStore, for url: URL) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline, !Task.isCancelled {
      if await store.inFlightWaiterCount(for: url) == 2 { return true }
      await Task.yield()
    }
    return false
  }

  private func jpegData(
    width: Int,
    height: Int,
    orientation: CGImagePropertyOrientation
  ) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    let context = try #require(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
      ))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let sourceImage = try #require(context.makeImage())

    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(
        data,
        UTType.jpeg.identifier as CFString,
        1,
        nil
      ))
    CGImageDestinationAddImage(
      destination,
      sourceImage,
      [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary
    )
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }
}

private final class ArtworkRequestLifetime: Sendable {
  @TaskLocal static var current: ArtworkRequestLifetime?
  private let finished: TestSignal

  init(finished: TestSignal) {
    self.finished = finished
  }

  deinit {
    // The store's fetch and completion tasks inherit this value. Purge can
    // resume the caller early, but the value lives until both tasks finish.
    finished.signal()
  }
}

private actor ArtworkFetchGate {
  private let data: Data
  private var continuations: [CheckedContinuation<Data, Never>] = []
  private var finished = false
  private(set) var fetchCount = 0
  private(set) var fetchWasCancelled = false

  init(data: Data) {
    self.data = data
  }

  func fetch() async throws -> Data {
    fetchCount += 1
    defer {
      if Task.isCancelled { fetchWasCancelled = true }
    }
    if finished { return data }
    return await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func finish() {
    finished = true
    for continuation in continuations {
      continuation.resume(returning: data)
    }
    continuations.removeAll()
  }
}

private final class NeverCompletingArtworkURLProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  static let signals = Mutex<(started: TestSignal, stopped: TestSignal)?>(nil)

  override func startLoading() {
    Self.signals.withLock { $0?.started.signal() }
  }

  override func stopLoading() {
    Self.signals.withLock { $0?.stopped.signal() }
  }
}
