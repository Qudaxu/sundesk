import CommonCrypto
import CryptoKit
import Foundation
import Network
import Security

public enum TLSIdentityError: Error, LocalizedError, Sendable {
    case keyGenerationFailed(String)
    case pkcs12EncodingFailed(String)
    case pkcs12ImportFailed(OSStatus)
    case certificateExtractionFailed

    public var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let msg): return "TLS key generation failed: \(msg)"
        case .pkcs12EncodingFailed(let msg): return "PKCS#12 encoding failed: \(msg)"
        case .pkcs12ImportFailed(let status): return "SecPKCS12Import failed with OSStatus \(status)"
        case .certificateExtractionFailed: return "Failed to extract certificate from SecIdentity"
        }
    }
}

public struct TLSIdentityBundle: @unchecked Sendable {
    public let secIdentity: SecIdentity
    public let nwIdentity: sec_identity_t
    public let certificateDER: Data
    public let certSHA256: String

    public init(
        secIdentity: SecIdentity,
        nwIdentity: sec_identity_t,
        certificateDER: Data,
        certSHA256: String
    ) {
        self.secIdentity = secIdentity
        self.nwIdentity = nwIdentity
        self.certificateDER = certificateDER
        self.certSHA256 = certSHA256
    }
}

public final class TLSIdentityManager: @unchecked Sendable {
    public let storageDirectory: URL

    public static func defaultStorageDirectoryURL() -> URL {
        SyncServerConfig.defaultSupportDirectoryURL()
            .appendingPathComponent("tls", isDirectory: true)
    }

    public init(storageDirectory: URL = TLSIdentityManager.defaultStorageDirectoryURL()) {
        self.storageDirectory = storageDirectory
    }

    public func loadOrCreateIdentity() throws -> TLSIdentityBundle {
        let fm = FileManager.default
        try fm.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let p12URL = storageDirectory.appendingPathComponent("identity.p12", isDirectory: false)
        let certURL = storageDirectory.appendingPathComponent("cert.der", isDirectory: false)
        let passURL = storageDirectory.appendingPathComponent("passphrase.key", isDirectory: false)

        if fm.fileExists(atPath: p12URL.path),
           fm.fileExists(atPath: certURL.path),
           fm.fileExists(atPath: passURL.path),
           let p12Data = try? Data(contentsOf: p12URL),
           let certData = try? Data(contentsOf: certURL),
           let passphrase = try? String(contentsOf: passURL, encoding: .utf8),
           !passphrase.isEmpty,
           let bundle = try? importPKCS12(p12Data, expectedCertDER: certData, passphrase: passphrase) {
            return bundle
        }

        let passphrase = try randomHex(byteCount: 24)
        let privateKey = P256.Signing.PrivateKey()
        let certDER = try Self.buildSelfSignedX509Certificate(privateKey: privateKey)
        let p12Data = try Self.buildPKCS12(
            privateKeyPKCS8DER: privateKey.derRepresentation,
            publicKeyX963: privateKey.publicKey.x963Representation,
            certificateDER: certDER,
            passphrase: passphrase
        )

        try writeRestrictedFile(Data(passphrase.utf8), to: passURL)
        try writeRestrictedFile(certDER, to: certURL)
        try writeRestrictedFile(p12Data, to: p12URL)

        return try importPKCS12(p12Data, expectedCertDER: certDER, passphrase: passphrase)
    }

    public static func makeListenerParameters(identity: sec_identity_t) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, identity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.noDelay = true

        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        return params
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - PKCS#12 Import

