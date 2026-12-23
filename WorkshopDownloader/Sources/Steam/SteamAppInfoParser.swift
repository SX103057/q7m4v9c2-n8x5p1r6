import Foundation

enum SteamAppInfoParserError: LocalizedError {
    case payloadTooLarge
    case invalidUTF8
    case embeddedNull
    case malformedKeyValues
    case malformedKeyValuesAt(offset: Int, precedingByte: UInt8?)

    var errorDescription: String? {
        switch self {
        case .payloadTooLarge:
            return "Steam AppInfo exceeds the configured parsing limit."
        case .invalidUTF8:
            return "Steam AppInfo is not valid UTF-8 text."
        case .embeddedNull:
            return "Steam AppInfo contains an unexpected NUL byte."
        case .malformedKeyValues:
            return "Steam AppInfo KeyValues data is malformed or ambiguous."
        case .malformedKeyValuesAt(let offset, let precedingByte):
            let byteText = precedingByte.map { String(format: "%02X", $0) } ?? "none"
            return "Steam AppInfo KeyValues data is malformed or ambiguous at byte offset \(offset) (previousByte=\(byteText))."
        }
    }
}

struct SteamAppInfoDepotManifest: Equatable, Sendable {
    let branch: String
    let manifestID: UInt64
}

/// Branch metadata parsed from appinfo.depots.branches.
/// orderIndex is serialized KeyValues order, not yet asserted to be Workshop compatibility order.
struct SteamAppBetaBranch: Equatable, Sendable {
    let name: String
    let buildID: String?
    let description: String?
    let timeUpdated: UInt64?
    let passwordRequired: Bool?
    let orderIndex: Int
}

struct SteamAppInfoMetadata: Equatable, Sendable {
    let workshopDepotID: UInt32?
    let freeToDownload: Bool?
    /// Manifest mappings nested under the depot record addressed by workshopdepot, when present.
    /// Their relationship to Workshop author-snapshot manifest IDs remains unverified.
    let workshopDepotManifests: [SteamAppInfoDepotManifest]
    /// Branch metadata in the original serialized order from appinfo.depots.branches.
    let appBranches: [SteamAppBetaBranch]
}

enum SteamAppInfoParser {
    private static let maximumPayloadBytes = 8 * 1024 * 1024
    private static let maximumTokens = 200_000
    private static let maximumDepth = 48
    private static let maximumTokenLength = 16 * 1024

    private struct ObjectNode {
        let values: [String: Node]
        let orderedKeys: [String]
    }

    private enum Node {
        case scalar(String)
        case object(ObjectNode)
        case opaque
    }

    private enum Token {
        case value(String)
        case openBrace
        case closeBrace
    }

    static func workshopDepotID(from buffer: Data) throws -> UInt32? {
        try metadata(from: buffer).workshopDepotID
    }

    static func metadata(from buffer: Data) throws -> SteamAppInfoMetadata {
        guard !buffer.isEmpty, buffer.count <= maximumPayloadBytes else {
            throw SteamAppInfoParserError.payloadTooLarge
        }

        let root = try parseRoot(from: buffer)

        let appInfoValues: [String: Node]
        if let wrapped = root["appinfo"] {
            guard case .object(let object) = wrapped else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            appInfoValues = object.values
        } else {
            appInfoValues = root
        }

        var workshopDepotID: UInt32?
        var workshopDepotManifests: [SteamAppInfoDepotManifest] = []
        var appBranches: [SteamAppBetaBranch] = []
        if let depotsNode = appInfoValues["depots"] {
            guard case .object(let depotsObject) = depotsNode else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let depots = depotsObject.values
            if let branchesNode = depots["branches"] {
                guard case .object(let branchesObject) = branchesNode else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                for (orderIndex, branchName) in branchesObject.orderedKeys.enumerated() {
                    guard let branchNode = branchesObject.values[branchName.lowercased()],
                          case .object(let branchInfo) = branchNode else {
                        throw SteamAppInfoParserError.malformedKeyValues
                    }
                    func stringValue(_ key: String) -> String? {
                        guard case .scalar(let value)? = branchInfo.values[key] else { return nil }
                        return value
                    }
                    // Steam commonly omits pwdrequired for ordinary public branches.
                    // Treat absence as false, but reject an unrecognized explicit value.
                    let passwordRequired: Bool?
                    switch stringValue("pwdrequired")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case nil: passwordRequired = nil
                    case "1", "true": passwordRequired = true
                    case "0", "false": passwordRequired = false
                    default: throw SteamAppInfoParserError.malformedKeyValues
                    }
                    appBranches.append(
                        SteamAppBetaBranch(
                            name: branchName,
                            buildID: stringValue("buildid"),
                            description: stringValue("description"),
                            timeUpdated: stringValue("timeupdated").flatMap(UInt64.init),
                            passwordRequired: passwordRequired,
                            orderIndex: orderIndex
                        )
                    )
                }
            }
            if let workshopNode = depots["workshopdepot"] {
                guard case .scalar(let rawValue) = workshopNode,
                      let value = UInt32(rawValue) else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                workshopDepotID = value == 0 ? nil : value
            }

            // Some AppInfo documents also include a numeric depot record matching workshopdepot.
            // Preserve its manifest metadata when present, but do not infer app branch order or
            // equate these IDs with a Workshop item's game_branch_min/max or snapshot manifest ID.
            if let workshopDepotID,
               let workshopDepotNode = depots[String(workshopDepotID)] {
                guard case .object(let workshopDepotObject) = workshopDepotNode else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                if let manifestsNode = workshopDepotObject.values["manifests"] {
                    guard case .object(let manifestsObject) = manifestsNode else {
                        throw SteamAppInfoParserError.malformedKeyValues
                    }
                    let manifests = manifestsObject.values
                    for branch in manifests.keys.sorted() {
                        guard let manifestNode = manifests[branch],
                              case .object(let manifestInfo) = manifestNode else {
                            throw SteamAppInfoParserError.malformedKeyValues
                        }
                        guard case .scalar(let rawManifestID)? = manifestInfo.values["gid"],
                              let manifestID = UInt64(rawManifestID),
                              manifestID > 0 else {
                            continue
                        }
                        workshopDepotManifests.append(
                            SteamAppInfoDepotManifest(branch: branch, manifestID: manifestID)
                        )
                    }
                }
            }
        }

