import CryptoKit
import Foundation
import Security

/// Pure-Swift ASN.1 DER builder for self-signed ECDSA P-256 X.509 v3 certificates.
/// Used for mTLS 1.3 peer authentication and SPKI fingerprint pinning.
public enum X509CertificateBuilder {
    public enum BuilderError: Error, LocalizedError {
        case invalidCertificateGenerated
        case keyConversionFailed

        public var errorDescription: String? {
            switch self {
            case .invalidCertificateGenerated:
                return "Failed to construct valid X.509 certificate from DER bytes."
            case .keyConversionFailed:
                return "Failed to convert CryptoKit P-256 key to SecKey."
            }
        }
    }

    /// Generates a self-signed X.509 v3 certificate DER for the given P-256 private key.
    public static func createSelfSignedCertificateDER(
        privateKey: P256.Signing.PrivateKey,
        commonName: String,
        validityDays: Int = 3650
    ) throws -> Data {
        let now = Date()
        let notBefore = now.addingTimeInterval(-60)
        let notAfter = now.addingTimeInterval(TimeInterval(validityDays * 86_400))

        let serialBytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        var serialData = Data(serialBytes)
        serialData[0] &= 0x7F // Positive ASN.1 INTEGER
        if serialData[0] == 0 { serialData[0] = 0x01 }

        // OIDs
        // ecdsa-with-SHA256: 1.2.840.10045.4.3.2
        let sigAlgOID = derOID([1, 2, 840, 10045, 4, 3, 2])
        let sigAlg = derSequence(sigAlgOID)

        // Subject & Issuer: CN=<commonName> (OID 2.5.4.3)
        let name = derSequence(
            derSet(
                derSequence(
                    derOID([2, 5, 4, 3]),
                    derUTF8String(commonName)
                )
            )
        )

        let validity = derSequence(
            derUTCTime(notBefore),
            derUTCTime(notAfter)
        )

        // SubjectPublicKeyInfo for P-256
        // ecPublicKey: 1.2.840.10045.2.1, prime256v1: 1.2.840.10045.3.1.7
        let spki = derSubjectPublicKeyInfo(publicKey: privateKey.publicKey)

        // v3 Extensions: BasicConstraints(CA:FALSE), KeyUsage(digitalSignature), ExtKeyUsage(serverAuth, clientAuth)
        let basicConstraints = derExtension(
            oid: [2, 5, 29, 19],
            critical: true,
            value: derSequence() // cA defaults to FALSE
        )
        let keyUsage = derExtension(
            oid: [2, 5, 29, 15],
            critical: true,
            value: derBitString(Data([0x80]), unusedBits: 7) // digitalSignature
        )
        let extKeyUsage = derExtension(
            oid: [2, 5, 29, 37],
            critical: false,
            value: derSequence(
                derOID([1, 3, 6, 1, 5, 5, 7, 3, 1]), // id-kp-serverAuth
                derOID([1, 3, 6, 1, 5, 5, 7, 3, 2])  // id-kp-clientAuth
            )
        )
        let extensionsWrapper = derExplicitTag(3, content: derSequence(basicConstraints, keyUsage, extKeyUsage))

        let tbsCertificate = derSequence(
            derExplicitTag(0, content: derInteger(Data([0x02]))), // v3
            derInteger(serialData),
            sigAlg,
            name, // issuer
            validity,
            name, // subject
            spki,
            extensionsWrapper
        )

        let signature = try privateKey.signature(for: tbsCertificate)
        let derSignature = signature.derRepresentation

        let certDER = derSequence(
            tbsCertificate,
            sigAlg,
            derBitString(derSignature, unusedBits: 0)
        )

        guard SecCertificateCreateWithData(nil, certDER as CFData) != nil else {
            throw BuilderError.invalidCertificateGenerated
        }

        return certDER
    }

    /// Computes canonical SubjectPublicKeyInfo (SPKI) DER for a P-256 public key.
    public static func derSubjectPublicKeyInfo(publicKey: P256.Signing.PublicKey) -> Data {
        let algId = derSequence(
            derOID([1, 2, 840, 10045, 2, 1]),
            derOID([1, 2, 840, 10045, 3, 1, 7])
        )
        return derSequence(
            algId,
            derBitString(publicKey.x963Representation, unusedBits: 0)
        )
    }

    /// Lowercase hex SHA-256 of the canonical SPKI DER (matches Android deviceId).
    public static func spkiFingerprintHex(for publicKey: P256.Signing.PublicKey) -> String {
        let spki = derSubjectPublicKeyInfo(publicKey: publicKey)
        return SHA256.hash(data: spki).map { String(format: "%02x", $0) }.joined()
    }

    /// Extracts SPKI SHA-256 hex from a `SecCertificate` via `SecCertificateCopyKey` + `SecKeyCopyExternalRepresentation`.
    public static func spkiFingerprintHex(for certificate: SecCertificate) -> String? {
        guard let secKey = SecCertificateCopyKey(certificate),
              let x963 = SecKeyCopyExternalRepresentation(secKey, nil) as Data?,
              let p256Pub = try? P256.Signing.PublicKey(x963Representation: x963) else {
            return nil
        }
        return spkiFingerprintHex(for: p256Pub)
    }

