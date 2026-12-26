import Foundation
import Network
import CryptoKit

/// Encrypted connection that only opens with the shared pairing secret. Proof only: the real app should use
/// per-device certificates over TLS 1.3, which also protect past traffic if a secret ever leaks.
public func pairedTLS(_ secret: Data) -> NWParameters {
    let t = NWProtocolTLS.Options(), o = t.securityProtocolOptions
    let k = secret.withUnsafeBytes { DispatchData(bytes: $0) }, i = Data("vault".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    sec_protocol_options_add_pre_shared_key(o, k as __DispatchData, i as __DispatchData)
    sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
    sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12); sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
    return NWParameters(tls: t)
}
/// Secret first path component, so other apps on the device can't use the relay.
public func pathToken(_ secret: Data) -> String { HMAC<SHA256>.authenticationCode(for: Data("path".utf8), using: SymmetricKey(data: secret)).map { String(format: "%02x", $0) }.joined() }

/// AVPlayer can't use a paired connection itself, so it talks to this loopback-only relay, which forwards to the Mac.
public final class Relay: @unchecked Sendable {
    let l: NWListener, q = DispatchQueue(label: "relay", attributes: .concurrent)
    public init(host: String, port: UInt16, secret: Data) throws {
        let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        l = try NWListener(using: p)
        l.newConnectionHandler = { [q] a in
            let b = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: pairedTLS(secret))
            a.start(queue: q); b.start(queue: q); Relay.pump(a, b); Relay.pump(b, a)
        }
    }
    public func start() async -> UInt16 {
        await withCheckedContinuation { c in l.stateUpdateHandler = { [l] s in if case .ready = s { l.stateUpdateHandler = nil; c.resume(returning: l.port!.rawValue) } }; l.start(queue: q) }
    }
    static func pump(_ a: NWConnection, _ b: NWConnection) {
        a.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { d, _, end, e in
            if let d, !d.isEmpty { b.send(content: d, completion: .contentProcessed { x in x == nil ? pump(a, b) : a.cancel() }) } else if end || e != nil { a.cancel(); b.cancel() } else { pump(a, b) }
        }
    }
}
/// What the iPhone signs: this TV, this request, and the TV's one-time key.
public func approvalMessage(tv: String, request: String, tvKey: String) -> Data { Data("videovault-unlock|\(tv)|\(request)|\(tvKey)".utf8) }
