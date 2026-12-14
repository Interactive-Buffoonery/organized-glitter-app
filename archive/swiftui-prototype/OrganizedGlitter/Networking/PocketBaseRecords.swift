import Foundation

struct NamedRelationRecord: Codable, Hashable, Sendable {
  let id: String
  let name: String
}

struct DiamondProjectExpand: Codable, Hashable, Sendable {
  let company: NamedRelationRecord?
  let artist: NamedRelationRecord?
  var projectTags: [ProjectTagRecord]? = nil

  enum CodingKeys: String, CodingKey {
    case company, artist
    case projectTags = "project_tags_via_project"
  }
}

struct TagRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let name: String
}

struct ProjectTagRecord: Codable, Hashable, Sendable {
  struct Expand: Codable, Hashable, Sendable {
    let tag: TagRecord?
  }

  let id: String
  let expand: Expand?
}

struct DiamondProjectRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let title: String
  let user: String
  let company: String?
  let artist: String?
  let status: String
  let kitCategory: String
  let drillShape: String?
  let generalNotes: String?
  let width: Double?
  let height: Double?
  let image: String?
  let dateStarted: String?
  let dateCompleted: String?
  let created: String
  let updated: String
  var expand: DiamondProjectExpand?
  var totalDiamonds: Double? = nil
  var colorCount: Double? = nil
  var sourceURL: String? = nil
  var datePurchased: String? = nil
  var dateReceived: String? = nil

  enum CodingKeys: String, CodingKey {
    case id, title, user, company, artist, status, width, height, image, created, updated, expand
    case kitCategory = "kit_category"
    case drillShape = "drill_shape"
    case generalNotes = "general_notes"
    case dateStarted = "date_started"
    case dateCompleted = "date_completed"
    case totalDiamonds = "total_diamonds"
    case colorCount = "color_count"
    case sourceURL = "source_url"
    case datePurchased = "date_purchased"
    case dateReceived = "date_received"
  }

  var tags: [TagRecord] {
    (expand?.projectTags ?? []).compactMap(\.expand?.tag)
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func withExpand(_ expand: DiamondProjectExpand?) -> DiamondProjectRecord {
    var copy = self
    copy.expand = expand
    return copy
  }
}

struct ColoringBookExpand: Codable, Hashable, Sendable {
  let publisher: NamedRelationRecord?
  let illustrator: NamedRelationRecord?
  var bookTags: [ColoringBookTagRecord]? = nil

  enum CodingKeys: String, CodingKey {
    case publisher, illustrator
    case bookTags = "coloring_book_tags_via_book"
  }
}

struct ColoringBookTagRecord: Codable, Hashable, Sendable {
  struct Expand: Codable, Hashable, Sendable {
    let tag: TagRecord?
  }

  let id: String
  let expand: Expand?
}

/// The mobile snapshot has no revision. Compare the relevant value from the
/// editor before using the current online revision for a guarded write.
enum BookWriteCondition: Sendable {
  case lastUpdated(String)
  case cover(String)
  case reviewed(Int)
}

struct BookVersion: Decodable, Sendable {
  let book: ColoringBookRecord
  let revision: Int

  private enum CodingKeys: CodingKey { case revision }

  init(from decoder: Decoder) throws {
    book = try ColoringBookRecord(from: decoder)
    revision = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .revision)
  }
}

struct ColoringBookRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let user: String
  let title: String
  let series: String?
  let status: String
  let totalPages: Int
  var completedPages: Int?
  var completionPercentage: Double?
  let coverImage: String?
  let publisher: String?
  let illustrator: String?
  let created: String
  let updated: String
  var expand: ColoringBookExpand?
  var dateStarted: String? = nil
  var dateCompleted: String? = nil
  var lastActivityAt: String? = nil

  var notes: String? = nil
  var isMystery: Bool? = nil
  var isbn: String? = nil
  var bookFormat: String? = nil
  var edition: String? = nil
  var publicationYear: Int? = nil
  var language: String? = nil
  var theme: String? = nil
  var sourceURL: String? = nil
  var datePurchased: String? = nil
  var dateReceived: String? = nil

  enum CodingKeys: String, CodingKey {
    case id, user, title, series, status, publisher, illustrator, created, updated, expand
    case totalPages = "total_pages"
    case completedPages = "completed_pages"
    case completionPercentage = "completion_percentage"
    case coverImage = "cover_image"
    case notes = "notes"
    case isMystery = "is_mystery"
    case isbn = "isbn"
    case bookFormat = "book_format"
    case edition = "edition"
    case publicationYear = "publication_year"
    case language = "language"
    case theme = "theme"
    case sourceURL = "source_url"
    case datePurchased = "date_purchased"
    case dateReceived = "date_received"
    case dateStarted = "date_started"
    case dateCompleted = "date_completed"
    case lastActivityAt = "last_activity_at"
  }

  var tags: [TagRecord] {
    (expand?.bookTags ?? []).compactMap(\.expand?.tag)
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func withExpand(_ expand: ColoringBookExpand?) -> ColoringBookRecord {
    var copy = self
    copy.expand = expand
    return copy
  }
}

