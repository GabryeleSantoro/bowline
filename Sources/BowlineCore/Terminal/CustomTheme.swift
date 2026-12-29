import Foundation

/// A theme made in Settings. Its bar is derived from its colours, so it stays readable whatever is picked.
public struct CustomTheme: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var background, foreground, cursor, selection: UInt32
    /// The bar's highlight, or the whole strip with the `solid` shape.
    public var accent: UInt32
    /// ANSI 0–15.
    public var ansi: [UInt32]
    public var shape: BarPalette.Shape

    public init(name: String, background: UInt32, foreground: UInt32, cursor: UInt32, selection: UInt32,
                accent: UInt32, ansi: [UInt32], shape: BarPalette.Shape) {
        self.name = name
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
        self.accent = accent
        self.ansi = ansi
        self.shape = shape
    }

    /// What settings and hosts store to pick this theme. Not the name: renaming must not lose the pick.
    public var key: String { "custom:\(id.uuidString)" }

    public var bar: BarPalette {
        BarPalette(shape, background: background, foreground: foreground, accent: accent, red: ansi[1])
    }

    /// `nil` when the data can't be read, so the caller doesn't save over it.
    public static func decode(_ data: Data) -> [CustomTheme]? {
        guard let list = try? JSONDecoder().decode([CustomTheme].self, from: data),
              list.allSatisfy({ $0.ansi.count == 16 }) else { return nil }
        return list
    }
}