    private func importPKCS12(
        _ p12Data: Data,
        expectedCertDER: Data,
        passphrase: String
    ) throws -> TLSIdentityBundle {
        var options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase
        ]
        if #available(macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        }

        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess else {
            throw TLSIdentityError.pkcs12ImportFailed(status)
        }
        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            throw TLSIdentityError.certificateExtractionFailed
        }

        let secIdentity = rawIdentity as! SecIdentity
        var certRef: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(secIdentity, &certRef)
        guard certStatus == errSecSuccess, let cert = certRef else {
            throw TLSIdentityError.certificateExtractionFailed
        }

        let der = SecCertificateCopyData(cert) as Data
        let certBytes = der.isEmpty ? expectedCertDER : der
        guard let nwIdentity = sec_identity_create(secIdentity) else {
            throw TLSIdentityError.certificateExtractionFailed
        }

        return TLSIdentityBundle(
            secIdentity: secIdentity,
            nwIdentity: nwIdentity,
            certificateDER: certBytes,
            certSHA256: Self.sha256Hex(of: certBytes)
        )
    }

    private func writeRestrictedFile(_ data: Data, to url: URL) throws {
        let tmp = storageDirectory.appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = Darwin.rename(tmp.path, url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func randomHex(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let rc = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard rc == errSecSuccess else {
            throw TLSIdentityError.keyGenerationFailed("SecRandomCopyBytes failed: \(rc)")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - X.509 v3 Certificate Generation

    public static func buildSelfSignedX509Certificate(privateKey: P256.Signing.PrivateKey) throws -> Data {
        var serialBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes) == errSecSuccess else {
            throw TLSIdentityError.keyGenerationFailed("Serial random failed")
        }
        serialBytes[0] &= 0x7F
        if serialBytes.allSatisfy({ $0 == 0 }) {
            serialBytes[15] = 1
        }

        let now = Date()
        let notBefore = now.addingTimeInterval(-60)
        let notAfter = now.addingTimeInterval(10 * 365.25 * 24 * 3600)

        // OIDs
        let oidECDSAWithSHA256 = ASN1DER.oid([1, 2, 840, 10045, 4, 3, 2])
        let oidECPublicKey = ASN1DER.oid([1, 2, 840, 10045, 2, 1])
        let oidPrime256v1 = ASN1DER.oid([1, 2, 840, 10045, 3, 1, 7])
        let oidCommonName = ASN1DER.oid([2, 5, 4, 3])
        let oidBasicConstraints = ASN1DER.oid([2, 5, 29, 19])
        let oidKeyUsage = ASN1DER.oid([2, 5, 29, 15])
        let oidExtKeyUsage = ASN1DER.oid([2, 5, 29, 37])
        let oidServerAuth = ASN1DER.oid([1, 3, 6, 1, 5, 5, 7, 3, 1])

        // Name: CN=SunDeck Mac Companion
        let cnAttr = ASN1DER.sequence([oidCommonName, ASN1DER.utf8String("SunDeck Mac Companion")])
        let name = ASN1DER.sequence([ASN1DER.set([cnAttr])])

        // SignatureAlgorithm: SEQUENCE { ecdsa-with-SHA256 }
        let sigAlg = ASN1DER.sequence([oidECDSAWithSHA256])

        // Validity
        let validity = ASN1DER.sequence([
            ASN1DER.x509Time(notBefore),
            ASN1DER.x509Time(notAfter)
        ])

        // SubjectPublicKeyInfo
        let spkiAlg = ASN1DER.sequence([oidECPublicKey, oidPrime256v1])
        let spki = ASN1DER.sequence([spkiAlg, ASN1DER.bitString(privateKey.publicKey.x963Representation)])

        // Extensions: BasicConstraints (CA:FALSE, critical), KeyUsage (digitalSignature, critical), ExtKeyUsage (serverAuth)
        let basicConstraints = ASN1DER.sequence([
            oidBasicConstraints,
            ASN1DER.boolean(true),
            ASN1DER.octetString(ASN1DER.sequence([]))
        ])
        let keyUsage = ASN1DER.sequence([
            oidKeyUsage,
            ASN1DER.boolean(true),
            ASN1DER.octetString(ASN1DER.bitString(Data([0x80]), unusedBits: 7))
        ])
        let extKeyUsage = ASN1DER.sequence([
            oidExtKeyUsage,
            ASN1DER.octetString(ASN1DER.sequence([oidServerAuth]))
        ])
        let extensions = ASN1DER.explicitTag(3, content: ASN1DER.sequence([basicConstraints, keyUsage, extKeyUsage]))

        let tbsCertificate = ASN1DER.sequence([
            ASN1DER.explicitTag(0, content: ASN1DER.integer(Data([0x02]))),
            ASN1DER.integer(Data(serialBytes)),
            sigAlg,
            name,
            validity,
            name,
            spki,
            extensions
        ])

        let signature = try privateKey.signature(for: tbsCertificate).derRepresentation
        return ASN1DER.sequence([
            tbsCertificate,
            sigAlg,
            ASN1DER.bitString(signature)
        ])
    }

    // MARK: - PKCS#12 Generation (PBES2 + PBKDF2-HMAC-SHA256 + AES-256-CBC + SHA-256 MAC)

    public static func buildPKCS12(
        privateKeyPKCS8DER: Data,
        publicKeyX963: Data,
        certificateDER: Data,
        passphrase: String
    ) throws -> Data {
        let localKeyId = Data(Insecure.SHA1.hash(data: publicKeyX963))

        let oidData = ASN1DER.oid([1, 2, 840, 113549, 1, 7, 1])
        let oidPKCS8ShroudedKeyBag = ASN1DER.oid([1, 2, 840, 113549, 1, 12, 10, 1, 2])
        let oidCertBag = ASN1DER.oid([1, 2, 840, 113549, 1, 12, 10, 1, 3])
        let oidX509Certificate = ASN1DER.oid([1, 2, 840, 113549, 1, 9, 22, 1])
        let oidLocalKeyId = ASN1DER.oid([1, 2, 840, 113549, 1, 9, 21])
        let oidFriendlyName = ASN1DER.oid([1, 2, 840, 113549, 1, 9, 20])
        let oidPBES2 = ASN1DER.oid([1, 2, 840, 113549, 1, 5, 13])
        let oidPBKDF2 = ASN1DER.oid([1, 2, 840, 113549, 1, 5, 12])
        let oidHMACWithSHA256 = ASN1DER.oid([1, 2, 840, 113549, 2, 9])
        let oidAES256CBC = ASN1DER.oid([2, 16, 840, 1, 101, 3, 4, 1, 42])
        let oidSHA256 = ASN1DER.oid([2, 16, 840, 1, 101, 3, 4, 2, 1])

        // Attributes shared by keyBag & certBag
        let localKeyIdAttr = ASN1DER.sequence([
            oidLocalKeyId,
            ASN1DER.set([ASN1DER.octetString(localKeyId)])
        ])
        let friendlyNameAttr = ASN1DER.sequence([
            oidFriendlyName,
            ASN1DER.set([ASN1DER.bmpString("SunDeck Mac Companion")])
        ])
        let bagAttrs = ASN1DER.set([localKeyIdAttr, friendlyNameAttr])

        // 1) EncryptedPrivateKeyInfo (PBES2: PBKDF2-HMAC-SHA256 + AES-256-CBC)
        let pbkdf2Salt = try randomBytes(count: 16)
        let aesIV = try randomBytes(count: 16)
        let iterations = 2048

        let derivedKey = try derivePBKDF2SHA256(
            password: passphrase,
            salt: pbkdf2Salt,
            iterations: iterations,
            keyByteCount: 32
        )
        let encryptedKey = try aes256CBCEncrypt(
            plaintext: privateKeyPKCS8DER,
            key: derivedKey,
            iv: aesIV
        )

        let pbkdf2Params = ASN1DER.sequence([
            ASN1DER.octetString(pbkdf2Salt),
            ASN1DER.integer(iterations),
            ASN1DER.integer(32),
            ASN1DER.sequence([oidHMACWithSHA256, ASN1DER.null()])
        ])
        let kdfAlg = ASN1DER.sequence([oidPBKDF2, pbkdf2Params])
        let encAlg = ASN1DER.sequence([oidAES256CBC, ASN1DER.octetString(aesIV)])
        let pbes2Alg = ASN1DER.sequence([oidPBES2, ASN1DER.sequence([kdfAlg, encAlg])])

        let encryptedPrivateKeyInfo = ASN1DER.sequence([
            pbes2Alg,
            ASN1DER.octetString(encryptedKey)
        ])

        let keyBag = ASN1DER.sequence([
            oidPKCS8ShroudedKeyBag,
            ASN1DER.explicitTag(0, content: encryptedPrivateKeyInfo),
            bagAttrs
        ])

        // 2) CertBag
        let certBagValue = ASN1DER.sequence([
            oidX509Certificate,
            ASN1DER.explicitTag(0, content: ASN1DER.octetString(certificateDER))
        ])
        let certBag = ASN1DER.sequence([
            oidCertBag,
            ASN1DER.explicitTag(0, content: certBagValue),
            bagAttrs
        ])

        // 3) SafeContents & AuthenticatedSafe
        let keySafeContents = ASN1DER.sequence([keyBag])
        let certSafeContents = ASN1DER.sequence([certBag])

        let keyContentInfo = ASN1DER.sequence([
            oidData,
            ASN1DER.explicitTag(0, content: ASN1DER.octetString(keySafeContents))
        ])
        let certContentInfo = ASN1DER.sequence([
            oidData,
            ASN1DER.explicitTag(0, content: ASN1DER.octetString(certSafeContents))
        ])

        let authSafeBytes = ASN1DER.sequence([certContentInfo, keyContentInfo])
        let authSafeContentInfo = ASN1DER.sequence([
            oidData,
            ASN1DER.explicitTag(0, content: ASN1DER.octetString(authSafeBytes))
        ])

        // 4) MacData (RFC 7292 Appendix B.2 KDF with SHA-256)
        let macSalt = try randomBytes(count: 16)
        let macIterations = 2048
        let macKey = pkcs12DeriveKeySHA256(
            password: passphrase,
            salt: macSalt,
            iterations: macIterations,
            idByte: 3,
            keyLength: 32
        )
        let macDigest = Data(HMAC<SHA256>.authenticationCode(
            for: authSafeBytes,
            using: SymmetricKey(data: macKey)
        ))
        let digestInfo = ASN1DER.sequence([
            ASN1DER.sequence([oidSHA256, ASN1DER.null()]),
            ASN1DER.octetString(macDigest)
        ])
        let macData = ASN1DER.sequence([
            digestInfo,
            ASN1DER.octetString(macSalt),
            ASN1DER.integer(macIterations)
        ])

        return ASN1DER.sequence([
            ASN1DER.integer(3),
            authSafeContentInfo,
            macData
        ])
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let rc = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard rc == errSecSuccess else {
            throw TLSIdentityError.pkcs12EncodingFailed("SecRandomCopyBytes failed: \(rc)")
        }
        return Data(bytes)
    }

    private static func derivePBKDF2SHA256(
        password: String,
        salt: Data,
        iterations: Int,
        keyByteCount: Int
    ) throws -> Data {
        var derived = [UInt8](repeating: 0, count: keyByteCount)
        let passwordBytes = Array(password.utf8)
        let status = passwordBytes.withUnsafeBytes { passPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordBytes.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derived,
                    keyByteCount
                )
            }
        }
        guard status == kCCSuccess else {
            throw TLSIdentityError.pkcs12EncodingFailed("CCKeyDerivationPBKDF failed: \(status)")
        }
        return Data(derived)
    }

    private static func aes256CBCEncrypt(plaintext: Data, key: Data, iv: Data) throws -> Data {
        let bufferSize = plaintext.count + kCCBlockSizeAES128
        var outBuffer = [UInt8](repeating: 0, count: bufferSize)
        var numBytesEncrypted = 0

        let status = plaintext.withUnsafeBytes { ptPtr in
            key.withUnsafeBytes { keyPtr in
                iv.withUnsafeBytes { ivPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        key.count,
                        ivPtr.baseAddress,
                        ptPtr.baseAddress,
                        plaintext.count,
                        &outBuffer,
                        bufferSize,
                        &numBytesEncrypted
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw TLSIdentityError.pkcs12EncodingFailed("CCCrypt AES-256-CBC failed: \(status)")
        }
        return Data(outBuffer.prefix(numBytesEncrypted))
    }

    // RFC 7292 Appendix B.2 key derivation using SHA-256 (u=32, v=64).
    private static func pkcs12DeriveKeySHA256(
        password: String,
        salt: Data,
        iterations: Int,
        idByte: UInt8,
        keyLength: Int
    ) -> Data {
        let v = 64
        let d = [UInt8](repeating: idByte, count: v)

        var bmpPass = [UInt8]()
        for unit in password.utf16 {
            bmpPass.append(UInt8((unit >> 8) & 0xFF))
            bmpPass.append(UInt8(unit & 0xFF))
        }
        bmpPass.append(0x00)
        bmpPass.append(0x00)

        func padToMultiple(_ input: [UInt8], blockSize: Int) -> [UInt8] {
            guard !input.isEmpty else { return [] }
            let total = ((input.count + blockSize - 1) / blockSize) * blockSize
            var out = [UInt8]()
            out.reserveCapacity(total)
            for i in 0..<total {
                out.append(input[i % input.count])
            }
            return out
        }

        let sPad = padToMultiple(Array(salt), blockSize: v)
        let pPad = padToMultiple(bmpPass, blockSize: v)
        var iBytes = sPad + pPad

        var derived = [UInt8]()
        derived.reserveCapacity(keyLength)

        while derived.count < keyLength {
            var a = Data(d + iBytes)
            for _ in 0..<iterations {
                a = Data(SHA256.hash(data: a))
            }
            let aBytes = Array(a)
            derived.append(contentsOf: aBytes)

            if derived.count >= keyLength {
                break
            }

            let b = padToMultiple(aBytes, blockSize: v)
            var j = 0
            while j < iBytes.count {
                var carry: UInt16 = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let sum = UInt16(iBytes[j + k]) + UInt16(b[k]) + carry
                    iBytes[j + k] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
                j += v
            }
        }

        return Data(derived.prefix(keyLength))
    }
}

private enum ASN1DER {
    static func wrap(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        out.append(encodeLength(content.count))
        out.append(content)
        return out
    }

    static func encodeLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var temp = UInt(length)
        var bytes = [UInt8]()
        while temp > 0 {
            bytes.insert(UInt8(temp & 0xFF), at: 0)
            temp >>= 8
        }
        return Data([UInt8(0x80 | bytes.count)] + bytes)
    }

    static func sequence(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return wrap(tag: 0x30, content: body)
    }

    static func set(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return wrap(tag: 0x31, content: body)
    }

    static func explicitTag(_ number: UInt8, content: Data) -> Data {
        wrap(tag: 0xA0 | (number & 0x1F), content: content)
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func boolean(_ value: Bool) -> Data {
        Data([0x01, 0x01, value ? 0xFF : 0x00])
    }

    static func integer(_ value: Int) -> Data {
        if value == 0 {
            return Data([0x02, 0x01, 0x00])
        }
        var temp = value
        var bytes = [UInt8]()
        while temp > 0 {
            bytes.insert(UInt8(temp & 0xFF), at: 0)
            temp >>= 8
        }
        if (bytes[0] & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return wrap(tag: 0x02, content: Data(bytes))
    }

    static func integer(_ rawPositiveBytes: Data) -> Data {
        var bytes = Array(rawPositiveBytes)
        while bytes.count > 1 && bytes[0] == 0 && (bytes[1] & 0x80) == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return wrap(tag: 0x02, content: Data(bytes))
    }

    static func octetString(_ data: Data) -> Data {
        wrap(tag: 0x04, content: data)
    }

    static func bitString(_ data: Data, unusedBits: UInt8 = 0) -> Data {
        var body = Data([unusedBits])
        body.append(data)
        return wrap(tag: 0x03, content: body)
    }

    static func utf8String(_ string: String) -> Data {
        wrap(tag: 0x0C, content: Data(string.utf8))
    }

    static func bmpString(_ string: String) -> Data {
        var body = Data()
        for unit in string.utf16 {
            body.append(UInt8((unit >> 8) & 0xFF))
            body.append(UInt8(unit & 0xFF))
        }
        return wrap(tag: 0x1E, content: body)
    }

    static func oid(_ arcs: [UInt64]) -> Data {
        precondition(arcs.count >= 2)
        var body = Data([UInt8(arcs[0] * 40 + arcs[1])])
        for arc in arcs.dropFirst(2) {
            var val = arc
            var encoded = [UInt8(val & 0x7F)]
            val >>= 7
            while val > 0 {
                encoded.insert(UInt8((val & 0x7F) | 0x80), at: 0)
                val >>= 7
            }
            body.append(contentsOf: encoded)
        }
        return wrap(tag: 0x06, content: body)
    }

    static func x509Time(_ date: Date) -> Data {
        let cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents(in: utc, from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0

        if year >= 1950 && year <= 2049 {
            let formatted = String(
                format: "%02d%02d%02d%02d%02d%02dZ",
                year % 100, month, day, hour, minute, second
            )
            return wrap(tag: 0x17, content: Data(formatted.utf8))
        } else {
            let formatted = String(
                format: "%04d%02d%02d%02d%02d%02dZ",
                year, month, day, hour, minute, second
            )
            return wrap(tag: 0x18, content: Data(formatted.utf8))
        }
    }
}