struct ColoringPageExpand: Codable, Hashable, Sendable {
  let book: ColoringPageBook?
  var mediums: [NamedRelationRecord]? = nil
}

struct ColoringPageBook: Codable, Hashable, Sendable {
  let id: String
  let title: String
  let user: String?
}

extension ColoringPageExpand {
  init(book: ColoringBookRecord) {
    self.init(book: ColoringPageBook(id: book.id, title: book.title, user: book.user))
  }
}

struct ColoringPageRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let book: String
  let pageNumber: Int
  let status: String
  let photos: [String]
  let revealedSubject: String?
  let completedAt: String?
  let startedAt: String?
  let created: String
  let updated: String
  let expand: ColoringPageExpand?
  var revealedAt: String? = nil
  var mediumIDs: [String]? = nil

  var selectedMediumIDs: Set<String> {
    Set(mediumIDs ?? expand?.mediums?.map(\.id) ?? [])
  }

  enum CodingKeys: String, CodingKey {
    case id, book, status, photos, created, updated, expand
    case pageNumber = "page_number"
    case revealedSubject = "revealed_subject"
    case completedAt = "completed_at"
    case startedAt = "started_at"
    case revealedAt = "revealed_at"
    case mediumIDs = "mediums"
  }

  func withExpand(_ expand: ColoringPageExpand?) -> ColoringPageRecord {
    var copy = ColoringPageRecord(
      id: id, book: book, pageNumber: pageNumber, status: status, photos: photos,
      revealedSubject: revealedSubject, completedAt: completedAt,
      startedAt: startedAt, created: created, updated: updated, expand: expand)
    copy.revealedAt = revealedAt
    copy.mediumIDs = mediumIDs
    return copy
  }
}

struct DiamondProgressNoteExpand: Codable, Hashable, Sendable {
  let project: DiamondProjectRecord?
}

struct DiamondProgressNoteRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let project: String
  let content: String
  let date: String
  let image: String?
  let created: String
  let updated: String
  let expand: DiamondProgressNoteExpand?
}

struct ColoringProgressNoteExpand: Codable, Hashable, Sendable {
  let page: ColoringPageRecord?
}

struct ColoringProgressNoteRecord: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let user: String
  let page: String
  let content: String
  let date: String
  let image: String?
  let created: String
  let updated: String
  let expand: ColoringProgressNoteExpand?
}

enum ProgressNoteItem: Hashable, Identifiable, Sendable {
  case diamond(DiamondProgressNoteRecord)
  case coloring(ColoringProgressNoteRecord)

  var id: String {
    switch self {
    case .diamond(let note): "diamond-note:\(note.id)"
    case .coloring(let note): "coloring-note:\(note.id)"
    }
  }

  var recordID: String {
    switch self {
    case .diamond(let note): note.id
    case .coloring(let note): note.id
    }
  }

  var content: String {
    switch self {
    case .diamond(let note): note.content
    case .coloring(let note): note.content
    }
  }

  var date: String {
    switch self {
    case .diamond(let note): note.date
    case .coloring(let note): note.date
    }
  }

  var image: String? {
    switch self {
    case .diamond(let note): note.image
    case .coloring(let note): note.image
    }
  }

  var created: String {
    switch self {
    case .diamond(let note): note.created
    case .coloring(let note): note.created
    }
  }

  var collection: String {
    switch self {
    case .diamond: "progress_notes"
    case .coloring: "coloring_page_progress_notes"
    }
  }

  var title: String {
    switch self {
    case .diamond(let note):
      return note.expand?.project?.title ?? "Diamond project"
    case .coloring(let note):
      let page = note.expand?.page
      return page.map { "Page \($0.pageNumber)" } ?? "Coloring page"
    }
  }

