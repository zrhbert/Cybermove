// cybermove-au-host: a host for the installed Cybermove Panner. It loads the
// audio unit the way a music app does (AVAudioUnit in an AVAudioEngine, rendered
// offline), sends it MIDI, and checks what comes out. The panner must be installed
// first: build with scripts/make-app.sh and run the app once.
//
//   swift run cybermove-au-host
//
// Exit status 0 when every check passes.

import AudioToolbox
import AVFoundation

func fourCharCode(_ text: String) -> FourCharCode {
    text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}

nonisolated(unsafe) var failures = 0

func check(_ passed: Bool, _ message: String) {
    print("\(passed ? "PASS" : "FAIL"): \(message)")
    if !passed { failures += 1 }
}

// A Note On on Realtimer's channel 15 for `signal` (0 to 31) and `axis` (0 X, 1 Y, 2 Z, 3 volume).
func noteOn(signal: Int, axis: Int, value: UInt8) -> [UInt8] {
    [0x9E, UInt8(signal * 4 + axis), value]
}

/// Sets signal 0's position and volume. Wire values: 64 is the origin, 127 is +63, 1 is -63.
func setSignal0(_ send: AUScheduleMIDIEventBlock, x: UInt8, y: UInt8, z: UInt8, volume: UInt8) {
    for bytes in [
        noteOn(signal: 0, axis: 0, value: x),
        noteOn(signal: 0, axis: 1, value: y),
        noteOn(signal: 0, axis: 2, value: z),
        noteOn(signal: 0, axis: 3, value: volume),
    ] {
        bytes.withUnsafeBufferPointer { send(0, 0, bytes.count, $0.baseAddress!) }
    }
}

let channelLayout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8)!
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                           interleaved: false, channelLayout: channelLayout)
let description = AudioComponentDescription(
    componentType: kAudioUnitType_MusicEffect,
    componentSubType: fourCharCode("cmvm"),
    componentManufacturer: fourCharCode("CMov"),
    componentFlags: 0,
    componentFlagsMask: 0
)

let unit = try await AVAudioUnit.instantiate(with: description, options: [])
let engine = AVAudioEngine()
try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)

// Input 1 carries a constant 1.0; the other seven inputs are silent. A looping player supplies it.
let player = AVAudioPlayerNode()
let loop = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
loop.frameLength = 512
for frame in 0..<512 { loop.floatChannelData![0][frame] = 1 }
for channel in 1..<8 { for frame in 0..<512 { loop.floatChannelData![channel][frame] = 0 } }
engine.attach(player)
engine.attach(unit)
engine.connect(player, to: unit, format: format)
engine.connect(unit, to: engine.outputNode, format: format)
try engine.start()
player.scheduleBuffer(loop, at: nil, options: .loops)
player.play()
defer { engine.stop() }

guard let send = unit.auAudioUnit.scheduleMIDIEventBlock else {
    print("FAIL: the panner has no MIDI input")
    exit(1)
}
let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!

/// Renders one block and returns the first sample of each of the eight outputs.
@MainActor func renderFirstSamples() throws -> [Float] {
    let status = try engine.renderOffline(512, to: output)
    precondition(status == .success, "render failed: \(status)")
    let outputs = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
    return (0..<outputs.count).map { outputs[$0].mData!.assumingMemoryBound(to: Float.self)[0] }
}

// 1. At the origin, at full volume, input 1 reaches all eight outputs equally.
setSignal0(send, x: 64, y: 64, z: 64, volume: 127)
let origin = try renderFirstSamples()
let equal = Float(1.0 / 8).squareRoot()
check(origin.allSatisfy { abs($0 - equal) < 1e-5 },
      "origin: every output is \(equal) (got \(origin.map { String(format: "%.4f", $0) }.joined(separator: " ")))")

// 2. Along +x, 32/63 from the origin, the loudness is 1 - 32/63 and the total
//    output power is its square (the panning itself keeps constant power).
setSignal0(send, x: 96, y: 64, z: 64, volume: 127)
let loudness = 1 - 32.0 / 63
let alongX = try renderFirstSamples()
let alongXPower = alongX.reduce(0) { $0 + Double($1 * $1) }
check(abs(alongXPower - loudness * loudness) < 1e-4,
      "along +x: total power \(String(format: "%.4f", alongXPower)) is loudness squared \(String(format: "%.4f", loudness * loudness))")

// 3. At a corner (distance √3), the input is silent.
setSignal0(send, x: 1, y: 127, z: 1, volume: 127)
let corner = try renderFirstSamples()
check(corner.allSatisfy { $0 == 0 }, "corner: every output is silent")

// 4. Back at the origin, the Volume parameter scales the whole output.
setSignal0(send, x: 64, y: 64, z: 64, volume: 127)
unit.auAudioUnit.parameterTree?.parameter(withAddress: 0)?.setValue(0.5, originator: nil)
let halved = try renderFirstSamples()
check(halved.allSatisfy { abs($0 - equal * 0.5) < 1e-5 }, "Volume 0.5: every output is half")

// 5. With the signal's volume at zero, the input is silent at the origin.
setSignal0(send, x: 64, y: 64, z: 64, volume: 0)
unit.auAudioUnit.parameterTree?.parameter(withAddress: 0)?.setValue(1, originator: nil)
let muted = try renderFirstSamples()
check(muted.allSatisfy { $0 == 0 }, "signal volume 0: silent")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
