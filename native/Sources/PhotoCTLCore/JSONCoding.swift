import Foundation

public enum JSONCoding {
    public static func encode<T: Encodable>(_ value: T, pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func encodeToString<T: Encodable>(_ value: T, pretty: Bool = true) throws -> String {
        let data = try encode(value, pretty: pretty)
        guard let text = String(data: data, encoding: .utf8) else { throw PhotoCTLError.invalidFrame }
        return text
    }

    public static func encodeError(_ error: PhotoCTLError, pretty: Bool = false) throws -> Data {
        let options: JSONSerialization.WritingOptions = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        return try JSONSerialization.data(withJSONObject: error.jsonDictionary(), options: options)
    }
}
