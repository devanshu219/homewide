// FineTune/Views/Components/VolumeControlName.swift
import SwiftUI

extension EnvironmentValues {
    /// The app or device a row belongs to. Its mute button, slider and percentage read this out for VoiceOver.
    @Entry var volumeControlName: String = ""
}
