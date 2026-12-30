// SPDX-License-Identifier: AGPL-3.0-only
// The frame layout follows WebRTCClient.swift of SimpleX Chat for iOS,
// Copyright (c) 2023 SimpleX Chat. All rights reserved. Licensed under AGPL-3.0.
import CoreBridge
import Foundation
@preconcurrency import WebRTC

/// Hands every frame of one call to the core. WebRTC calls it on its own threads and drops a frame
/// that comes back as nil, so nothing leaves unencrypted when the core refuses.
final class FrameCrypto: NSObject, RTCFrameEncryptorDelegate, RTCFrameDecryptorDelegate, Sendable {
    private let frames: MediaFrames

    init(frames: MediaFrames) { self.frames = frames }

    func frameEncryptor(
        _ encryptor: RTCFrameEncryptor, mediaType: RTCRtpMediaType, withFrame unencrypted: Data
    ) -> Data? {
        Self.kind(mediaType).flatMap { frames.seal(unencrypted, $0) }
    }

    func frameDecryptor(
        _ decryptor: RTCFrameDecryptor, mediaType: RTCRtpMediaType, withFrame encrypted: Data
    ) -> Data? {
        Self.kind(mediaType).flatMap { frames.open(encrypted, $0) }
    }

    private static func kind(_ type: RTCRtpMediaType) -> MediaFrames.Kind? {
        switch type {
        case .audio: .audio
        case .video: .video
        default: nil
        }
    }
}

/// WebRTC keeps its delegates weakly, so this holds everything for as long as the call lasts.
@MainActor
struct FrameGuards {
    private let crypto: FrameCrypto
    private let encryptor: RTCFrameEncryptor
    private let decryptor: RTCFrameDecryptor

    init(frames: MediaFrames) {
        crypto = FrameCrypto(frames: frames)
        encryptor = RTCFrameEncryptor(sizeChange: Int32(MediaFrames.overhead))
        decryptor = RTCFrameDecryptor(sizeChange: 0)
        encryptor.delegate = crypto
        decryptor.delegate = crypto
    }

    func protectSenders(of connection: RTCPeerConnection) {
        connection.senders.forEach { $0.setRtcFrameEncryptor(encryptor) }
    }

    func protectReceivers(of connection: RTCPeerConnection) {
        connection.receivers.forEach { $0.setRtcFrameDecryptor(decryptor) }
    }
}