  var subtitle: String {
    switch self {
    case .diamond:
      "Diamond painting"
    case .coloring(let note):
      note.expand?.page?.expand?.book?.title ?? "Coloring"
    }
  }
}

enum LibraryItem: Hashable, Identifiable, Sendable {
  case diamond(DiamondProjectRecord)
  case book(ColoringBookRecord)
  case page(ColoringPageRecord)

  var id: String {
    switch self {
    case .diamond(let project):
      "diamond:\(project.id)"
    case .book(let book):
      "book:\(book.id)"
    case .page(let page):
      "page:\(page.id)"
    }
  }

  var recordID: String {
    switch self {
    case .diamond(let project): project.id
    case .book(let book): book.id
    case .page(let page): page.id
    }
  }

  var title: String {
    switch self {
    case .diamond(let project):
      project.title
    case .book(let book):
      book.title
    case .page(let page):
      page.revealedSubject?.nonEmpty ?? "Page \(page.pageNumber)"
    }
  }

  var subtitle: String {
    switch self {
    case .diamond(let project):
      [project.expand?.company?.name, project.expand?.artist?.name]
        .compactMap { $0?.nonEmpty }
        .joined(separator: " · ")
    case .book(let book):
      book.series?.nonEmpty ?? "\(book.completedPages ?? 0) of \(book.totalPages) pages"
    case .page(let page):
      page.expand?.book?.title ?? "Coloring page"
    }
  }

  var status: String {
    switch self {
    case .diamond(let project):
      project.status
    case .book(let book):
      book.status
    case .page(let page):
      page.status
    }
  }

  var statusLabel: String {
    switch self {
    case .diamond(let project): DiamondStatus.label(for: project.status)
    case .book(let book): BookStatus.label(for: book.status)
    case .page(let page): PageStatus.label(for: page.status)
    }
  }

  var statusSystemImage: String {
    switch self {
    case .diamond(let project): DiamondStatus.systemImage(for: project.status)
    case .book(let book): BookStatus.systemImage(for: book.status)
    case .page(let page): PageStatus.systemImage(for: page.status)
    }
  }

  var updated: String {
    switch self {
    case .diamond(let project):
      project.updated
    case .book(let book):
      book.updated
    case .page(let page):
      page.updated
    }
  }

  var artworkAccessibilityLabel: String {
    switch self {
    case .diamond: "Project photo"
    case .book: "Book cover"
    case .page: "Page photo"
    }
  }

  /// Publisher/company for library cards; pages keep the parent book title.
  var libraryCaption: String {
    switch self {
    case .diamond(let project):
      project.expand?.company?.name.nonEmpty
        ?? project.expand?.artist?.name.nonEmpty
        ?? ""
    case .book(let book):
      book.expand?.publisher?.name.nonEmpty
        ?? book.series?.nonEmpty
        ?? ""
    case .page(let page):
      page.expand?.book?.title ?? ""
    }
  }

  func artworkURL(using client: PocketBaseClient, thumb: String? = nil, token: String?) -> URL? {
    guard let token else { return nil }
    let collection: String
    let recordID: String
    let filename: String?
    switch self {
    case .diamond(let project):
      collection = "projects"
      recordID = project.id
      filename = project.image?.nonEmpty
    case .book(let book):
      collection = "coloring_books"
      recordID = book.id
      filename = book.coverImage?.nonEmpty
    case .page(let page):
      collection = "coloring_pages"
      recordID = page.id
      filename = page.photos.first(where: { !$0.isEmpty })
    }
    return filename.map {
      client.fileURL(
        collection: collection, recordID: recordID, filename: $0, thumb: thumb, token: token)
    }
  }

  /// Save responses omit relation expands. Reuse the previously listed
  /// expand so a record that stays off page 1 still has credits and parent book.
  func retainingListingContext(from previous: LibraryItem?) -> LibraryItem {
    guard let previous, previous.id == id else {
      return self
    }
    switch (self, previous) {
    case (.diamond(let project), .diamond(let prior)) where project.expand == nil:
      return .diamond(project.withExpand(prior.expand))
    case (.book(let book), .book(let prior)) where book.expand == nil:
      return .book(book.withExpand(prior.expand))
    case (.page(let page), .page(let prior))
    where page.expand == nil && page.book == prior.book:
      return .page(page.withExpand(prior.expand))
    default:
      return self
    }
  }
}

extension String {
  var nonEmpty: String? {
    isEmpty ? nil : self
  }
}
