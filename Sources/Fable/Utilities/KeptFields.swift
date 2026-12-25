import Foundation

/// Any JSON value, held as it was read.
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// `value` as it would be written. Not for anything that holds a date:
    /// how dates are written is up to the encoder of the whole file.
    init(encoding value: some Encodable) throws {
        // In an array, because some systems take no bare value.
        let data = try JSONEncoder().encode([value])
        self = try JSONDecoder().decode([JSONValue].self, from: data).first ?? .null
    }
}

/// What a record held on disk that this Fable doesn't understand, so that
/// saving the record writes it back. An older or a newer Fable, or the beta,
/// may have written the file, and all of them share one data folder.
///
/// Three things are kept: fields without a name this Fable knows, known fields
/// with a value it can't read (a graphics engine added later), and entries it
/// can't read of a list (`readEntries`). None ever wins over a value that was
/// set since, and a known field that was cleared isn't among them, so it can't
/// come back.
///
/// Each type that keeps fields lists its `CodingKeys` and reads and writes
/// through this. A field added to such a type has to be added to all three
/// places; `KeptFieldsTests` fails otherwise.
struct KeptFields: Hashable, Sendable {
    private indirect enum Rest: Hashable, Sendable {
        /// Written while there is nothing else to write there.
        case raw(JSONValue)
        /// Written for as long as the value that stands in for it is unchanged.
        case unread(JSONValue, standIn: JSONValue)
        /// Fields inside a value that could be read.
        case inside([String: Rest])
        /// Entries of a list whose others could be read, by their place in it.
        /// Always written.
        case entries([Int: JSONValue])
    }

    private var rests: [String: Rest] = [:]
    var isEmpty: Bool { rests.isEmpty }

    init() {}

    /// Everything in `decoder` that isn't in `known`.
    init(from decoder: any Decoder, known: [any CodingKey], retired: [String] = []) throws {
        let names = Set(known.map(\.stringValue) + retired)
        let container = try decoder.container(keyedBy: AnyKey.self)
        for key in container.allKeys where !names.contains(key.stringValue) {
            rests[key.stringValue] = .raw(try container.decode(JSONValue.self, forKey: key))
        }
    }

    // MARK: Reading

    /// The value of `key`, or `standIn` when there is none that can be read.
    /// The value itself, or what is inside it, is kept if it isn't understood.
    mutating func read<Value: Codable, Key: CodingKey>(
        _ key: Key, from container: KeyedDecodingContainer<Key>, standIn: Value
    ) throws -> Value {
        guard let raw = try container.decodeIfPresent(JSONValue.self, forKey: key) else { return standIn }
        let value = (try? container.decode(Value.self, forKey: key)) ?? standIn
        rests[key.stringValue] = Self.rest(of: raw, readAs: try JSONValue(encoding: value))
        return value
    }

    /// The value of `key`, or nil when there is none that can be read. For a
    /// type that keeps its own fields, or has a date in it.
    mutating func readWhole<Value: Decodable, Key: CodingKey>(
        _ key: Key, from container: KeyedDecodingContainer<Key>
    ) throws -> Value? {
        guard let raw = try container.decodeIfPresent(JSONValue.self, forKey: key) else { return nil }
        if let value = try? container.decode(Value.self, forKey: key) { return value }
        rests[key.stringValue] = .raw(raw)
        return nil
    }

    /// As `readWhole`, and also keeps what is inside the value.
    mutating func readOptional<Value: Codable, Key: CodingKey>(
        _ key: Key, from container: KeyedDecodingContainer<Key>
    ) throws -> Value? {
        guard let value: Value = try readWhole(key, from: container) else { return nil }
        rests[key.stringValue] = Self.rest(
            of: try container.decode(JSONValue.self, forKey: key), readAs: try JSONValue(encoding: value))
        return value
    }

    /// The entries of the list `key` that can be read; the others are kept one
    /// by one. nil when there are none, or when it isn't a list: that is kept
    /// whole, as by `readWhole`.
    mutating func readEntries<Value: Decodable, Key: CodingKey>(
        _ key: Key, from container: KeyedDecodingContainer<Key>
    ) throws -> [Value]? {
        guard let entries: [ReadEntry<Value>] = try readWhole(key, from: container) else { return nil }
        var values: [Value] = [], unread: [Int: JSONValue] = [:]
        for (place, entry) in entries.enumerated() {
            switch entry {
            case .value(let value): values.append(value)
            case .unread(let raw): unread[place] = raw
            }
        }
        guard !unread.isEmpty else { return values }
        rests[key.stringValue] = .entries(unread)
        return values.isEmpty ? nil : values
    }

