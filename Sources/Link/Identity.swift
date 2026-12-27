import CryptoKit
import Foundation
import Network
import Security

public func linkDigest(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

/// Who a device is: a private key and a certificate made from it. Both ends keep the other's public key
/// from pairing and accept nothing else, so no outside authority is involved.
public final class LinkIdentity: @unchecked Sendable {
    public let key: P256.Signing.PrivateKey, id: Data
    let identity: sec_identity_t

    public init(_ key: P256.Signing.PrivateKey) throws {
        self.key = key; id = linkDigest(key.publicKey.x963Representation)
        guard let cert = SecCertificateCreateWithData(nil, try Self.certificate(key) as CFData),
              let sk = SecKeyCreateWithData(key.x963Representation as CFData, [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil),
              let i = SecIdentityCreate(nil, cert, sk), let s = sec_identity_create(i) else { throw LinkError.failed("This device's certificate couldn't be made.") }
        identity = s
    }

    // A minimal self-signed X.509 certificate.
    private static func der(_ tag: UInt8, _ parts: Data...) -> Data {
        let b = parts.reduce(Data(), +); var n = [UInt8](), c = b.count
        if c < 128 { n = [UInt8(c)] } else { while c > 0 { n.insert(UInt8(c & 255), at: 0); c >>= 8 }; n.insert(0x80 | UInt8(n.count), at: 0) }
        return Data([tag]) + Data(n) + b
    }
    private static func certificate(_ k: P256.Signing.PrivateKey) throws -> Data {
        let ecdsa = der(0x30, der(0x06, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])))
        let name = der(0x30, der(0x31, der(0x30, der(0x06, Data([0x55, 0x04, 0x03])), der(0x0C, Data("device".utf8)))))
        let dates = der(0x30, der(0x17, Data("250101000000Z".utf8)), der(0x17, Data("491231235959Z".utf8)))
        let tbs = der(0x30, der(0xA0, der(0x02, Data([2]))), der(0x02, Data([1])), ecdsa, name, dates, name, k.publicKey.derRepresentation)
        return der(0x30, tbs, ecdsa, der(0x03, Data([0]), try k.signature(for: tbs).derRepresentation))
    }

    /// TLS 1.3 with certificates on both sides. `trust` gets the other side's id and decides.
    public func parameters(trust: @escaping @Sendable (Data) -> Bool) -> NWParameters {
        let t = NWProtocolTLS.Options(), o = t.securityProtocolOptions
        sec_protocol_options_set_local_identity(o, identity)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv13); sec_protocol_options_set_max_tls_protocol_version(o, .TLSv13)
        sec_protocol_options_set_peer_authentication_required(o, true)
        sec_protocol_options_set_tls_resumption_enabled(o, false); sec_protocol_options_set_tls_tickets_enabled(o, false)
        sec_protocol_options_set_verify_block(o, { _, st, done in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(st).takeRetainedValue()) as? [SecCertificate]
            done(chain?.first.flatMap(Self.peer).map(trust) ?? false)
        }, DispatchQueue.global(qos: .userInitiated))
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.connectionTimeout = 6; tcp.enableKeepalive = true; tcp.keepaliveIdle = 20
        return NWParameters(tls: t, tcp: tcp)
    }
    private static func peer(_ c: SecCertificate) -> Data? { SecCertificateCopyKey(c).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? }.map(linkDigest) }
    /// The other side of a connection that is ready.
    public static func peer(of c: NWConnection) -> Data? {
        guard let m = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var out: Data?
        sec_protocol_metadata_access_peer_certificate_chain(m.securityProtocolMetadata) { if out == nil { out = peer(sec_certificate_copy_ref($0).takeRetainedValue()) } }
        return out
    }
}

public enum LinkError: LocalizedError, Equatable {
    case failed(String), unreachable, locked, refused(String)
    public var errorDescription: String? {
        switch self {
        case .failed(let s), .refused(let s): s
        case .unreachable: "The Mac can't be reached. Check that it's on, that VideoVault is open there, and that this device is on the same network."
        case .locked: "The library is locked."
        }
    }
}
