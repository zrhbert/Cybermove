import AudioToolbox
import AVFoundation
import CybermoveCore
import Synchronization

/// Cybermove as an audio unit (a music effect). Eight audio input channels are
/// panned over the eight outputs of a cube. Input channel n is driven by
/// signal n of the Cybermove system on MIDI channel 15: its position moves the
/// input towards the corners and sets its loudness (full at the origin, silent
/// at distance 1 from it), and its volume scales that. The "Volume"
/// parameter scales the whole output.
public final class CybermovePannerUnit: AUAudioUnit {
    public static let channelCount = CubeCornerLayout().outputCount
    /// The MIDI channel of the system that drives the inputs (Realtimer's default, 15).
    static let midiChannel: UInt8 = 14

    public static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_MusicEffect,
        componentSubType: fourCharCode("cmvm"),
        componentManufacturer: fourCharCode("CMov"),
        componentFlags: 0,
        componentFlagsMask: 0
    )

    /// Everything the audio and MIDI threads share. Kept behind a single lock,
    /// and read in short sections.
    private struct State {
        var decoder = CybermoveDecoder(config: CybermoveConfig(channels: [CybermovePannerUnit.midiChannel]))
        var parser = MidiParser()
        /// Gain from each input (row) to each output (column), row-major.
        var matrix = Array(repeating: 0.0, count: CybermovePannerUnit.channelCount * CybermovePannerUnit.channelCount)
        var master = 1.0
    }

    /// Shared with the render and MIDI blocks, which outlive any one access to `self`.
    /// `inputBuffer` is set only between `allocateRenderResources` and
    /// `deallocateRenderResources`, which the host never runs during a render.
    private final class Shared: @unchecked Sendable {
        let state = Mutex(State())
        var inputBuffer: AVAudioPCMBuffer?
    }

    private let shared = Shared()
    private let format: AVAudioFormat
    private var inputBusNode: AUAudioUnitBus?
    private var outputBusNode: AUAudioUnitBus?
    private var inputBusArray: AUAudioUnitBusArray?
    private var outputBusArray: AUAudioUnitBusArray?

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        let layout = AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(Self.channelCount)
        )!
        format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
            interleaved: false, channelLayout: layout
        )
        try super.init(componentDescription: componentDescription, options: options)

        inputBusNode = try AUAudioUnitBus(format: format)
        outputBusNode = try AUAudioUnitBus(format: format)
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBusNode!])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBusNode!])

        let volume = AUParameterTree.createParameter(
            withIdentifier: "volume", name: "Volume", address: 0, min: 0, max: 1,
            unit: .generic, unitName: nil, flags: [.flag_IsReadable, .flag_IsWritable],
            valueStrings: nil, dependentParameters: nil
        )
        volume.value = 1
        let tree = AUParameterTree.createTree(withChildren: [volume])
        let shared = self.shared
        tree.implementorValueObserver = { _, value in
            shared.state.withLock { $0.master = Double(value) }
        }
        parameterTree = tree
    }

    public override var inputBusses: AUAudioUnitBusArray { inputBusArray! }
    public override var outputBusses: AUAudioUnitBusArray { outputBusArray! }

    public override var canProcessInPlace: Bool { false }

    /// The unit has one configuration: eight inputs and eight outputs. Hosts
    /// check this before they connect the unit.
    public override var channelCapabilities: [NSNumber]? { [NSNumber(value: Self.channelCount), NSNumber(value: Self.channelCount)] }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
        }
        shared.inputBuffer = buffer
    }

    public override func deallocateRenderResources() {
        shared.inputBuffer = nil
        super.deallocateRenderResources()
    }

    /// Applies the MIDI events the host queued for this block. Hosts deliver MIDI
    /// in the render block's event list, which is also how an out-of-process unit
    /// receives it. The bytes are parsed here, and the gain matrix is rebuilt once
    /// if anything arrived.
    private static func applyEvents(_ events: UnsafePointer<AURenderEvent>?, to state: inout State) {
        var changed = false
        var event = events
        while let current = event {
            if current.pointee.head.eventType == .MIDI {
                let midi = current.pointee.MIDI
                let bytes = withUnsafeBytes(of: midi.data) { Array($0.prefix(Int(midi.length))) }
                for message in state.parser.feed(bytes) {
                    state.decoder.apply(message)
                }
                changed = true
            }
            event = UnsafePointer(current.pointee.head.next)
        }
        if changed { rebuildMatrix(&state) }
    }

    /// The gain from input `i` to output `o`: the cube weights of the signal's
    /// position, times its volume.
    private static func rebuildMatrix(_ state: inout State) {
        let layout = CubeCornerLayout()
        var gains = Array(repeating: 0.0, count: layout.outputCount)
        for input in 0..<Self.channelCount {
            let signal = state.decoder.systems[0][input]
            layout.gains(at: signal.unitPosition, into: &gains)
            for output in 0..<Self.channelCount {
                state.matrix[input * Self.channelCount + output] = gains[output] * signal.unitVolume
            }
        }
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let shared = self.shared
        return { _, timestamp, frameCount, _, outputData, realtimeEvents, pullInput in
            guard let pullInput else { return kAudioUnitErr_NoConnection }
            let (matrix, master) = shared.state.withLock { state -> ([Double], Double) in
                Self.applyEvents(realtimeEvents, to: &state)
                return (state.matrix, state.master)
            }
            guard let buffer = shared.inputBuffer, let scratch = buffer.floatChannelData else { return kAudioUnitErr_Uninitialized }
            let frames = Int(frameCount)
            let outputs = UnsafeMutableAudioBufferListPointer(outputData)

            // Hosts pull the input into the output buffers, as the Apple samples do;
            // the samples are then copied to the scratch buffers before the mix.
            var flags = AudioUnitRenderActionFlags()
            let status = pullInput(&flags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            for input in 0..<min(Self.channelCount, outputs.count) {
                guard let pulled = outputs[input].mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<frames { scratch[input][frame] = pulled[frame] }
            }

            for output in 0..<min(Self.channelCount, outputs.count) {
                guard let destination = outputs[output].mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<frames { destination[frame] = 0 }
                for input in 0..<Self.channelCount {
                    let gain = Float(matrix[input * Self.channelCount + output] * master)
                    guard gain != 0 else { continue }
                    for frame in 0..<frames { destination[frame] += scratch[input][frame] * gain }
                }
            }
            return noErr
        }
    }
}

private func fourCharCode(_ text: String) -> FourCharCode {
    text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}
