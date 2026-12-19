import Foundation

public enum JSONSupport {
    public static func encodeObject(_ object: [String: Any], pretty: Bool = true) throws -> String {
        let options: JSONSerialization.WritingOptions = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        let data = try JSONSerialization.data(withJSONObject: object, options: options)
        guard let text = String(data: data, encoding: .utf8) else {
            throw PhotoCTLError.invalidFrame
        }
        return text
    }

    public static func decodeObject(_ data: Data) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: data)
        guard let object = value as? [String: Any] else {
            throw PhotoCTLError.invalidFrame
        }
        return object
    }
}
