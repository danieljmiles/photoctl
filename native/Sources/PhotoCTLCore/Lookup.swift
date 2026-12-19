import Foundation

/// One input of `lookup`, answered in the order it was given.
public struct LookupItem: Sendable, Equatable, Codable {
    public var input: String
    /// `found`, `not_found`, or `duplicate`.
    public var status: String
    public var asset: AssetDetail?
    /// For `duplicate`: the position of the earlier input that named the
    /// same asset. Its record is not repeated.
    public var sameAs: Int?
    public var message: String?

    public init(input: String, status: String, asset: AssetDetail? = nil, sameAs: Int? = nil, message: String? = nil) {
        self.input = input
        self.status = status
        self.asset = asset
        self.sameAs = sameAs
        self.message = message
    }
}

public struct LookupPayload: Sendable, Equatable, Codable {
    public var items: [LookupItem]
    public var count: Int
    public var found: Int
    public var missing: Int
    public var duplicates: Int

    public init(items: [LookupItem]) {
        self.items = items
        count = items.count
        found = items.filter { $0.status == "found" }.count
        missing = items.filter { $0.status == "not_found" }.count
        duplicates = items.filter { $0.status == "duplicate" }.count
    }
}

/// `lookup ID...`: the full record for several assets in one call.
public enum Lookup {
    /// Enough for an agent's working set, small enough that one call cannot
    /// hold the single-flight host for long.
    public static let maxIDs = 50

    /// Answer every input in order. `resolve` returns the record, or throws
    /// `not_found`; any other error stops the call, because it means the
    /// library cannot be read at all.
    public static func run(_ inputs: [String], resolve: (String) throws -> AssetDetail) throws -> LookupPayload {
        var items: [LookupItem] = []
        var firstIndex: [String: Int] = [:]
        for (position, input) in inputs.enumerated() {
            try HostDeadline.check()
            do {
                let detail = try resolve(input)
                if let earlier = firstIndex[detail.localIdentifier] {
                    items.append(LookupItem(input: input, status: "duplicate", sameAs: earlier))
                } else {
                    firstIndex[detail.localIdentifier] = position
                    items.append(LookupItem(input: input, status: "found", asset: detail))
                }
            } catch let error as PhotoCTLError where error.code == "not_found" {
                items.append(LookupItem(input: input, status: "not_found", message: error.message))
            }
        }
        return LookupPayload(items: items)
    }
}
