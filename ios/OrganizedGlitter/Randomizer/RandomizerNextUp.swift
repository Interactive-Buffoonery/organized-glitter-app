import Foundation

struct RandomizerNextUp: Codable, Equatable, Sendable {
  struct Target: Codable, Equatable, Sendable {
    let id: String
    let mode: String
    let targetType: String
    let title: String
    let subtitle: String
    let href: String
    let savedAt: String

    init(candidate: RandomizerCandidate, mode: RandomizerMode, date: Date) {
      let snapshot = SpinHistoryCreate.linkedTarget(candidate, mode: mode)
      id = snapshot.id
      self.mode = mode.spinWireValue
      targetType = snapshot.targetType
      title = snapshot.title
      subtitle = snapshot.subtitle
      href = snapshot.href
      savedAt = date.ISO8601Format(.init(includingFractionalSeconds: true))
    }
  }

  private enum CodingKeys: String, CodingKey { case version, targets }

  private let version = 1
  private var targets: [String: Target] = [:]

  init() {}

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard (try? values.decode(Int.self, forKey: .version)) == version,
      let entries = try? values.nestedContainer(keyedBy: ModeKey.self, forKey: .targets)
    else { return }
    for mode in RandomizerMode.allCases {
      let key = ModeKey(stringValue: mode.spinWireValue)
      if let target = try? entries.decode(Target.self, forKey: key),
        target.targetType == mode.spinTargetType, !target.id.isEmpty {
        self[mode] = target
      }
    }
  }

  subscript(mode: RandomizerMode) -> Target? {
    get { targets[mode.spinWireValue] }
    set { targets[mode.spinWireValue] = newValue }
  }

  private struct ModeKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }
}

struct RandomizerNextUpSettings: Decodable, Sendable {
  let id: String
  let user: String
  let preferences: RandomizerNextUp

  enum CodingKeys: String, CodingKey {
    case id, user
    case preferences = "randomizer_next_up"
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    user = try values.decode(String.self, forKey: .user)
    preferences = (try? values.decode(RandomizerNextUp.self, forKey: .preferences)) ?? RandomizerNextUp()
  }
}

struct RandomizerNextUpPatch: Encodable, Sendable {
  let user: String?
  let preferences: RandomizerNextUp

  enum CodingKeys: String, CodingKey {
    case user
    case preferences = "randomizer_next_up"
  }
}
