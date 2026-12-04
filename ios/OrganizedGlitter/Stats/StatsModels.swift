import Foundation

struct DiamondStatsSummary: Codable, Equatable, Sendable {
  struct Metrics: Codable, Equatable, Sendable {
    let totalKits: Int
    let completedThisYear: Int
    let inProgress: Int
    let inStash: Int?
    let allTimeCompleted: Int
    let wishlistSize: Int
  }

  let generatedAt: String
  let year: Int
  let metrics: Metrics
  let statusBreakdown: [String: Int]
}

struct ColoringStatsSummary: Codable, Equatable, Sendable {
  struct Metrics: Codable, Equatable, Sendable {
    let totalBooks: Int
    let completedPagesThisYear: Int
    let activePages: Int
    let inStash: Int?
    let allTimeCompletedPages: Int
    let wishlistSize: Int
  }

  let generatedAt: String
  let year: Int
  let metrics: Metrics
  let bookStatusBreakdown: [String: Int]
  let pageStatusBreakdown: [String: Int]
}

struct StatsCompletions: Codable, Equatable, Sendable {
  struct Month: Codable, Equatable, Sendable, Identifiable {
    let month: Int
    let label: String
    let count: Int
    let previousYearCount: Int
    let previousYearDelta: Int
    let averageCompletionDays: Double?

    var id: Int { month }
  }

  let generatedAt: String
  let year: Int
  let total: Int
  let months: [Month]
}

struct StatsSelection: Equatable, Sendable {
  let craft: CraftScope
  let time: StatsTimeScope
}

enum StatsTimeScope: Hashable, Sendable {
  case year(Int)
  case allTime

  var year: Int? {
    if case .year(let year) = self { return year }
    return nil
  }

  var title: String { year.map { String($0) } ?? "All time" }

  static var currentYear: Int {
    let year = Calendar(identifier: .gregorian).component(.year, from: .now)
    return min(2100, max(1900, year))
  }
}

struct StatsYearlyCompletions: Decodable, Equatable, Sendable {
  struct Year: Decodable, Equatable, Identifiable, Sendable {
    let year: Int
    let count: Int
    let cumulativeCount: Int
    var id: Int { year }
  }

  let total: Int
  let years: [Year]
}

struct StatsTiming: Decodable, Equatable, Sendable {
  let averageCompletionDays: Double?
  let averageStashDwellDays: Double?
  let averageTimeToStartDays: Double?
  let averagePageCompletionDays: Double?
  let averageBookDwellDays: Double?

  func rows(for craft: CraftScope) -> [StatsTimingRow] {
    if craft == .coloring {
      return [
        .init(title: "Time before starting the first page", days: averageBookDwellDays),
        .init(title: "Time to finish a page", days: averagePageCompletionDays),
      ]
    }
    return [
      .init(title: "Time in stash", days: averageStashDwellDays),
      .init(title: "Time from purchase to start", days: averageTimeToStartDays),
      .init(title: "Time to finish a kit", days: averageCompletionDays),
    ]
  }
}

struct StatsTimingRow: Equatable, Identifiable, Sendable {
  let title: String
  let days: Double?
  var id: String { title }
}

struct StatsCollectionGroup: Equatable, Identifiable, Sendable {
  struct Count: Decodable, Equatable, Sendable {
    var key: String? = nil
    let label: String
    let count: Int
  }

  struct TopList: Decodable, Sendable {
    let items: [Count]
    let otherCount: Int
  }

  let title: String
  let counts: [Count]
  var id: String { title }

  init(_ title: String, _ counts: [Count]) {
    self.title = title
    self.counts = counts.filter { $0.count > 0 }
  }

  init(_ title: String, list: TopList?, fallback: [Count]) {
    let other = Count(label: "Other", count: list?.otherCount ?? 0)
    self.init(title, (list?.items ?? fallback) + [other])
  }
}

struct DiamondStatsCollection: Decodable, Sendable {
  private typealias Count = StatsCollectionGroup.Count
  private typealias TopList = StatsCollectionGroup.TopList

