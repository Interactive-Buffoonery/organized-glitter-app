import Foundation

enum RandomizerSection: Codable, Hashable, Sendable {
  case size(width: Double, height: Double, estimatedDiamonds: Int?)
  case number(Int, candidates: [Int])

  private enum CodingKeys: String, CodingKey {
    case kind, widthCm, heightCm, estimatedDiamonds, number, candidates
  }

  private enum Kind: String, Codable { case size, number }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    switch try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .size {
    case .size:
      self = .size(width: try values.decode(Double.self, forKey: .widthCm),
        height: try values.decode(Double.self, forKey: .heightCm),
        estimatedDiamonds: try values.decodeIfPresent(Int.self, forKey: .estimatedDiamonds))
    case .number:
      self = .number(try values.decode(Int.self, forKey: .number),
        candidates: try values.decode([Int].self, forKey: .candidates))
    }
  }

  func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .size(let width, let height, let estimate):
      try values.encode(width, forKey: .widthCm)
      try values.encode(height, forKey: .heightCm)
      try values.encodeIfPresent(estimate, forKey: .estimatedDiamonds)
    case .number(let number, let candidates):
      try values.encode(Kind.number, forKey: .kind)
      try values.encode(number, forKey: .number)
      try values.encode(candidates, forKey: .candidates)
    }
  }

  static func size(width: Double, height: Double, in project: DiamondProjectRecord) -> Self? {
    guard let canvasWidth = project.width, let canvasHeight = project.height,
      canvasWidth.isFinite, canvasHeight.isFinite, width.isFinite, height.isFinite,
      width > 0, height > 0, width <= canvasWidth, height <= canvasHeight
    else { return nil }
    let estimate = project.totalDiamonds.flatMap { total in
      total > 0 ? Int(exactly: (width / canvasWidth * (height / canvasHeight) * total).rounded()) : nil
    }
    return .size(width: width, height: height, estimatedDiamonds: estimate)
  }

  var summary: String {
    switch self {
    case .number(let number, _):
      "Section number: \(number)"
    case .size(let width, let height, _):
      "Section size: \(width.formatted()) × \(height.formatted()) cm"
    }
  }

  var estimateSummary: String? {
    guard case .size(_, _, let estimate?) = self else { return nil }
    return "Estimated diamonds (approx.): \(estimate.formatted())"
  }
}

extension RandomizerCandidate {
  func progressNoteDraft(section: RandomizerSection? = nil) -> String {
    switch item {
    case .diamond:
      let title = "The randomizer picked this diamond art project: \(self.title)"
      guard let section else { return title }
      return title + "\n\n" + [section.summary, section.estimateSummary].compactMap { $0 }.joined(separator: "\n")
    case .page:
      let snapshot = SpinHistoryCreate.linkedTarget(self, mode: .page)
      return "The randomizer picked this page: \(snapshot.title)"
    case .book:
      return ""
    }
  }
}
