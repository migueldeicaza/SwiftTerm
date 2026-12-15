import Foundation

struct AsciicastHeader: Codable {
    let version: Int
    let width: Int
    let height: Int
    let timestamp: TimeInterval?
    let command: String?
    let title: String?
    let env: [String: String]?
}

extension AsciicastHeader {
    private enum V3Keys: CodingKey {
        case term
    }

    private struct Term: Decodable {
        let cols: Int
        let rows: Int
    }

    // asciicast v3 keeps the terminal size in "term" as "cols" and "rows".
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        if version >= 3 {
            let term = try decoder.container(keyedBy: V3Keys.self).decode(Term.self, forKey: .term)
            width = term.cols
            height = term.rows
        } else {
            width = try container.decode(Int.self, forKey: .width)
            height = try container.decode(Int.self, forKey: .height)
        }
        timestamp = try container.decodeIfPresent(TimeInterval.self, forKey: .timestamp)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        env = try container.decodeIfPresent([String: String].self, forKey: .env)
    }
}

enum AsciicastEventType: String, Codable {
    case output = "o"
    case input = "i"
    case resize = "r"
    case marker = "m"
    case exit = "x"
}

struct AsciicastEvent: Codable {
    let time: TimeInterval
    let eventType: AsciicastEventType
    let eventData: String

    init(time: TimeInterval, eventType: AsciicastEventType, eventData: String) {
        self.time = time
        self.eventType = eventType
        self.eventData = eventData
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        self.time = try container.decode(TimeInterval.self)
        self.eventType = try container.decode(AsciicastEventType.self)
        self.eventData = try container.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(time)
        try container.encode(eventType)
        try container.encode(eventData)
    }
}