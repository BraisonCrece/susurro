import Foundation

/// Sendable, Codable JSON value for MCP JSON-RPC payloads, tool schemas and OpenRouter reasoning blocks.
enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    var intValue: Int? {
        switch self {
        case .int(let value): Int(exactly: value)
        case .double(let value): Int(exactly: value)
        default: nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    static func decode(from data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    func encodedData(sortedKeys: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if sortedKeys { encoder.outputFormatting = [.sortedKeys] }
        return try encoder.encode(self)
    }

    func encodedString(sortedKeys: Bool = false) -> String? {
        (try? encodedData(sortedKeys: sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
    }
}

extension JSONValue: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

// MARK: - Portable tool schema sanitization

extension JSONValue {
    /// Normalizes an MCP JSON Schema into the portable subset accepted by OpenRouter (including
    /// Google Gemini backends) and Groq tool calling: single `type` strings (flattening nullable
    /// union types and nullable `anyOf`/`oneOf`), explicit `properties` on objects, explicit
    /// `items` on arrays, and dropping unsupported JSON Schema keywords like `$schema` or
    /// `additionalProperties`.
    static func sanitizeToolSchema(_ schema: JSONValue?) -> JSONValue {
        let emptyRoot: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
        guard let schema, case .object = schema else { return emptyRoot }
        let sanitized = sanitizeSchemaNode(schema)
        guard var root = sanitized.objectValue else { return emptyRoot }
        root["type"] = .string("object")
        if root["properties"]?.objectValue == nil {
            root["properties"] = .object([:])
        }
        return .object(root)
    }

    private static let allowedSchemaKeys: Set<String> = [
        "type", "description", "enum", "items", "properties", "required",
    ]

    private static func sanitizeSchemaNode(_ node: JSONValue) -> JSONValue {
        guard let object = node.objectValue else {
            return .object(["type": .string("string")])
        }

        // Unwrap nullable anyOf / oneOf wrappers common in FastMCP / Pydantic schemas.
        if let union = (object["anyOf"] ?? object["oneOf"])?.arrayValue {
            let nonNull = union.filter { variant in
                variant["type"]?.stringValue != "null"
            }
            if let primary = nonNull.first {
                var merged = primary.objectValue ?? [:]
                if merged["description"] == nil, let desc = object["description"] {
                    merged["description"] = desc
                }
                return sanitizeSchemaNode(.object(merged))
            }
        }

        var clean: [String: JSONValue] = [:]
        for (key, value) in object where allowedSchemaKeys.contains(key) {
            switch key {
            case "type":
                if let resolved = resolveType(value) {
                    clean["type"] = .string(resolved)
                }
            case "description":
                if let text = value.stringValue, !text.isEmpty {
                    clean["description"] = .string(text)
                }
            case "enum":
                if let values = value.arrayValue {
                    let filtered = values.filter { $0 != .null }
                    if !filtered.isEmpty { clean["enum"] = .array(filtered) }
                }
            case "properties":
                if let props = value.objectValue {
                    clean["properties"] = .object(props.mapValues { sanitizeSchemaNode($0) })
                }
            case "items":
                clean["items"] = sanitizeSchemaNode(value)
            case "required":
                if let req = value.arrayValue {
                    let names = req.compactMap(\.stringValue)
                    if !names.isEmpty { clean["required"] = .array(names.map(JSONValue.string)) }
                }
            default:
                break
            }
        }

        if clean["type"] == nil {
            if clean["properties"] != nil {
                clean["type"] = .string("object")
            } else if clean["items"] != nil {
                clean["type"] = .string("array")
            } else {
                clean["type"] = .string("string")
            }
        }

        if clean["type"]?.stringValue == "object" {
            let props = clean["properties"]?.objectValue ?? [:]
            clean["properties"] = .object(props)
            if let req = clean["required"]?.arrayValue {
                let valid = req.compactMap(\.stringValue).filter { props[$0] != nil }
                if valid.isEmpty {
                    clean.removeValue(forKey: "required")
                } else {
                    clean["required"] = .array(valid.map(JSONValue.string))
                }
            }
        } else if clean["type"]?.stringValue == "array", clean["items"] == nil {
            clean["items"] = .object(["type": .string("string")])
        }

        return .object(clean)
    }

    private static func resolveType(_ value: JSONValue) -> String? {
        if let type = value.stringValue {
            return type == "null" ? nil : type
        }
        if let types = value.arrayValue {
            let nonNull = types.compactMap(\.stringValue).filter { $0 != "null" }
            let preference = ["object", "array", "string", "integer", "number", "boolean"]
            for preferred in preference where nonNull.contains(preferred) {
                return preferred
            }
            return nonNull.first
        }
        return nil
    }
}
