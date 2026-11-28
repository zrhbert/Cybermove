import SwiftUI

/// The color of a signal, the same in the 3D view and in the table. Eight
/// hues repeat every eight signals, in every graphics mode and for both
/// systems, so a signal keeps its color when the mode changes.
public enum SignalColor {
    /// `signal` is the index within its system, 0 to 31.
    public static func color(for signal: Int) -> Color {
        Color(hue: Double(signal % 8) / 8, saturation: 0.75, brightness: 0.85)
    }
}