    private enum ReadEntry<Value: Decodable>: Decodable {
        case value(Value), unread(JSONValue)

        init(from decoder: any Decoder) throws {
            if let value = try? Value(from: decoder) {
                self = .value(value)
            } else {
                self = .unread(try JSONValue(from: decoder))
            }
        }
    }

    private static func rest(of raw: JSONValue, readAs value: JSONValue) -> Rest? {
        switch (raw, value) {
        case (.object(let raw), .object(let value)):
            var inside: [String: Rest] = [:]
            for (name, raw) in raw {
                inside[name] = value[name].map { rest(of: raw, readAs: $0) } ?? .raw(raw)
            }
            return inside.isEmpty ? nil : .inside(inside)
        // A set is written in any order.
        case (.array(let raw), .array(let value)) where Dictionary(grouping: raw) { $0 } == Dictionary(grouping: value) { $0 }:
            return nil
        default:
            return raw == value ? nil : .unread(raw, standIn: value)
        }
    }

    // MARK: Writing

    /// Writes `value`, with what was kept of `key`.
    func write<Value: Encodable, Key: CodingKey>(
        _ value: Value?, _ key: Key, to container: inout KeyedEncodingContainer<Key>
    ) throws {
        switch (rests[key.stringValue], value) {
        case (.raw(let raw)?, nil): try container.encode(raw, forKey: key)
        case (nil, let value?), (.raw?, let value?): try container.encode(value, forKey: key)
        case (let rest?, let value?):
            try container.encodeIfPresent(Self.adding(rest, to: try JSONValue(encoding: value)), forKey: key)
        case (_, nil): break
        }
    }

    /// Writes the list `values`, with the entries that were kept of `key` in
    /// their old places.
    func writeEntries<Value: Encodable, Key: CodingKey>(
        _ values: [Value]?, _ key: Key, to container: inout KeyedEncodingContainer<Key>
    ) throws {
        guard case .entries(let unread)? = rests[key.stringValue] else { return try write(values, key, to: &container) }
        var entries = (values ?? []).map(WrittenEntry.value)
        for (place, raw) in unread.sorted(by: { $0.key < $1.key }) {
            entries.insert(.unread(raw), at: min(place, entries.count))
        }
        try container.encode(entries, forKey: key)
    }

    private enum WrittenEntry<Value: Encodable>: Encodable {
        case value(Value), unread(JSONValue)

        func encode(to encoder: any Encoder) throws {
            switch self {
            case .value(let value): try value.encode(to: encoder)
            case .unread(let raw): try raw.encode(to: encoder)
            }
        }
    }

    /// Writes the fields without a name in `known`.
    func writeUnknown(to encoder: any Encoder, known: [any CodingKey]) throws {
        let names = Set(known.map(\.stringValue))
        var container = encoder.container(keyedBy: AnyKey.self)
        for (name, rest) in rests where !names.contains(name) {
            if case .raw(let raw) = rest { try container.encode(raw, forKey: AnyKey(stringValue: name)) }
        }
    }

    private static func adding(_ rest: Rest, to value: JSONValue?) -> JSONValue? {
        switch rest {
        case .raw(let raw): return value ?? raw
        case .unread(let raw, let standIn): return value == standIn ? raw : value
        case .inside(let rests):
            guard case .object(var fields)? = value else { return value }
            for (name, rest) in rests { fields[name] = adding(rest, to: fields[name]) }
            return .object(fields)
        case .entries: return value   // written by `writeEntries`
        }
    }

    // MARK: What isn't understood

    /// What stands on disk for `key`, when `value` only stands in for it.
    func unread(_ key: any CodingKey, now value: (some Encodable)?) -> JSONValue? {
        switch rests[key.stringValue] {
        case .raw(let raw)? where value == nil: raw
        case .unread(let raw, let standIn)?: (try? JSONValue(encoding: value)) == standIn ? raw : nil
        default: nil
        }
    }

    /// Whether anything of `key`, or inside it, isn't understood.
    func holds(_ key: any CodingKey) -> Bool { rests[key.stringValue] != nil }

    /// The value of `key` has been chosen, even if it is the one that stood in.
    mutating func settle(_ key: any CodingKey) { rests[key.stringValue] = nil }

    /// Forgets all but what was kept of these.
    mutating func keepOnly(_ keys: [any CodingKey]) {
        let names = Set(keys.map(\.stringValue))
        rests = rests.filter { names.contains($0.key) }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}
