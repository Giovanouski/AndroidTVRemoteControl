//
//  TLSManager.swift
//
//  Created by Roman Odyshew on 15.10.2023.
//

import Foundation
import Network
import Security

public class TLSManager {
    public var certificateProvider: () -> Result<CFArray?>
    public var secTrustClosure: ((SecTrust) -> Void)?
    public var serverTrustValidator: ((SecTrust) -> Bool)?

    public init(
        _ certificateProviderClosure: @escaping () -> Result<CFArray?>
    ) {
        self.certificateProvider = certificateProviderClosure
    }

    func getNWParams(
        _ queue: DispatchQueue,
        timeout: Int = 60
    ) -> Result<NWParameters> {

        var rawItems: CFArray?

        switch certificateProvider() {
        case .Result(let items):
            rawItems = items

        case .Error(let error):
            return .Error(error)
        }

        guard let items = rawItems as? [[String: Any]] else {
            return .Error(.unexpectedCertData)
        }

        guard let cfIdentity =
            items.first?[kSecImportItemIdentity as String] as? CFTypeRef,
            CFGetTypeID(cfIdentity) == SecIdentityGetTypeID()
        else {
            return .Error(.extractCFTypeRefError)
        }

        let clientIdentity = cfIdentity as! SecIdentity

        guard let secIdentity = sec_identity_create(clientIdentity) else {
            return .Error(.secIdentityCreateError)
        }

        let options = NWProtocolTLS.Options()

        let validator = serverTrustValidator
        let trustObserver = secTrustClosure

        sec_protocol_options_set_verify_block(
            options.securityProtocolOptions,
            { _, secTrust, completionHandler in

                let serverTrust = sec_trust_copy_ref(secTrust)
                    .takeRetainedValue()

                let accepted = validator?(serverTrust)
                    ?? SecTrustEvaluateWithError(serverTrust, nil)

                if accepted {
                    trustObserver?(serverTrust)
                }

                completionHandler(accepted)
            },
            queue
        )

        sec_protocol_options_set_challenge_block(
            options.securityProtocolOptions,
            { _, completionHandler in
                completionHandler(secIdentity)
            },
            queue
        )

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.connectionTimeout = timeout

        return .Result(
            NWParameters(
                tls: options,
                tcp: tcpOptions
            )
        )
    }
}