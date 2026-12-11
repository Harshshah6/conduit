import Foundation
import Network
import Security

public enum TLSConfigurationFactory {
    /// Builds TLS 1.3 `NWParameters` with optional local `SecIdentity` and peer SPKI verification.
    public static func makeTLSParameters(
        localSecIdentity: SecIdentity?,
        requireClientCert: Bool = true,
        verifyQueue: DispatchQueue,
        peerCertificateValidator: @escaping @Sendable (_ leafCertificate: SecCertificate, _ spkiHex: String) -> Bool
    ) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        let secOptions = tlsOptions.securityProtocolOptions

        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(secOptions, ConduitProtocolConstants.alpnIdentifier)

        if let localSecIdentity,
           let secIdentityRef = sec_identity_create(localSecIdentity) {
            sec_protocol_options_set_local_identity(secOptions, secIdentityRef)
        }

        if requireClientCert {
            sec_protocol_options_set_peer_authentication_required(secOptions, true)
        }

        sec_protocol_options_set_verify_block(secOptions, { _, trust, completion in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard SecTrustGetCertificateCount(secTrust) > 0,
                  let certChain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let leaf = certChain.first,
                  let spkiHex = X509CertificateBuilder.spkiFingerprintHex(for: leaf) else {
                completion(false)
                return
            }
            completion(peerCertificateValidator(leaf, spkiHex))
        }, verifyQueue)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 15

        let parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        parameters.includePeerToPeer = true
        return parameters
    }
}