    /// Converts CryptoKit raw (r || s) 64-byte signature to ASN.1 DER SEQUENCE { INTEGER r, INTEGER s }.
    public static func rawECDSASignatureToDER(_ raw: Data) -> Data {
        let half = raw.count / 2
        let r = Data(raw.prefix(half))
        let s = Data(raw.suffix(half))
        return derSequence(derUnsignedInteger(r), derUnsignedInteger(s))
    }

    /// Converts DER ECDSA signature to CryptoKit raw (r || s) 64-byte format.
    public static func derECDSASignatureToRaw(_ der: Data) -> Data? {
        // Minimal safe parser for SEQUENCE { INTEGER r, INTEGER s }
        var idx = der.startIndex
        guard idx < der.endIndex, der[idx] == 0x30 else { return nil }
        idx += 1
        guard let (_, seqStart) = readLength(der, from: idx) else { return nil }
        idx = seqStart

        guard let (rData, afterR) = readInteger(der, from: idx),
              let (sData, _) = readInteger(der, from: afterR) else {
            return nil
        }
        return padOrTrimTo32(rData) + padOrTrimTo32(sData)
    }

    // MARK: - ASN.1 DER Primitives

    private static func derSequence(_ items: Data...) -> Data {
        let body = items.reduce(into: Data()) { $0.append($1) }
        return Data([0x30]) + encodeLength(body.count) + body
    }

    private static func derSet(_ items: Data...) -> Data {
        let body = items.reduce(into: Data()) { $0.append($1) }
        return Data([0x31]) + encodeLength(body.count) + body
    }

    private static func derExplicitTag(_ tag: UInt8, content: Data) -> Data {
        Data([0xA0 | tag]) + encodeLength(content.count) + content
    }

    private static func derInteger(_ raw: Data) -> Data {
        Data([0x02]) + encodeLength(raw.count) + raw
    }

    private static func derUnsignedInteger(_ raw: Data) -> Data {
        var trimmed = raw
        while trimmed.count > 1 && trimmed.first == 0x00 {
            trimmed.removeFirst()
        }
        if let first = trimmed.first, (first & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return derInteger(trimmed)
    }

    private static func derBitString(_ content: Data, unusedBits: UInt8) -> Data {
        var payload = Data([unusedBits])
        payload.append(content)
        return Data([0x03]) + encodeLength(payload.count) + payload
    }

    private static func derOctetString(_ content: Data) -> Data {
        Data([0x04]) + encodeLength(content.count) + content
    }

    private static func derUTF8String(_ text: String) -> Data {
        let bytes = Data(text.utf8)
        return Data([0x0C]) + encodeLength(bytes.count) + bytes
    }

    private static func derUTCTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        let str = Data(formatter.string(from: date).utf8)
        return Data([0x17]) + encodeLength(str.count) + str
    }

    private static func derExtension(oid: [UInt32], critical: Bool, value: Data) -> Data {
        if critical {
            return derSequence(derOID(oid), Data([0x01, 0x01, 0xFF]), derOctetString(value))
        }
        return derSequence(derOID(oid), derOctetString(value))
    }

    private static func derOID(_ components: [UInt32]) -> Data {
        precondition(components.count >= 2)
        var bytes = Data([UInt8(components[0] * 40 + components[1])])
        for arc in components.dropFirst(2) {
            var encoded: [UInt8] = []
            var val = arc
            encoded.append(UInt8(val & 0x7F))
            val >>= 7
            while val > 0 {
                encoded.append(UInt8((val & 0x7F) | 0x80))
                val >>= 7
            }
            bytes.append(contentsOf: encoded.reversed())
        }
        return Data([0x06]) + encodeLength(bytes.count) + bytes
    }

    private static func encodeLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var len = length
        var octets: [UInt8] = []
        while len > 0 {
            octets.append(UInt8(len & 0xFF))
            len >>= 8
        }
        octets.reverse()
        return Data([0x80 | UInt8(octets.count)] + octets)
    }

    private static func readLength(_ data: Data, from index: Int) -> (Int, Int)? {
        guard index < data.endIndex else { return nil }
        let first = data[index]
        if (first & 0x80) == 0 {
            return (Int(first), index + 1)
        }
        let byteCount = Int(first & 0x7F)
        guard byteCount > 0, byteCount <= 4, index + 1 + byteCount <= data.endIndex else { return nil }
        var length = 0
        for i in 0..<byteCount {
            length = (length << 8) | Int(data[index + 1 + i])
        }
        return (length, index + 1 + byteCount)
    }

    private static func readInteger(_ data: Data, from index: Int) -> (Data, Int)? {
        guard index < data.endIndex, data[index] == 0x02 else { return nil }
        guard let (len, start) = readLength(data, from: index + 1), start + len <= data.endIndex else { return nil }
        return (Data(data[start..<(start + len)]), start + len)
    }

    private static func padOrTrimTo32(_ bytes: Data) -> Data {
        var trimmed = bytes
        while trimmed.count > 32 && trimmed.first == 0x00 {
            trimmed.removeFirst()
        }
        if trimmed.count < 32 {
            return Data(repeating: 0, count: 32 - trimmed.count) + trimmed
        }
        return Data(trimmed.suffix(32))
    }
}
