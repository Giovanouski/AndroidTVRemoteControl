
//
//  RemoteManager.swift
//
//  Created by Roman Odyshew on 15.10.2023.
//

import Foundation
import Network

public class RemoteManager {

    private let stateQueue = DispatchQueue(label: "remote.state")
    private let remoteQueue = DispatchQueue(label: "remote.connect")
    private let receiveQueue = DispatchQueue(label: "remote.receive")

    private var connection: NWConnection?
    private let tlsManager: TLSManager
    private let frameDecoder = FrameDecoder()

    private var secondConfigurationResponse = SecondConfigurationResponse()

    public var stateChanged: ((RemoteState) -> Void)?
    public var receiveData: ((Data?, Error?) -> Void)?
    public var deviceInfo: CommandNetwork.DeviceInfo

    public var logger: Logger?
    private let logPrefix = "Remote: "

    private var remoteState: RemoteState = .idle {
        didSet {
            let state = remoteState

            stateQueue.async { [weak self] in
                guard let self = self else { return }

                switch state {
                case .error(let error):
                    self.logger?.errorLog(
                        self.logPrefix + error.localizedDescription
                    )

                case .connected:
                    self.logger?.infoLog(self.logPrefix + "connected")

                case .idle:
                    self.logger?.infoLog(self.logPrefix + "idle")

                case .connectionSetUp:
                    self.logger?.infoLog(self.logPrefix + "connection set up")

                case .connectionPrepairing:
                    self.logger?.infoLog(self.logPrefix + "connection preparing")

                case .fisrtConfigMessageReceived:
                    self.logger?.infoLog(self.logPrefix + "configuration received")

                case .firstConfigSent:
                    self.logger?.infoLog(self.logPrefix + "first configuration sent")

                case .secondConfigSent:
                    self.logger?.infoLog(self.logPrefix + "second configuration sent")

                case .paired:
                    self.logger?.infoLog(self.logPrefix + "paired")
                }

                self.stateChanged?(state)
            }
        }
    }

    public init(
        _ tlsManager: TLSManager,
        _ deviceInfo: CommandNetwork.DeviceInfo,
        _ logger: Logger? = nil
    ) {
        self.tlsManager = tlsManager
        self.deviceInfo = deviceInfo
        self.logger = logger
    }

    // MARK: - Connection

    public func connect(_ host: String, timeout: Int = 60) {
        remoteQueue.async { [weak self] in
            self?.startConnection(host, timeout: timeout)
        }
    }

    private func startConnection(_ host: String, timeout: Int) {

        closeConnection()

        let address = host.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !address.isEmpty else {
            let error = NSError(
                domain: "RemoteManager",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Host cannot be empty"
                ]
            )

            remoteState = .error(.connectionFailed(error))
            return
        }

        let tlsParams: NWParameters

        switch tlsManager.getNWParams(remoteQueue, timeout: timeout) {
        case .Result(let params):
            tlsParams = params

        case .Error(let error):
            remoteState = .error(error)
            return
        }

        frameDecoder.reset()
        secondConfigurationResponse = SecondConfigurationResponse()

        let newConnection = NWConnection(
            host: NWEndpoint.Host(address),
            port: NWEndpoint.Port(integerLiteral: 6466),
            using: tlsParams
        )

        connection = newConnection

        newConnection.stateUpdateHandler = {
            [weak self, weak newConnection] state in

            guard let self = self,
                  let newConnection = newConnection,
                  self.connection === newConnection else {
                return
            }

            self.handleConnectionState(state)
        }

        logger?.infoLog(logPrefix + "Starting connection")

