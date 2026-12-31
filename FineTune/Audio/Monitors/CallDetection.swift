import AudioToolbox

/// During a call macOS turns down every app except the one that has the call. A tap mutes that app and plays its
/// sound from this process instead, so macOS would turn down the voice itself and the call goes silent.
/// Such an app is therefore left alone until the call ends.
nonisolated enum CallDetection {
    static let macSpeakers = "BuiltInSpeakerDevice"

    /// With the Mac's speakers, a call app also reads from the speaker (the reference for removing echo) and an app
    /// that only records does not. Other outputs do not show that reliably, so there a live microphone is enough:
    /// a missed call is silent, a wrong guess only pauses this app's settings.
    static func isCall(inputRunning: Bool, outputRunning: Bool, inputs: Set<String>, outputs: Set<String>) -> Bool {
        guard inputRunning, outputRunning else { return false }
        return !inputs.isDisjoint(with: outputs) || outputs != [macSpeakers]
    }

    static func isCall(_ process: AudioObjectID) -> Bool {
        guard (try? process.readBool(kAudioProcessPropertyIsRunningInput)) == true,
              (try? process.readBool(kAudioProcessPropertyIsRunningOutput)) == true else { return false }
        return isCall(inputRunning: true, outputRunning: true,
                      inputs: process.readProcessDeviceUIDs(.input), outputs: process.readProcessDeviceUIDs(.output))
    }
}

private nonisolated extension AudioObjectID {
    func readProcessDeviceUIDs(_ scope: AudioScope) -> Set<String> {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices, mScope: scope.propertyScope, mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: .unknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Set(ids.compactMap { try? $0.readDeviceUID() })
    }
}
