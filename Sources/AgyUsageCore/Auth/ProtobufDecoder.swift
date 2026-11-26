import Foundation

/// Minimal zero-dependency binary Protobuf wire reader for Antigravity OAuth token blobs.
public enum ProtobufDecoder {
    public struct ExtractedFields: Sendable, Equatable {
        public var accessToken: String?
        public var refreshToken: String?
        public var expiresAt: Date?
        public var tokenType: String?
    }

    private struct FieldEntry {
        let fieldNumber: UInt64
        let wireType: UInt8
        let varintValue: UInt64?
        let dataValue: Data?
    }

    /// Extracts OAuth token fields from raw or nested Antigravity protobuf payloads.
    public static func extractTokenFields(from data: Data, maxDepth: Int = 6) -> ExtractedFields? {
        var result = ExtractedFields()
        extract(from: data, depth: 0, maxDepth: maxDepth, into: &result)
        guard result.accessToken != nil || result.refreshToken != nil else {
            return nil
        }
        return result
    }

    private static func extract(
        from data: Data,
        depth: Int,
        maxDepth: Int,
        into result: inout ExtractedFields
    ) {
        guard depth <= maxDepth, !data.isEmpty else { return }
        guard let fields = parseFields(data) else { return }

        // Check if this message matches the inner OAuthTokenInfo layout:
        // field 1: accessToken, field 2: refreshToken, field 3: expiry, field 4: tokenType
        let str1 = stringValue(fieldNumber: 1, in: fields)
        let str2 = stringValue(fieldNumber: 2, in: fields)
        if let str1, str1.hasPrefix("ya29.") || (str2?.hasPrefix("1//") == true) {
            if result.accessToken == nil, !str1.isEmpty {
                result.accessToken = str1
            }
            if result.refreshToken == nil, let str2, !str2.isEmpty {
                result.refreshToken = str2
            }
            if result.expiresAt == nil {
                result.expiresAt = extractExpiry(from: fields, fieldNumber: 3)
            }
            if result.tokenType == nil, let str4 = stringValue(fieldNumber: 4, in: fields), !str4.isEmpty {
                result.tokenType = str4
            }
        }

        // Check sentinel key-value pairs such as ("oauthTokenInfoSentinelKey", <nested blob/base64>)
        if let key = str1, key == "oauthTokenInfoSentinelKey",
           let valueField = fields.first(where: { $0.fieldNumber == 2 && $0.wireType == 2 }),
           let payload = valueField.dataValue {
            inspectLengthDelimited(payload, depth: depth + 1, maxDepth: maxDepth, into: &result)
        }

        // Recursively scan strings and nested messages for tokens or nested blobs
        for field in fields where field.wireType == 2 {
            guard let payload = field.dataValue, !payload.isEmpty else { continue }
            inspectLengthDelimited(payload, depth: depth + 1, maxDepth: maxDepth, into: &result)
        }
    }

    private static func inspectLengthDelimited(
        _ payload: Data,
        depth: Int,
        maxDepth: Int,
        into result: inout ExtractedFields
    ) {
        if let text = String(data: payload, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("ya29.") && result.accessToken == nil {
                result.accessToken = trimmed
                return
            }
            if trimmed.hasPrefix("1//") && result.refreshToken == nil {
                result.refreshToken = trimmed
                return
            }
            if let decoded = decodeBase64Flexible(trimmed), decoded != payload {
                extract(from: decoded, depth: depth + 1, maxDepth: maxDepth, into: &result)
            }
        }
        extract(from: payload, depth: depth + 1, maxDepth: maxDepth, into: &result)
    }

    private static func stringValue(fieldNumber: UInt64, in fields: [FieldEntry]) -> String? {
        guard let data = fields.first(where: { $0.fieldNumber == fieldNumber && $0.wireType == 2 })?.dataValue else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func extractExpiry(from fields: [FieldEntry], fieldNumber: UInt64) -> Date? {
        for field in fields where field.fieldNumber == fieldNumber {
            if field.wireType == 0, let raw = field.varintValue, raw > 0 {
                // Support both seconds (~1.7e9) and milliseconds (~1.7e12)
                let seconds = raw > 1_000_000_000_000 ? Double(raw) / 1000.0 : Double(raw)
                return Date(timeIntervalSince1970: seconds)
            }
            if field.wireType == 2, let nested = field.dataValue,
               let nestedFields = parseFields(nested),
               let secs = nestedFields.first(where: { $0.fieldNumber == 1 && $0.wireType == 0 })?.varintValue,
               secs > 0 {
                return Date(timeIntervalSince1970: Double(secs))
            }
        }
        return nil
    }

    private static func parseFields(_ data: Data) -> [FieldEntry]? {
        var index = data.startIndex
        var entries: [FieldEntry] = []

        while index < data.endIndex {
            guard let tag = readVarint(in: data, index: &index), tag > 0 else {
                return nil
            }
            let wireType = UInt8(tag & 0x07)
            let fieldNumber = tag >> 3
            guard fieldNumber > 0 else { return nil }

            switch wireType {
            case 0: // Varint
                guard let value = readVarint(in: data, index: &index) else { return nil }
                entries.append(FieldEntry(fieldNumber: fieldNumber, wireType: wireType, varintValue: value, dataValue: nil))
            case 1: // 64-bit fixed
                guard data.distance(from: index, to: data.endIndex) >= 8 else { return nil }
                index = data.index(index, offsetBy: 8)
                entries.append(FieldEntry(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, dataValue: nil))
            case 2: // Length-delimited
                guard let len = readVarint(in: data, index: &index),
                      len <= UInt64(data.distance(from: index, to: data.endIndex)) else {
                    return nil
                }
                let end = data.index(index, offsetBy: Int(len))
                let slice = Data(data[index..<end])
                index = end
                entries.append(FieldEntry(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, dataValue: slice))
            case 5: // 32-bit fixed
                guard data.distance(from: index, to: data.endIndex) >= 4 else { return nil }
                index = data.index(index, offsetBy: 4)
                entries.append(FieldEntry(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, dataValue: nil))
            default:
                return nil
            }
        }

        return entries.isEmpty ? nil : entries
    }

    private static func readVarint(in data: Data, index: inout Data.Index) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0

        while index < data.endIndex {
            let byte = data[index]
            index = data.index(after: index)
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 {
                return nil
            }
        }
        return nil
    }

    static func decodeBase64Flexible(_ string: String) -> Data? {
        let cleaned = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 8 else { return nil }
        let remainder = cleaned.count % 4
        let padded = remainder == 0 ? cleaned : cleaned + String(repeating: "=", count: 4 - remainder)
        return Data(base64Encoded: padded, options: .ignoreUnknownCharacters)
    }
}
