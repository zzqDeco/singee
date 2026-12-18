// SPDX-License-Identifier: Apache-2.0

import Accelerate
import Foundation
import FoundationModels
import MusicUnderstanding
import Speech

#if canImport(CoreAI)
import CoreAI
#elseif !targetEnvironment(simulator)
#error("CoreAI framework is required on macOS 27 and iOS 27 device SDKs.")
#endif

/// Native Apple 27 frameworks backed by Singee's ML adapter module.
public enum AppleMLFramework: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case coreAI = "CoreAI"
    case musicUnderstanding = "MusicUnderstanding"
    case bnnsGraph = "Accelerate (BNNSGraph)"
    case speech = "Speech"
    case foundationModels = "FoundationModels"

    public var id: String { rawValue }
}

/// Honest compile-time / integration readiness for each native Apple 27 ML adapter.
public enum AppleMLReadiness: String, Sendable, Equatable, Codable {
    /// Framework is compiled and linked in this SDK; runtime adapter lands in a later phase.
    case frameworkLinked = "framework_linked"
    /// Framework is compiled and linked; feature is scheduled for a later optional phase.
    case planned = "planned"
    /// Framework is absent from the iOS Simulator 27 SDK (present on macOS 27 and iOS 27 device SDKs).
    case unavailableInSimulator = "unavailable_in_simulator"
}

/// Metadata describing an Apple 27 ML adapter implementing a cross-platform Rust outbound port.
public struct AppleMLAdapterDescriptor: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let framework: AppleMLFramework
    public let role: String
    public let targetPhase: Int
    public let isRealTimeSafe: Bool
    public let isCompiledIn: Bool
    public let requiresModelPack: Bool
    public let readiness: AppleMLReadiness

    public init(
        id: String,
        framework: AppleMLFramework,
        role: String,
        targetPhase: Int,
        isRealTimeSafe: Bool,
        isCompiledIn: Bool,
        requiresModelPack: Bool,
        readiness: AppleMLReadiness
    ) {
        self.id = id
        self.framework = framework
        self.role = role
        self.targetPhase = targetPhase
        self.isRealTimeSafe = isRealTimeSafe
        self.isCompiledIn = isCompiledIn
        self.requiresModelPack = requiresModelPack
        self.readiness = readiness
    }
}

/// Marker protocol implemented by concrete Apple 27 ML adapters in Phases 1-3.
public protocol AppleMLAdapter: Sendable {
    var descriptor: AppleMLAdapterDescriptor { get }
}

/// Compile-time Apple 27 native ML availability for the current build target.
public struct AppleMLCapabilities: Sendable, Equatable, Codable {
    public let supportsCoreAI: Bool
    public let supportsMusicUnderstanding: Bool
    public let supportsBNNSGraph: Bool
    public let supportsSpeech: Bool
    public let supportsFoundationModels: Bool
    public let adapters: [AppleMLAdapterDescriptor]

    public init(
        supportsCoreAI: Bool,
        supportsMusicUnderstanding: Bool,
        supportsBNNSGraph: Bool,
        supportsSpeech: Bool,
        supportsFoundationModels: Bool,
        adapters: [AppleMLAdapterDescriptor]
    ) {
        self.supportsCoreAI = supportsCoreAI
        self.supportsMusicUnderstanding = supportsMusicUnderstanding
        self.supportsBNNSGraph = supportsBNNSGraph
        self.supportsSpeech = supportsSpeech
        self.supportsFoundationModels = supportsFoundationModels
        self.adapters = adapters
    }

    /// Capabilities compiled into the active SDK target.
    public static var current: AppleMLCapabilities {
        #if canImport(CoreAI)
        let hasCoreAI = true
        let coreAIReadiness: AppleMLReadiness = .frameworkLinked
        #else
        let hasCoreAI = false
        let coreAIReadiness: AppleMLReadiness = .unavailableInSimulator
        #endif

        return AppleMLCapabilities(
            supportsCoreAI: hasCoreAI,
            supportsMusicUnderstanding: true,
            supportsBNNSGraph: true,
            supportsSpeech: true,
            supportsFoundationModels: true,
            adapters: [
                AppleMLAdapterDescriptor(
                    id: "music-understanding",
                    framework: .musicUnderstanding,
                    role: "Key, loudness, structure, rhythm, and vocal activity analysis",
                    targetPhase: 1,
                    isRealTimeSafe: false,
                    isCompiledIn: true,
                    requiresModelPack: false,
                    readiness: .frameworkLinked
                ),
                AppleMLAdapterDescriptor(
                    id: "core-ai-offline",
                    framework: .coreAI,
                    role: "Offline neural inference and MDX-Net vocal removal (.aimodel / .aimodelc)",
                    targetPhase: 2,
                    isRealTimeSafe: false,
                    isCompiledIn: hasCoreAI,
                    requiresModelPack: true,
                    readiness: coreAIReadiness
                ),
                AppleMLAdapterDescriptor(
                    id: "bnns-graph-rt",
                    framework: .bnnsGraph,
                    role: "Deterministic CPU audio-thread ML graphs",
                    targetPhase: 3,
                    isRealTimeSafe: true,
                    isCompiledIn: true,
                    requiresModelPack: true,
                    readiness: .planned
                ),
                AppleMLAdapterDescriptor(
                    id: "speech-lyrics",
                    framework: .speech,
                    role: "Optional on-device lyric overlay",
                    targetPhase: 3,
                    isRealTimeSafe: false,
                    isCompiledIn: true,
                    requiresModelPack: false,
                    readiness: .planned
                ),
                AppleMLAdapterDescriptor(
                    id: "foundation-models-presets",
                    framework: .foundationModels,
                    role: "Optional natural-language preset assistant",
                    targetPhase: 3,
                    isRealTimeSafe: false,
                    isCompiledIn: true,
                    requiresModelPack: false,
                    readiness: .planned
                ),
            ]
        )
    }
}