        newConnection.start(queue: remoteQueue)
    }

    public func disconnect() {
        remoteQueue.async { [self] in
            closeConnection()
            remoteState = .idle
        }
    }

    private func closeConnection() {
        let oldConnection = connection
        connection = nil

        oldConnection?.stateUpdateHandler = nil
        oldConnection?.cancel()

        frameDecoder.reset()
        secondConfigurationResponse = SecondConfigurationResponse()
    }

    private func fail(_ error: AndroidTVRemoteControlError) {
        closeConnection()
        remoteState = .error(error)
    }

    // MARK: - Sending

    public func send(_ request: RequestDataProtocol) {
        let payload = request.data

        var frame = Data(
            Encoder.encodeVarint(UInt(payload.count))
        )

        frame.append(payload)

        send(frame)
    }

    public func send(_ data: Data, _ nextData: Data? = nil) {
        var frame = data

        if let nextData = nextData {
            frame.append(nextData)
        }

        let outgoingData = frame

        remoteQueue.async { [weak self] in
            self?.sendFrame(outgoingData)
        }
    }

    private func sendFrame(_ frame: Data) {

        guard let currentConnection = connection else {
            return
        }

        currentConnection.send(
            content: frame,
            completion: .contentProcessed({
                [weak self, weak currentConnection] error in

                guard let self = self,
                      let currentConnection = currentConnection,
                      self.connection === currentConnection else {
                    return
                }

                if let error = error {
                    self.fail(.sendDataError(error))
                    return
                }

                self.logger?.debugLog(
                    self.logPrefix + "Message sent successfully"
                )
            })
        )
    }

    private func sendRequest(_ request: RequestDataProtocol) {
        let payload = request.data

        var frame = Data(
            Encoder.encodeVarint(UInt(payload.count))
        )

        frame.append(payload)

        sendFrame(frame)
    }

    // MARK: - Connection state

    private func handleConnectionState(_ state: NWConnection.State) {
        switch state {

        case .setup:
            remoteState = .connectionSetUp

        case .waiting(let error):
            fail(.connectionWaitingError(error))

        case .preparing:
            remoteState = .connectionPrepairing

        case .ready:
            remoteState = .connected
            receive()

        case .failed(let error):
            fail(.connectionFailed(error))

        case .cancelled:
            fail(.connectionCanceled)

        default:
            break
        }
    }

    // MARK: - Receiving

    private func receive() {

        guard let currentConnection = connection else {
            return
        }

        currentConnection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 4096
        ) { [weak self, weak currentConnection] data, _, isComplete, error in

            guard let self = self,
                  let currentConnection = currentConnection,
                  self.connection === currentConnection else {
                return
            }

            self.receiveQueue.async { [weak self] in
                self?.receiveData?(data, error)
            }

            if let error = error {
                self.fail(.receiveDataError(error))
                return
            }

            if let data = data, !data.isEmpty {

                do {
                    let frames = try self.frameDecoder.append(data)

                    for frame in frames {
                        self.handleFrame(frame)

                        guard self.connection === currentConnection else {
                            return
                        }
                    }

                } catch {
                    self.fail(.receiveDataError(error))
                    return
                }
            }

            if isComplete {

                let message = self.frameDecoder.hasPendingData
                    ? "Connection closed with an incomplete message"
                    : "Connection closed by remote device"

                let error = NSError(
                    domain: "RemoteManager",
                    code: 2,
                    userInfo: [
                        NSLocalizedDescriptionKey: message
                    ]
                )

                self.fail(.receiveDataError(error))
                return
            }

            self.receive()
        }
    }

    // MARK: - Frame processing

    private func handleFrame(_ frame: Data) {

        if handlePing(frame) {
            return
        }

        switch remoteState {

        case .connected:

            guard let configMessage =
                CommandNetwork.AndroidTVConfigurationMessage(frame) else {
                return
            }

            remoteState = .fisrtConfigMessageReceived(
                configMessage.deviceInfo
            )

            secondConfigurationResponse.modelName =
                configMessage.deviceInfo.model

            sendRequest(
                CommandNetwork.FirstConfigurationRequest(
                    deviceInfo: deviceInfo
                )
            )

            remoteState = .firstConfigSent

        case .firstConfigSent:

            guard CommandNetwork.FirstConfigurationResponse(
                data: frame
            ).isSuccess else {
                return
            }

            sendRequest(
                CommandNetwork.SecondConfigurationRequest()
            )

            remoteState = .secondConfigSent

        case .secondConfigSent:

            guard secondConfigurationResponse.parse(frame) else {
                return
            }

            guard secondConfigurationResponse.readyFullResponse else {
                return
            }

            remoteState = .paired(
                runningApp: secondConfigurationResponse.runAppName
            )

        default:

            // Unknown complete frames are safely discarded.
            break
        }
    }

    // MARK: - Keep alive

    private func handlePing(_ frame: Data) -> Bool {

        guard let ping = CommandNetwork.Ping(frame) else {
            return false
        }

        let pong = CommandNetwork.Pong(ping.val1)

        sendFrame(pong.data)

        return true
    }
}

extension RemoteManager {

    public enum RemoteState {
        case idle
        case connectionSetUp
        case connectionPrepairing
        case connected
        case fisrtConfigMessageReceived(CommandNetwork.DeviceInfo)
        case firstConfigSent
        case secondConfigSent
        case paired(runningApp: String?)
        case error(AndroidTVRemoteControlError)
    }
}
