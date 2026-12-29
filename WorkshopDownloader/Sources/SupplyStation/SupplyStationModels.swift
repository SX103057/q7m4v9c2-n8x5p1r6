import Foundation

/// The descriptor returned by the Supply Station browser API.
/// Authorization material is deliberately kept in memory only.
struct SupplyStationDescriptor: Decodable, Equatable {
    let mode: String
    let appID: UInt32
    let publishedFileID: String
    let title: String
    let fileName: String
    let fileSizeBytes: Int64?
    let contentVersion: String
    let versionID: String?
    let directURL: String?
    let manifestID: String?
    let depotID: UInt32?
    let requestCode: String?
    let endpoints: [SupplyStationEndpoint]
    let depotKeyBase64: String?
    let expiresAt: String

    private enum CodingKeys: String, CodingKey {
        case mode
        case appID = "appId"
        case publishedFileID = "publishedFileId"
        case title
        case fileName
        case fileSizeBytes
        case contentVersion
        case versionID = "versionId"
        case directURL = "directUrl"
        case manifestID = "manifestId"
        case depotID = "depotId"
        case requestCode
        case endpoints
        case depotKeyBase64
        case expiresAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decode(String.self, forKey: .mode)
        appID = try values.decode(UInt32.self, forKey: .appID)
        publishedFileID = try values.decode(String.self, forKey: .publishedFileID)
        title = try values.decode(String.self, forKey: .title)
        fileName = try values.decode(String.self, forKey: .fileName)
        fileSizeBytes = try values.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        contentVersion = try values.decode(String.self, forKey: .contentVersion)
        versionID = try values.decodeIfPresent(String.self, forKey: .versionID)
        directURL = try values.decodeIfPresent(String.self, forKey: .directURL)
        manifestID = try values.decodeIfPresent(String.self, forKey: .manifestID)
        depotID = try values.decodeIfPresent(UInt32.self, forKey: .depotID)
        requestCode = try values.decodeIfPresent(String.self, forKey: .requestCode)
        endpoints = try values.decodeIfPresent([SupplyStationEndpoint].self, forKey: .endpoints) ?? []
        depotKeyBase64 = try values.decodeIfPresent(String.self, forKey: .depotKeyBase64)
        expiresAt = try values.decode(String.self, forKey: .expiresAt)
    }

    func validated(
        for expectedAppID: UInt32,
        publishedFileID expectedPublishedFileID: String,
        now: Date = Date()
    ) throws -> ValidatedSupplyStationDescriptor {
        guard appID > 0, appID == expectedAppID,
              Self.isPositiveDecimal(expectedPublishedFileID),
              publishedFileID == expectedPublishedFileID else {
            throw SupplyStationDescriptorError.identityMismatch
        }
        guard let expiry = Self.parseISO8601(expiresAt), expiry > now else {
            throw SupplyStationDescriptorError.descriptorExpiredOrInvalid
        }
        if let fileSizeBytes, fileSizeBytes < 0 {
            throw SupplyStationDescriptorError.invalidFileSize
        }

        switch mode {
        case "UGC":
            guard let rawManifestID = manifestID,
                  Self.isPositiveDecimal(rawManifestID),
                  let parsedManifestID = UInt64(rawManifestID),
                  let depotID, depotID > 0,
                  let requestCode,
                  Self.isPositiveDecimal(requestCode),
                  let parsedRequestCode = UInt64(requestCode),
                  let depotKeyBase64,
                  let depotKey = Data(base64Encoded: depotKeyBase64),
                  depotKey.count == 32,
                  !endpoints.isEmpty else {
                throw SupplyStationDescriptorError.invalidUGCDescriptor
            }

            // Treat endpoints as an ordered fallback list: reject insecure entries,
            // but do not discard valid HTTPS alternatives because one entry is malformed.
            var validatedEndpoints: [ValidatedSupplyStationEndpoint] = []
            var firstEndpointFailure: (index: Int, reason: String)?
            for (index, endpoint) in endpoints.enumerated() {
                let result = endpoint.validationResult()
                if let validatedEndpoint = result.value {
                    validatedEndpoints.append(validatedEndpoint)
                } else if firstEndpointFailure == nil {
                    firstEndpointFailure = (
                        index,
                        result.failureReason ?? "validation_failed"
                    )
                }
            }
            guard !validatedEndpoints.isEmpty else {
                if let failure = firstEndpointFailure {
                    throw SupplyStationDescriptorError.invalidEndpointDetails(
                        index: failure.index,
                        reason: failure.reason
                    )
                }
                throw SupplyStationDescriptorError.invalidUGCDescriptor
            }
            return ValidatedSupplyStationDescriptor(
                source: self,
                mode: .ugc,
                expiresAt: expiry,
                manifestID: parsedManifestID,
                depotID: depotID,
                requestCode: parsedRequestCode,
                depotKey: depotKey,
                directURL: nil,
                endpoints: validatedEndpoints
            )

        case "DIRECT":
            guard let directURL,
                  let parsedURL = Self.validatedHTTPSURL(directURL) else {
                throw SupplyStationDescriptorError.invalidDirectURL
            }
            return ValidatedSupplyStationDescriptor(
                source: self,
                mode: .direct,
                expiresAt: expiry,
                manifestID: nil,
                depotID: nil,
                requestCode: nil,
                depotKey: nil,
                directURL: parsedURL,
                endpoints: []
            )

        default:
            throw SupplyStationDescriptorError.unsupportedMode
        }
    }

