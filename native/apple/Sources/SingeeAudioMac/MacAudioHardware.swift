// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import SingeeAssets
import SingeeRT

enum MacAudioHardware {
    static let internalSampleRate: Float64 = Double(SINGEE_RT_SAMPLE_RATE)
    static let preferredBufferFrames: UInt32 = 128
    static let maxFramesPerSlice: UInt32 = UInt32(SINGEE_RT_MAX_FRAMES)

    // FourCC data source codes for built-in output jacks.
    private static let dataSourceHeadphones: UInt32 = 0x6864_706E // 'hdpn'
    private static let dataSourceLineOut: UInt32 = 0x6C69_6E65    // 'line'
    private static let dataSourceSPDIF: UInt32 = 0x7370_6466      // 'spdf'

    static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }

    static func defaultInputDeviceID() -> AudioObjectID? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func listDevices(scope: AudioObjectPropertyScope) -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var deviceIDs = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }
        return deviceIDs.compactMap { deviceInfo(for: $0, scope: scope) }
    }

    static func deviceInfo(
        for deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> AudioDeviceInfo? {
        guard deviceID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        guard streamChannelCount(deviceID: deviceID, scope: scope) > 0 else { return nil }

        let uid = stringProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyDeviceUID,
            scope: kAudioObjectPropertyScopeGlobal
        ) ?? ""
        let name = stringProperty(
            objectID: deviceID,
            selector: kAudioObjectPropertyName,
            scope: kAudioObjectPropertyScopeGlobal
        ) ?? L10n.tr("audio.mac.device.fallback_name")
        let transport = scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            scope: kAudioObjectPropertyScopeGlobal,
            defaultValue: UInt32(0)
        )
        let isBluetooth =
            transport == kAudioDeviceTransportTypeBluetooth ||
            transport == kAudioDeviceTransportTypeBluetoothLE
        let isBuiltInSpeaker: Bool
        if scope == kAudioObjectPropertyScopeOutput && transport == kAudioDeviceTransportTypeBuiltIn {
            if let dataSource: UInt32 = optionalScalarProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyDataSource,
                scope: kAudioObjectPropertyScopeOutput
            ) {
                isBuiltInSpeaker =
                    dataSource != dataSourceHeadphones &&
                    dataSource != dataSourceLineOut &&
                    dataSource != dataSourceSPDIF
            } else {
                let headphoneKeywords = ["headphone", "耳机", "ヘッドフォン", "ヘッドホン", "헤드폰", "casque", "kopfhörer"] // i18n-ignore
                isBuiltInSpeaker = !headphoneKeywords.contains { name.localizedCaseInsensitiveContains($0) }
            }
        } else {
            isBuiltInSpeaker = false
        }

        let nominalSampleRate = scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyNominalSampleRate,
            scope: kAudioObjectPropertyScopeGlobal,
            defaultValue: internalSampleRate
        )
        let latencyFrames = scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyLatency,
            scope: scope,
            defaultValue: UInt32(0)
        )
        let safetyOffsetFrames = scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertySafetyOffset,
            scope: scope,
            defaultValue: UInt32(0)
        )
        let streamLatencyFrames = maxStreamLatencyFrames(deviceID: deviceID, scope: scope)

        return AudioDeviceInfo(
            id: deviceID,
            uid: uid,
            name: name,
            isBluetooth: isBluetooth,
            isBuiltInSpeaker: isBuiltInSpeaker,
            nominalSampleRate: nominalSampleRate,
            latencyFrames: latencyFrames,
            safetyOffsetFrames: safetyOffsetFrames,
            streamLatencyFrames: streamLatencyFrames
        )
    }

    static func maxStreamLatencyFrames(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }
        let count = Int(dataSize) / MemoryLayout<AudioStreamID>.size
        guard count > 0 else { return 0 }
        var streamIDs = Array(repeating: AudioStreamID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &streamIDs) == noErr else {
            return 0
        }
        var maxLatency: UInt32 = 0
        for streamID in streamIDs where streamID != AudioStreamID(kAudioObjectUnknown) {
            let latency = scalarProperty(
                objectID: streamID,
                selector: kAudioStreamPropertyLatency,
                scope: kAudioObjectPropertyScopeGlobal,
                defaultValue: UInt32(0)
            )
            if latency > maxLatency {
                maxLatency = latency
            }
        }
        return maxLatency
    }

    static func bufferFrameSize(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> UInt32 {
        scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyBufferFrameSize,
            scope: scope,
            defaultValue: preferredBufferFrames
        )
    }

    static func setPreferredBufferFrameSize(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope,
        frames: UInt32 = preferredBufferFrames
    ) {
        var range = AudioValueRange(mMinimum: Double(frames), mMaximum: Double(frames))
        var rangeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var target = frames
        if AudioObjectGetPropertyData(deviceID, &rangeAddress, 0, nil, &rangeSize, &range) == noErr {
            let clamped = max(range.mMinimum, min(Double(frames), range.mMaximum))
            if clamped.isFinite && clamped >= 16 {
                target = UInt32(clamped.rounded())
            }
        }
        var sizeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &sizeAddress, &isSettable) == noErr,
              isSettable.boolValue else {
            return
        }
        _ = AudioObjectSetPropertyData(
            deviceID,
            &sizeAddress,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &target
        )
    }

    static func streamChannelCount(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, raw) == noErr else {
            return 0
        }
        let abl = raw.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(abl).reduce(0) { $0 &+ $1.mNumberChannels }
    }

    static func resolveProcessObjectID(for pid: pid_t) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutablePID = pid
        var processObjectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &mutablePID,
            &size,
            &processObjectID
        )
        guard status == noErr else {
            return AudioObjectID(kAudioObjectUnknown)
        }
        return processObjectID
    }

    static func resolveSelfProcessObjectID() -> AudioObjectID {
        resolveProcessObjectID(for: getpid())
    }

    static func listRunningAudioApps() -> [RunningAudioAppInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objectIDs = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &objectIDs
        ) == noErr else {
            return []
        }

        let selfPID = getpid()
        let selfObjectID = resolveSelfProcessObjectID()
        var results: [RunningAudioAppInfo] = []
        results.reserveCapacity(objectIDs.count)

        for objectID in objectIDs {
            if objectID == AudioObjectID(kAudioObjectUnknown) || objectID == selfObjectID {
                continue
            }
            let pid = scalarProperty(
                objectID: objectID,
                selector: kAudioProcessPropertyPID,
                scope: kAudioObjectPropertyScopeGlobal,
                defaultValue: pid_t(-1)
            )
            if pid <= 0 || pid == selfPID {
                continue
            }
            let runningApp = NSRunningApplication(processIdentifier: pid)
            let propBundleID = stringProperty(
                objectID: objectID,
                selector: kAudioProcessPropertyBundleID,
                scope: kAudioObjectPropertyScopeGlobal
            )
            let bundleID = runningApp?.bundleIdentifier ?? propBundleID
            let isRunning = scalarProperty(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunning,
                scope: kAudioObjectPropertyScopeGlobal,
                defaultValue: UInt32(0)
            ) != 0

            let displayName: String
            if let localized = runningApp?.localizedName, !localized.isEmpty {
                displayName = localized
            } else if isRunning {
                displayName = (bundleID?.isEmpty == false ? bundleID! : L10n.fmt("audio.mac.process.fallback_name", pid))
            } else {
                continue
            }
            results.append(
                RunningAudioAppInfo(id: objectID, pid: pid, name: displayName, bundleID: bundleID)
            )
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func interleavedFloatASBD(channels: UInt32) -> AudioStreamBasicDescription {
        let bytesPerSample = UInt32(MemoryLayout<Float>.size)
        let bytesPerFrame = bytesPerSample * channels
        return AudioStreamBasicDescription(
            mSampleRate: internalSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: bytesPerSample * 8,
            mReserved: 0
        )
    }

    static func makeOutputAUHAL(
        deviceID: AudioObjectID,
        configureBufferSize: Bool = true,
        context: UnsafeMutablePointer<SingeeRTContext>,
        callback: @escaping AURenderCallback
    ) throws(MacAudioEngineError) -> AudioUnit {
        let unit = try instantiateHALOutput()
        do {
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Input, element: 1, value: 0)
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Output, element: 0, value: 1)
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_CurrentDevice, scope: kAudioUnitScope_Global, element: 0, value: deviceID)
            try setUnitUInt32(unit, property: kAudioUnitProperty_MaximumFramesPerSlice, scope: kAudioUnitScope_Global, element: 0, value: maxFramesPerSlice)
            if configureBufferSize {
                setPreferredBufferFrameSize(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
            }

            var asbd = interleavedFloatASBD(channels: 2)
            try checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_StreamFormat,
                    kAudioUnitScope_Input,
                    0,
                    &asbd,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                )
            )
            var cb = AURenderCallbackStruct(
                inputProc: callback,
                inputProcRefCon: UnsafeMutableRawPointer(context)
            )
            try checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_SetRenderCallback,
                    kAudioUnitScope_Input,
                    0,
                    &cb,
                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)
                )
            )
            try checkStatus(AudioUnitInitialize(unit))
            return unit
        } catch {
            disposeUnit(unit)
            throw error
        }
    }

    static func makeInputAUHAL(
        deviceID: AudioObjectID,
        channels: UInt32,
        preferLastChannels: Bool,
        configureBufferSize: Bool,
        context: UnsafeMutablePointer<SingeeRTContext>,
        callback: @escaping AURenderCallback
    ) throws(MacAudioEngineError) -> AudioUnit {
        let unit = try instantiateHALOutput()
        do {
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Input, element: 1, value: 1)
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Output, element: 0, value: 0)
            try setUnitUInt32(unit, property: kAudioOutputUnitProperty_CurrentDevice, scope: kAudioUnitScope_Global, element: 0, value: deviceID)
            try setUnitUInt32(unit, property: kAudioUnitProperty_MaximumFramesPerSlice, scope: kAudioUnitScope_Global, element: 0, value: maxFramesPerSlice)
            if configureBufferSize {
                setPreferredBufferFrameSize(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
            }

            var hwFormat = AudioStreamBasicDescription()
            var hwSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let hwStatus = AudioUnitGetProperty(
                unit,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Input,
                1,
                &hwFormat,
                &hwSize
            )

            var asbd = interleavedFloatASBD(channels: channels)
            try checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_StreamFormat,
                    kAudioUnitScope_Output,
                    1,
                    &asbd,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                )
            )

            if hwStatus == noErr {
                let hwChannels = hwFormat.mChannelsPerFrame
                if channels == 1 && hwChannels > 1 {
                    var map: [Int32] = [0]
                    _ = AudioUnitSetProperty(
                        unit,
                        kAudioOutputUnitProperty_ChannelMap,
                        kAudioUnitScope_Output,
                        1,
                        &map,
                        UInt32(map.count * MemoryLayout<Int32>.size)
                    )
                } else if channels == 2 && hwChannels > 2 && preferLastChannels {
                    var map: [Int32] = [Int32(hwChannels - 2), Int32(hwChannels - 1)]
                    _ = AudioUnitSetProperty(
                        unit,
                        kAudioOutputUnitProperty_ChannelMap,
                        kAudioUnitScope_Output,
                        1,
                        &map,
                        UInt32(map.count * MemoryLayout<Int32>.size)
                    )
                }
            }

            var cb = AURenderCallbackStruct(
                inputProc: callback,
                inputProcRefCon: UnsafeMutableRawPointer(context)
            )
            try checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_SetInputCallback,
                    kAudioUnitScope_Global,
                    0,
                    &cb,
                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)
                )
            )
            try checkStatus(AudioUnitInitialize(unit))
            return unit
        } catch {
            disposeUnit(unit)
            throw error
        }
    }

    static func disposeUnit(_ unit: AudioUnit) {
        _ = AudioOutputUnitStop(unit)
        _ = AudioUnitUninitialize(unit)
        _ = AudioComponentInstanceDispose(unit)
    }

    struct CreatedTap {
        let tapID: AudioObjectID
        let aggregateDeviceID: AudioObjectID
        let includedOutputSubDevice: Bool
    }

    static func createProcessTapAggregate(
        mode: MacAccompanimentMode,
        target: TapTargetSelection,
        selfObjectID: AudioObjectID,
        outputUID: String?
    ) throws(MacAudioEngineError) -> CreatedTap {
        let description: CATapDescription
        do {
            switch target {
            case .allSystemExcludingSelf:
                try validateTapTargetList(targets: [], selfObjectID: selfObjectID)
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: [selfObjectID])
            case .specificApp(let appObjectID):
                let validated = try validateTapTargetList(targets: [appObjectID], selfObjectID: selfObjectID)
                description = CATapDescription(stereoMixdownOfProcesses: validated)
            }
        } catch {
            throw .tapSafety(error)
        }

        let tapUUID = UUID()
        description.name = "Singee Accompaniment Tap"
        description.uuid = tapUUID
        description.isPrivate = true
        description.muteBehavior = mode.expectedMuteBehavior ?? .unmuted

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr, tapID != AudioObjectID(kAudioObjectUnknown) else {
            throw .coreAudioFailure(tapStatus == noErr ? kAudioHardwareUnspecifiedError : tapStatus)
        }

        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapUUID.uuidString,
            kAudioSubTapDriftCompensationKey: true,
        ]

        func createAggregate(includeOutputSubDevice: Bool) -> (OSStatus, AudioObjectID) {
            var composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Singee-Tap",
                kAudioAggregateDeviceUIDKey: "com.singee.tap-agg.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [tapEntry],
            ]
            if let outputUID, !outputUID.isEmpty {
                composition[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
                composition[kAudioAggregateDeviceClockDeviceKey] = outputUID
                if includeOutputSubDevice {
                    composition[kAudioAggregateDeviceSubDeviceListKey] = [
                        [kAudioSubDeviceUIDKey: outputUID]
                    ]
                }
            }
            var aggID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggID)
            return (status, aggID)
        }

        let (firstStatus, firstAggID) = createAggregate(includeOutputSubDevice: false)
        if firstStatus == noErr,
           firstAggID != AudioObjectID(kAudioObjectUnknown),
           streamChannelCount(deviceID: firstAggID, scope: kAudioObjectPropertyScopeInput) > 0 {
            return CreatedTap(
                tapID: tapID,
                aggregateDeviceID: firstAggID,
                includedOutputSubDevice: false
            )
        }
        if firstAggID != AudioObjectID(kAudioObjectUnknown) {
            _ = AudioHardwareDestroyAggregateDevice(firstAggID)
        }

        if let outputUID, !outputUID.isEmpty {
            let (secondStatus, secondAggID) = createAggregate(includeOutputSubDevice: true)
            if secondStatus == noErr, secondAggID != AudioObjectID(kAudioObjectUnknown) {
                return CreatedTap(
                    tapID: tapID,
                    aggregateDeviceID: secondAggID,
                    includedOutputSubDevice: true
                )
            }
            _ = AudioHardwareDestroyProcessTap(tapID)
            throw .coreAudioFailure(secondStatus == noErr ? kAudioHardwareUnspecifiedError : secondStatus)
        }

        _ = AudioHardwareDestroyProcessTap(tapID)
        throw .coreAudioFailure(firstStatus == noErr ? kAudioHardwareUnspecifiedError : firstStatus)
    }

    static func checkStatus(_ status: OSStatus) throws(MacAudioEngineError) {
        if status != noErr {
            throw .coreAudioFailure(status)
        }
    }

    private static func instantiateHALOutput() throws(MacAudioEngineError) -> AudioUnit {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw .coreAudioFailure(kAudioUnitErr_InvalidElement)
        }
        var instance: AudioUnit?
        try checkStatus(AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else {
            throw .coreAudioFailure(kAudioUnitErr_Uninitialized)
        }
        return unit
    }

    private static func setUnitUInt32(
        _ unit: AudioUnit,
        property: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        value: UInt32
    ) throws(MacAudioEngineError) {
        var mutable = value
        try checkStatus(
            AudioUnitSetProperty(
                unit,
                property,
                scope,
                element,
                &mutable,
                UInt32(MemoryLayout<UInt32>.size)
            )
        )
    }

    private static func stringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &unmanaged)
        guard status == noErr, let retained = unmanaged else {
            return nil
        }
        return retained.takeRetainedValue() as String
    }

    private static func optionalScalarProperty<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        let raw = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { raw.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, raw)
        guard status == noErr else { return nil }
        return raw.move()
    }

    private static func scalarProperty<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        defaultValue: T
    ) -> T {
        optionalScalarProperty(objectID: objectID, selector: selector, scope: scope) ?? defaultValue
    }
}
#endif
