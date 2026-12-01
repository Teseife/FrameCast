import Foundation

/// A coarse copy of a frame, kept to judge and compare frames. Arrival alone proves nothing: a
/// Stage Manager thumbnail or a frozen frame arrives too.
public struct FrameThumbnail: Equatable {
    public static let columns = 54
    public static let rows = 117

    public var luma: [UInt8]
    /// Share of the buffer the picture covers, from alpha, so a black screen still counts.
    public var fillWidth: Double
    public var fillHeight: Double

    /// Reads BGRA. Pure, so it can be checked with made-up pixels.
    public init(bgra base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        var luma = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        var minColumn = Self.columns, maxColumn = -1, minRow = Self.rows, maxRow = -1
        for row in 0..<Self.rows {
            let y = min(height - 1, (2 * row + 1) * height / (2 * Self.rows))
            for column in 0..<Self.columns {
                let x = min(width - 1, (2 * column + 1) * width / (2 * Self.columns))
                let pixel = base + y * bytesPerRow + x * 4
                let value = (29 * Int(pixel[0]) + 150 * Int(pixel[1]) + 77 * Int(pixel[2])) >> 8
                luma[row * Self.columns + column] = UInt8(value)
                if pixel[3] > 8 {
                    minColumn = min(minColumn, column)
                    maxColumn = max(maxColumn, column)
                    minRow = min(minRow, row)
                    maxRow = max(maxRow, row)
                }
            }
        }
        self.luma = luma
        fillWidth = maxColumn < 0 ? 0 : Double(maxColumn - minColumn + 1) / Double(Self.columns)
        fillHeight = maxRow < 0 ? 0 : Double(maxRow - minRow + 1) / Double(Self.rows)
    }

    /// Share of cells that differ by more than compression noise.
    public func changed(from other: FrameThumbnail, threshold: Int = 14) -> Double {
        guard luma.count == other.luma.count else { return 1 }
        let different = zip(luma, other.luma).filter { abs(Int($0) - Int($1)) > threshold }.count
        return Double(different) / Double(luma.count)
    }
}

/// Whether the captured iPhone Mirroring picture is worth recording, judged from its pixels and
/// its listed window size rather than from which app is in front.
public enum CaptureHealth: String {
    /// Full size. A still picture or a black but opaque one still counts.
    case live
    /// Shrunk, as Stage Manager does when it moves the window to its strip.
    case thumbnail
    /// Frames arrive with nothing in them.
    case blank

    /// `referenceFill` is the fill seen while the window was known to be full size.
    public static func judge(fillWidth: Double, fillHeight: Double,
                             referenceFill: (width: Double, height: Double),
                             listedShortSide: Double) -> CaptureHealth {
        if fillWidth == 0 || fillHeight == 0 { return .blank }
        if fillWidth < referenceFill.width * 0.9 || fillHeight < referenceFill.height * 0.9
            || listedShortSide < 250 {
            return .thumbnail
        }
        return .live
    }
}
