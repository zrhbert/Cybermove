import AudioToolbox
import CybermoveAudioUnit
import Foundation

/// The extension's principal class: the system asks it for the audio unit.
/// Named in the extension's Info.plist as NSExtensionPrincipalClass.
@objc(CybermovePannerFactory)
final class CybermovePannerFactory: NSObject, AUAudioUnitFactory {
    func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        try CybermovePannerUnit(componentDescription: componentDescription, options: [])
    }

    /// The system's request for this extension; the audio unit is created in `createAudioUnit`.
    func beginRequest(with context: NSExtensionContext) {}
}