  private let topCompanies: [Count]
  private let topArtists: [Count]
  private let topTags: [Count]
  private let topCompaniesGroup: TopList?
  private let topArtistsGroup: TopList?
  private let topTagsGroup: TopList?
  private let drillShapeSplit: [Count]
  private let kitCategorySplit: [Count]
  private let sizeBuckets: [Count]?

  var mostCommonSize: String? {
    var largest: Count?
    for bucket in sizeBuckets ?? [] where bucket.key != "unknown" && bucket.count > (largest?.count ?? 0) {
      largest = bucket
    }
    return largest?.label
  }

  var groups: [StatsCollectionGroup] {
    [
      .init("Companies", list: topCompaniesGroup, fallback: topCompanies),
      .init("Artists", list: topArtistsGroup, fallback: topArtists),
      .init("Tags", list: topTagsGroup, fallback: topTags),
      .init("Drill shapes", drillShapeSplit),
      .init("Kit categories", kitCategorySplit),
      .init("Sizes", sizeBuckets ?? []),
    ]
  }
}

struct ColoringStatsCollection: Decodable, Sendable {
  private typealias Count = StatsCollectionGroup.Count
  private typealias TopList = StatsCollectionGroup.TopList

  private let topPublishers: [Count]
  private let topIllustrators: [Count]
  private let topTags: [Count]
  private let topMediums: [Count]
  private let topPublishersGroup: TopList?
  private let topIllustratorsGroup: TopList?
  private let topTagsGroup: TopList?
  private let topMediumsGroup: TopList?
  private let bookStatusSplit: [Count]
  private let pageStatusSplit: [Count]
  private let completionBuckets: [Count]

  var groups: [StatsCollectionGroup] {
    [
      .init("Publishers", list: topPublishersGroup, fallback: topPublishers),
      .init("Illustrators", list: topIllustratorsGroup, fallback: topIllustrators),
      .init("Tags", list: topTagsGroup, fallback: topTags),
      .init("Coloring mediums", list: topMediumsGroup, fallback: topMediums),
      .init("Book status", bookStatusSplit),
      .init("Page status", pageStatusSplit),
      .init("Book completion", completionBuckets),
    ]
  }
}

struct StatsReport: Equatable, Identifiable, Sendable {
  let craft: CraftScope
  let summary: [StatsTile]
  let monthly: StatsCompletions?
  let yearly: StatsYearlyCompletions
  let timing: StatsTiming
  let collection: [StatsCollectionGroup]
  let generatedAt: String
  var mostCommonSize: String? = nil
  var id: CraftScope { craft }
}

struct StatsTile: Equatable, Identifiable, Sendable {
  let title: String
  let value: Int
  var id: String { title }
}

extension DiamondStatsSummary {
  func tiles(for time: StatsTimeScope) -> [StatsTile] {
    let yearly = time.year.map { [StatsTile(title: "Finished in \($0)", value: metrics.completedThisYear)] } ?? []
    return yearly + [
      StatsTile(title: "All-time finished", value: metrics.allTimeCompleted),
      StatsTile(title: "In progress", value: metrics.inProgress),
      StatsTile(title: "In stash", value: metrics.inStash ?? statusBreakdown["stash", default: 0]),
      StatsTile(title: "Wishlist", value: metrics.wishlistSize),
      StatsTile(title: "Total kits", value: metrics.totalKits),
    ]
  }
}

extension ColoringStatsSummary {
  func tiles(for time: StatsTimeScope) -> [StatsTile] {
    let yearly = time.year.map { [StatsTile(title: "Pages finished in \($0)", value: metrics.completedPagesThisYear)] } ?? []
    return yearly + [
      StatsTile(title: "All-time pages finished", value: metrics.allTimeCompletedPages),
      StatsTile(title: "Active pages", value: metrics.activePages),
      StatsTile(title: "Books in stash", value: metrics.inStash ?? bookStatusBreakdown["in_stash", default: 0]),
      StatsTile(title: "Wishlist", value: metrics.wishlistSize),
      StatsTile(title: "Total books", value: metrics.totalBooks),
    ]
  }
}

enum StatsGeneratedTime {
  static func date(from value: String) -> Date? {
    let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    return (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
  }
}