        var freeToDownload: Bool?
        if let commonNode = appInfoValues["common"] {
            guard case .object(let commonObject) = commonNode else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            if let freeNode = commonObject.values["freetodownload"] {
                guard case .scalar(let rawValue) = freeNode else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                switch rawValue.lowercased() {
                case "1", "true": freeToDownload = true
                case "0", "false": freeToDownload = false
                default: throw SteamAppInfoParserError.malformedKeyValues
                }
            }
        }

        return SteamAppInfoMetadata(
            workshopDepotID: workshopDepotID,
            freeToDownload: freeToDownload,
            workshopDepotManifests: workshopDepotManifests,
            appBranches: appBranches
        )
    }

    static func anonymousPackageAccess(
        from buffer: Data,
        appID: UInt32,
        depotID: UInt32
    ) throws -> (containsAppID: Bool, containsDepotID: Bool, appIDCount: Int, depotIDCount: Int) {
        guard !buffer.isEmpty, buffer.count <= maximumPayloadBytes else {
            throw SteamAppInfoParserError.payloadTooLarge
        }
        let root = try parseRoot(from: buffer)
        let values: [String: Node]
        if let wrapped = root["packageinfo"] {
            guard case .object(let object) = wrapped else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            values = object.values
        } else {
            values = root
        }
        return try packageAccess(
            in: values,
            appID: appID,
            depotID: depotID
        )
    }

    /// Steam's PICS PackageInfo.buffer has a four-byte prefix before its
    /// binary KV1 tree. The tree is rooted at the decimal package ID.
    static func anonymousPackageAccess(
        fromPICSBuffer buffer: Data,
        packageID: UInt32,
        appID: UInt32,
        depotID: UInt32
    ) throws -> (containsAppID: Bool, containsDepotID: Bool, appIDCount: Int, depotIDCount: Int) {
        guard buffer.count > 4, buffer.count <= maximumPayloadBytes else {
            throw SteamAppInfoParserError.malformedKeyValues
        }
        let keyValuesBuffer = Data(buffer.dropFirst(4))
        let root = try parseRoot(from: keyValuesBuffer)
        guard case .object(let packageObject) = root[String(packageID)] else {
            throw SteamAppInfoParserError.malformedKeyValues
        }
        let packageValues = packageObject.values
        guard case .scalar(let rawPackageID) = packageValues["packageid"],
              UInt32(rawPackageID) == packageID else {
            throw SteamAppInfoParserError.malformedKeyValues
        }
        return try packageAccess(
            in: packageValues,
            appID: appID,
            depotID: depotID
        )
    }

    private static func packageAccess(
        in values: [String: Node],
        appID: UInt32,
        depotID: UInt32
    ) throws -> (containsAppID: Bool, containsDepotID: Bool, appIDCount: Int, depotIDCount: Int) {
        func identifiers(_ key: String) throws -> Set<UInt32> {
            guard let node = values[key] else { return [] }
            guard case .object(let childrenObject) = node else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            var result = Set<UInt32>()
            for child in childrenObject.values.values {
                guard case .scalar(let raw) = child, let id = UInt32(raw) else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                result.insert(id)
            }
            return result
        }
        let appIDs = try identifiers("appids")
        let depotIDs = try identifiers("depotids")
        return (appIDs.contains(appID), depotIDs.contains(depotID), appIDs.count, depotIDs.count)
    }

    private static func parseRoot(from buffer: Data) throws -> [String: Node] {
        // Valve KV1 can be sent either as a bare node stream or with the
        // optional "VBKV" magic header followed by a four-byte CRC field.
        let hasMagicHeader = buffer.count >= 4
            && buffer.prefix(4).elementsEqual([0x56, 0x42, 0x4B, 0x56])
        if hasMagicHeader {
            guard buffer.count >= 8 else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            var parser = BinaryParser(
                data: buffer,
                maximumTokens: maximumTokens,
                maximumDepth: maximumDepth,
                maximumTokenLength: maximumTokenLength,
                hasMagicHeader: true
            )
            return try parser.parse()
        }

        let firstNonWhitespace = buffer.first { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D
        }
        // Text KeyValues normally starts with a quote, a comment, or an
        // unquoted UTF-8 key. Bare binary KeyValues starts with a defined type
        // byte. Types 9 (BinaryBlob) and 10 (Int64) overlap ASCII TAB/LF, so
        // validate their following NUL-terminated key before treating them as
        // binary; otherwise leading text whitespace must remain text.
        let binaryTypeBytes: Set<UInt8> = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        let firstByte = buffer.first
        let isWhitespaceBinaryType = firstByte == 0x09 || firstByte == 0x0A
        let hasBinaryLikeKeyAfterWhitespaceType: Bool
        if isWhitespaceBinaryType {
            let keyBytes = buffer.dropFirst().prefix { $0 != 0 }
            let keyIsPlain = !keyBytes.isEmpty
                && keyBytes.count <= maximumTokenLength
                && keyBytes.allSatisfy { byte in
                    byte >= 0x21 && byte != 0x22 && byte != 0x2F && byte != 0x7B && byte != 0x7D
                }
            hasBinaryLikeKeyAfterWhitespaceType = keyIsPlain
                && String(data: Data(keyBytes), encoding: .utf8) != nil
        } else {
            hasBinaryLikeKeyAfterWhitespaceType = false
        }
        let startsWithText = firstNonWhitespace == 0x22 || firstNonWhitespace == 0x2F
        let startsWithKnownBinaryType = firstByte.map(binaryTypeBytes.contains) == true
            && (!isWhitespaceBinaryType || hasBinaryLikeKeyAfterWhitespaceType)
        if startsWithText || !startsWithKnownBinaryType {
            var payload = buffer
            if payload.last == 0 { payload.removeLast() }
            guard !payload.contains(0), !payload.isEmpty else {
                throw SteamAppInfoParserError.embeddedNull
            }
            guard let text = String(data: payload, encoding: .utf8) else {
                throw SteamAppInfoParserError.invalidUTF8
            }
            var parser = Parser(
                text: text,
                maximumTokens: maximumTokens,
                maximumDepth: maximumDepth,
                maximumTokenLength: maximumTokenLength
            )
            return try parser.parse()
        }
        var parser = BinaryParser(
            data: buffer,
            maximumTokens: maximumTokens,
            maximumDepth: maximumDepth,
            maximumTokenLength: maximumTokenLength,
            hasMagicHeader: false
        )
        return try parser.parse()
    }

    private struct BinaryParser {
        private let bytes: [UInt8]
        private let maximumTokens: Int
        private let maximumDepth: Int
        private let maximumTokenLength: Int
        private let hasMagicHeader: Bool
        private var offset: Int
        private var tokenCount = 0

        init(
            data: Data,
            maximumTokens: Int,
            maximumDepth: Int,
            maximumTokenLength: Int,
            hasMagicHeader: Bool
        ) {
            self.bytes = Array(data)
            self.maximumTokens = maximumTokens
            self.maximumDepth = maximumDepth
            self.maximumTokenLength = maximumTokenLength
            self.hasMagicHeader = hasMagicHeader
            // Valve's reader skips the four-byte magic and four-byte CRC field.
            self.offset = hasMagicHeader ? 8 : 0
        }

        mutating func parse() throws -> [String: Node] {
            do {
                let root = try parseObject(depth: 0, expectsEnd: false)
                guard offset == bytes.count else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                return root.values
            } catch SteamAppInfoParserError.malformedKeyValues {
                let previousByte = offset > 0 && offset <= bytes.count ? bytes[offset - 1] : nil
                throw SteamAppInfoParserError.malformedKeyValuesAt(
                    offset: offset,
                    precedingByte: previousByte
                )
            }
        }

        private mutating func parseObject(depth: Int, expectsEnd: Bool) throws -> ObjectNode {
            guard depth <= maximumDepth else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            var values: [String: Node] = [:]
            var orderedKeys: [String] = []
            while offset < bytes.count {
                let type = bytes[offset]
                offset += 1
                if type == 8 || type == 11 {
                    if expectsEnd { return ObjectNode(values: values, orderedKeys: orderedKeys) }
                    if offset == bytes.count { return ObjectNode(values: values, orderedKeys: orderedKeys) }
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                try recordToken()
                let key = try readNullTerminatedString()
                guard !key.isEmpty else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                guard values[key.lowercased()] == nil else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                let normalizedKey = key.lowercased()
                let node: Node
                switch type {
                case 0:
                    node = .object(try parseObject(depth: depth + 1, expectsEnd: true))
                case 1:
                    node = .scalar(try readNullTerminatedString())
                case 2, 4, 6:
                    node = .scalar(String(try readInt32()))
                case 3:
                    let bits = try readUInt32()
                    node = .scalar(String(Float(bitPattern: bits)))
                case 5:
                    node = .scalar(try readWideString())
                case 7:
                    node = .scalar(String(try readUInt64()))
                case 9:
                    try skipBinaryBlob()
                    node = .opaque
                case 10:
                    node = .scalar(String(Int64(bitPattern: try readUInt64())))
                default:
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                values[normalizedKey] = node
                orderedKeys.append(key)
            }
            if expectsEnd { throw SteamAppInfoParserError.malformedKeyValues }
            return ObjectNode(values: values, orderedKeys: orderedKeys)
        }

        private mutating func readNullTerminatedString() throws -> String {
            let start = offset
            while offset < bytes.count && bytes[offset] != 0 {
                offset += 1
                guard offset - start <= maximumTokenLength else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
            }
            guard offset < bytes.count else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let value = Data(bytes[start..<offset])
            offset += 1
            guard let string = String(data: value, encoding: .utf8) else {
                throw SteamAppInfoParserError.invalidUTF8
            }
            return string
        }

        private mutating func readWideString() throws -> String {
            // Bare Steam KV1 uses an Int32 count including the trailing NUL.
            // VBKV-header/Source 2 data uses an Int16 count without a terminator.
            let codeUnitCount: Int
            if hasMagicHeader {
                let rawCount = try readUInt16()
                codeUnitCount = Int(Int16(bitPattern: rawCount))
            } else {
                codeUnitCount = Int(try readInt32())
            }
            let maximumCodeUnits = maximumTokenLength / 2 + (hasMagicHeader ? 0 : 1)
            guard codeUnitCount >= 0, codeUnitCount <= maximumCodeUnits else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let (byteCount, overflow) = codeUnitCount.multipliedReportingOverflow(by: 2)
            guard !overflow, offset <= bytes.count, byteCount <= bytes.count - offset else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let encoded = Data(bytes[offset..<(offset + byteCount)])
            offset += byteCount
            guard let decoded = String(data: encoded, encoding: .utf16LittleEndian) else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let value: String
            if let terminator = decoded.firstIndex(of: "\0") {
                value = String(decoded[..<terminator])
            } else {
                value = decoded
            }
            guard value.utf8.count <= maximumTokenLength else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            return value
        }

        private mutating func readUInt16() throws -> UInt16 {
            guard offset <= bytes.count, 2 <= bytes.count - offset else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let value = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            offset += 2
            return value
        }

        private mutating func skipBinaryBlob() throws {
            // BinaryBlob is a UInt32 byte length followed by uninterpreted data.
            let length = Int(try readUInt32())
            guard offset <= bytes.count, length <= bytes.count - offset else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            offset += length
        }

        private mutating func readInt32() throws -> Int32 {
            Int32(bitPattern: try readUInt32())
        }

        private mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= bytes.count else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            let value = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
            offset += 4
            return value
        }

        private mutating func readUInt64() throws -> UInt64 {
            guard offset + 8 <= bytes.count else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            var value: UInt64 = 0
            for index in 0..<8 {
                value |= UInt64(bytes[offset + index]) << (index * 8)
            }
            offset += 8
            return value
        }

        private mutating func recordToken() throws {
            tokenCount += 1
            guard tokenCount <= maximumTokens else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
        }
    }

    private struct Parser {
        private let characters: [Character]
        private let maximumTokens: Int
        private let maximumDepth: Int
        private let maximumTokenLength: Int
        private var offset = 0
        private var tokenCount = 0

        init(
            text: String,
            maximumTokens: Int,
            maximumDepth: Int,
            maximumTokenLength: Int
        ) {
            self.characters = Array(text)
            self.maximumTokens = maximumTokens
            self.maximumDepth = maximumDepth
            self.maximumTokenLength = maximumTokenLength
        }

        mutating func parse() throws -> [String: Node] {
            let result = try parseObject(depth: 0, expectsClosingBrace: false)
            skipWhitespaceAndComments()
            guard offset == characters.count else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            return result.values
        }

        private mutating func parseObject(
            depth: Int,
            expectsClosingBrace: Bool
        ) throws -> ObjectNode {
            guard depth <= maximumDepth else {
                throw SteamAppInfoParserError.malformedKeyValues
            }

            var values: [String: Node] = [:]
            var orderedKeys: [String] = []
            while true {
                skipWhitespaceAndComments()
                guard offset < characters.count else {
                    if expectsClosingBrace {
                        throw SteamAppInfoParserError.malformedKeyValues
                    }
                    return ObjectNode(values: values, orderedKeys: orderedKeys)
                }

                if characters[offset] == "}" {
                    guard expectsClosingBrace else {
                        throw SteamAppInfoParserError.malformedKeyValues
                    }
                    offset += 1
                    return ObjectNode(values: values, orderedKeys: orderedKeys)
                }

                guard case .value(let key) = try nextToken() else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                let normalizedKey = key.lowercased()
                guard !normalizedKey.isEmpty, values[normalizedKey] == nil else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }

                let node: Node
                switch try nextToken() {
                case .openBrace:
                    let nested = try parseObject(
                        depth: depth + 1,
                        expectsClosingBrace: true
                    )
                    node = .object(nested)
                case .value(let value):
                    node = .scalar(value)
                case .closeBrace:
                    throw SteamAppInfoParserError.malformedKeyValues
                }
                values[normalizedKey] = node
                orderedKeys.append(key)
            }
        }

        private mutating func nextToken() throws -> Token {
            skipWhitespaceAndComments()
            guard offset < characters.count else {
                throw SteamAppInfoParserError.malformedKeyValues
            }

            let character = characters[offset]
            if character == "{" {
                offset += 1
                try recordToken()
                return .openBrace
            }
            if character == "}" {
                offset += 1
                try recordToken()
                return .closeBrace
            }

            let value: String
            if character == "\"" {
                value = try readQuotedString()
            } else {
                value = try readUnquotedString()
            }

            try recordToken()
            guard value.utf8.count <= maximumTokenLength else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            return .value(value)
        }

        private mutating func recordToken() throws {
            tokenCount += 1
            guard tokenCount <= maximumTokens else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
        }

        private mutating func readQuotedString() throws -> String {
            guard characters[offset] == "\"" else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            offset += 1
            var result = ""
            while offset < characters.count {
                let character = characters[offset]
                offset += 1
                if character == "\"" {
                    return result
                }
                if character == "\\" {
                    guard offset < characters.count else {
                        throw SteamAppInfoParserError.malformedKeyValues
                    }
                    let escaped = characters[offset]
                    offset += 1
                    switch escaped {
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    default: result.append(escaped)
                    }
                } else {
                    result.append(character)
                }
                guard result.utf8.count <= maximumTokenLength else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
            }
            throw SteamAppInfoParserError.malformedKeyValues
        }

        private mutating func readUnquotedString() throws -> String {
            let start = offset
            while offset < characters.count {
                let character = characters[offset]
                if character.isWhitespace || character == "{" || character == "}" {
                    break
                }
                offset += 1
                guard offset - start <= maximumTokenLength else {
                    throw SteamAppInfoParserError.malformedKeyValues
                }
            }
            guard offset > start else {
                throw SteamAppInfoParserError.malformedKeyValues
            }
            return String(characters[start..<offset])
        }

        private mutating func skipWhitespaceAndComments() {
            while offset < characters.count {
                if characters[offset].isWhitespace {
                    offset += 1
                    continue
                }
                if offset + 1 < characters.count,
                   characters[offset] == "/",
                   characters[offset + 1] == "/" {
                    offset += 2
                    while offset < characters.count,
                          characters[offset] != "\n" {
                        offset += 1
                    }
                    continue
                }
                break
            }
        }
    }
}