    static func parseISO8601(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func isPositiveDecimal(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let number = UInt64(value) else {
            return false
        }
        return number > 0
    }

    static func validatedHTTPSURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }
}

struct SupplyStationEndpoint: Decodable, Equatable {
    let origin: String
    let query: String?

    func validated() throws -> ValidatedSupplyStationEndpoint {
        let result = validationResult()
        guard let value = result.value else {
            throw SupplyStationDescriptorError.invalidEndpoint
        }
        return value
    }

    func validationResult() -> (value: ValidatedSupplyStationEndpoint?, failureReason: String?) {
        let rawQueryValue = query ?? ""
        guard let components = URLComponents(string: origin) else {
            return (nil, "origin_invalid_url")
        }
        guard components.scheme?.lowercased() == "https" else {
            return (nil, "origin_scheme_not_https")
        }
        guard let host = components.host, !host.isEmpty else {
            return (nil, "origin_host_missing")
        }
        guard components.port == nil || components.port == 443 else {
            return (nil, "origin_port_not_default")
        }
        guard components.user == nil, components.password == nil else {
            return (nil, "origin_userinfo_not_allowed")
        }
        guard components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else {
            return (nil, "origin_path_not_allowed")
        }
        guard components.query == nil, components.fragment == nil else {
            return (nil, "origin_query_or_fragment_not_allowed")
        }
        guard !rawQueryValue.contains("\r"), !rawQueryValue.contains("\n") else {
            return (nil, "query_contains_line_break")
        }
        guard !rawQueryValue.contains("#") else {
            return (nil, "query_contains_fragment_marker")
        }

        let rawQuery = rawQueryValue.hasPrefix("?") ? String(rawQueryValue.dropFirst()) : rawQueryValue
        guard let queryComponents = URLComponents(string: "https://query.invalid/?\(rawQuery)") else {
            return (nil, "query_invalid_components")
        }
        guard queryComponents.fragment == nil else {
            return (nil, "query_fragment_not_allowed")
        }
        guard rawQuery.isEmpty || queryComponents.percentEncodedQuery != nil else {
            return (nil, "query_invalid_percent_encoding")
        }
        guard let normalizedURL = URLComponents(string: "https://\(host.lowercased())")?.url else {
            return (nil, "origin_normalization_failed")
        }
        return (
            ValidatedSupplyStationEndpoint(origin: normalizedOrigin(normalizedURL), query: rawQuery),
            nil
        )
    }

    private func normalizedOrigin(_ url: URL) -> String {
        // Supply Station only accepts HTTPS on the default port, so host normalization is enough.
        "https://\(url.host?.lowercased() ?? "")"
    }
}

struct SupplyStationToken: Decodable, Equatable {
    let origin: String
    let query: String

    func validated(
        for endpoint: ValidatedSupplyStationEndpoint,
        now: Date = Date()
    ) throws -> ValidatedSupplyStationToken {
        let tokenEndpoint = try SupplyStationEndpoint(origin: origin, query: query).validated()
        guard tokenEndpoint.origin == endpoint.origin else {
            throw SupplyStationDescriptorError.tokenOriginMismatch
        }
        let components = URLComponents(string: "https://query.invalid/?\(tokenEndpoint.query)")
        guard let expiryText = components?.queryItems?.first(where: { $0.name == "expiration_time" })?.value,
              !expiryText.isEmpty,
              expiryText.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let expirySeconds = Int64(expiryText) else {
            throw SupplyStationDescriptorError.invalidToken
        }
        let expiry = Date(timeIntervalSince1970: TimeInterval(expirySeconds))
        guard expiry > now else {
            throw SupplyStationDescriptorError.tokenExpired
        }
        return ValidatedSupplyStationToken(origin: tokenEndpoint.origin, query: tokenEndpoint.query, expiresAt: expiry)
    }
}

struct ValidatedSupplyStationEndpoint: Equatable {
    let origin: String
    let query: String
}

struct ValidatedSupplyStationToken: Equatable {
    let origin: String
    let query: String
    let expiresAt: Date
}

enum SupplyStationContentMode: Equatable {
    case ugc
    case direct
}

struct ValidatedSupplyStationDescriptor {
    let source: SupplyStationDescriptor
    let mode: SupplyStationContentMode
    let expiresAt: Date
    let manifestID: UInt64?
    let depotID: UInt32?
    let requestCode: UInt64?
    let depotKey: Data?
    let directURL: URL?
    let endpoints: [ValidatedSupplyStationEndpoint]
}

enum SupplyStationDescriptorError: Error, Equatable, LocalizedError {
    case identityMismatch
    case descriptorExpiredOrInvalid
    case invalidFileSize
    case invalidUGCDescriptor
    case invalidDirectURL
    case unsupportedMode
    case invalidEndpoint
    case invalidEndpointDetails(index: Int, reason: String)
    case tokenOriginMismatch
    case invalidToken
    case tokenExpired

    var errorDescription: String? {
        guard case .invalidEndpointDetails(let index, let reason) = self else {
            return nil
        }
        return "尖塔补给站下载描述符端点校验失败：endpoints[\(index)]（\(reason)）。"
    }
}
