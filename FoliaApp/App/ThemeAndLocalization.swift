import AppKit
import FoliaCore
import SwiftUI

public extension Notification.Name {
    static let foliaSaveActiveDocument = Notification.Name("com.folia.editor.saveActiveDocument")
}

// MARK: - Live PDF Viewer Annotation Sync Registry

@MainActor
public final class LivePDFRegistry {
    public static let shared = LivePDFRegistry()
    private var handlers: [UUID: (documentID: String, remove: (AnnotationItem) -> Void)] = [:]

    public func register(documentID: String, onRemove: @escaping (AnnotationItem) -> Void) -> UUID {
        let token = UUID()
        handlers[token] = (documentID, onRemove)
        return token
    }

    public func unregister(_ token: UUID) {
        handlers.removeValue(forKey: token)
    }

    @discardableResult
    public func removeAnnotation(_ item: AnnotationItem) -> Bool {
        var handled = false
        for entry in handlers.values where entry.documentID == item.documentID {
            entry.remove(item)
            handled = true
        }
        return handled
    }
}

// MARK: - Apple Design Motion System (Critically Damped Defaults + Momentum Springs + Reduced Motion)

public enum FoliaMotion {
    public static func snappy(reduceMotion: Bool = false) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.25, dampingFraction: 1.0)
    }

    public static func fluid(reduceMotion: Bool = false) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.35, dampingFraction: 1.0)
    }

    public static func momentum(reduceMotion: Bool = false) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.30, dampingFraction: 0.78)
    }

    public static let press = Animation.easeOut(duration: 0.10)
}

// MARK: - Apple Design Optical Typography Tokens

public enum FoliaType {
    public static let displayTitle = Font.system(size: 17, weight: .semibold)
    public static let sectionHeading = Font.system(size: 14.5, weight: .semibold)
    public static let cardTitle = Font.system(size: 14, weight: .semibold)
    public static let sidebarItem = Font.system(size: 13.5, weight: .medium)
    public static let body = Font.system(size: 13, weight: .regular)
    public static let control = Font.system(size: 12.5, weight: .medium)
    public static let meta = Font.system(size: 12, weight: .regular)
    public static let microHeader = Font.system(size: 11, weight: .semibold)
    public static let badge = Font.system(size: 10, weight: .semibold, design: .rounded)
}

// MARK: - Universal Hover + Instant Pointer-Down Interaction Kit (Requirement #1 & Apple Design §1)

/// Universal tactile button with smooth hover tint/scale + instant pointer-down press feedback.
public struct FoliaTactileButtonStyle: ButtonStyle {
    public var pressedScale: CGFloat
    public var hoverFill: Bool
    public var cornerRadius: CGFloat

    public init(pressedScale: CGFloat = 0.96, hoverFill: Bool = false, cornerRadius: CGFloat = 8) {
        self.pressedScale = pressedScale
        self.hoverFill = hoverFill
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        FoliaTactileButtonBody(
            configuration: configuration,
            pressedScale: pressedScale,
            hoverFill: hoverFill,
            cornerRadius: cornerRadius
        )
    }
}

private struct FoliaTactileButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let pressedScale: CGFloat
    let hoverFill: Bool
    let cornerRadius: CGFloat
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .background(
                hoverFill
                    ? RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            configuration.isPressed
                                ? Color.primary.opacity(0.13)
                                : (isHovered ? Color.primary.opacity(0.075) : Color.clear)
                        )
                    : nil
            )
            .brightness(isHovered && !configuration.isPressed ? 0.025 : 0)
            .scaleEffect(configuration.isPressed ? pressedScale : (isHovered && !hoverFill ? 1.015 : 1.0))
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(FoliaMotion.press, value: configuration.isPressed)
            .animation(FoliaMotion.snappy(), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

/// Interactive icon button style (toolbar buttons, reader tools, close x, +, toggles) with hover pill & click pop.
public struct FoliaHoverIconButtonStyle: ButtonStyle {
    public var isActive: Bool
    public var accentColor: Color
    public var size: CGFloat
    public var cornerRadius: CGFloat

    public init(
        isActive: Bool = false,
        accentColor: Color = .accentColor,
        size: CGFloat = 28,
        cornerRadius: CGFloat = 7
    ) {
        self.isActive = isActive
        self.accentColor = accentColor
        self.size = size
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        FoliaHoverIconButtonBody(
            configuration: configuration,
            isActive: isActive,
            accentColor: accentColor,
            size: size,
            cornerRadius: cornerRadius
        )
    }
}

private struct FoliaHoverIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let accentColor: Color
    let size: CGFloat
    let cornerRadius: CGFloat
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .frame(minWidth: size, minHeight: size)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? accentColor.opacity(0.45)
                            : (isHovered ? Color.primary.opacity(0.10) : Color.clear),
                        lineWidth: 0.75
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.90 : (isHovered ? 1.05 : 1.0))
            .animation(FoliaMotion.press, value: configuration.isPressed)
            .animation(FoliaMotion.snappy(), value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if configuration.isPressed {
            return isActive ? accentColor.opacity(0.28) : Color.primary.opacity(0.14)
        }
        if isActive {
            return accentColor.opacity(isHovered ? 0.24 : 0.16)
        }
        return isHovered ? Color.primary.opacity(0.085) : Color.clear
    }
}

/// Interactive full-width row button style (outlines, popovers, annotations, links, menus) with smooth hover wash & click press.
public struct FoliaHoverRowButtonStyle: ButtonStyle {
    public var cornerRadius: CGFloat
    public var accentColor: Color
    public var isSelected: Bool

    public init(cornerRadius: CGFloat = 8, accentColor: Color = .accentColor, isSelected: Bool = false) {
        self.cornerRadius = cornerRadius
        self.accentColor = accentColor
        self.isSelected = isSelected
    }

    public func makeBody(configuration: Configuration) -> some View {
        FoliaHoverRowButtonBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            accentColor: accentColor,
            isSelected: isSelected
        )
    }
}

private struct FoliaHoverRowButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    let accentColor: Color
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(rowBackground)
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(FoliaMotion.press, value: configuration.isPressed)
            .animation(FoliaMotion.snappy(), value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if configuration.isPressed {
            return isSelected ? accentColor.opacity(0.26) : Color.primary.opacity(0.12)
        }
        if isSelected {
            return accentColor.opacity(isHovered ? 0.20 : 0.14)
        }
        return isHovered ? Color.primary.opacity(0.075) : Color.clear
    }
}

/// Hover + click feedback pill button for actions like Save, Fetch, Citations, Backup, etc.
public struct FoliaHoverPillButtonStyle: ButtonStyle {
    public var accentColor: Color
    public var prominent: Bool
    public var destructive: Bool

    public init(accentColor: Color = .accentColor, prominent: Bool = false, destructive: Bool = false) {
        self.accentColor = accentColor
        self.prominent = prominent
        self.destructive = destructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        FoliaHoverPillButtonBody(
            configuration: configuration,
            accentColor: accentColor,
            prominent: prominent,
            destructive: destructive
        )
    }
}

private struct FoliaHoverPillButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let accentColor: Color
    let prominent: Bool
    let destructive: Bool
    @State private var isHovered = false

    var body: some View {
        let tint: Color = destructive ? Color(hex: "#E0443E") : accentColor

        configuration.label
            .foregroundStyle(
                prominent
                    ? Color.white
                    : (destructive ? tint : Color.primary)
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(fillColor(tint: tint))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(
                        prominent
                            ? Color.white.opacity(isHovered ? 0.28 : 0.14)
                            : (isHovered ? tint.opacity(0.45) : Color.primary.opacity(0.12)),
                        lineWidth: 0.75
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.95 : (isHovered ? 1.02 : 1.0))
            .animation(FoliaMotion.press, value: configuration.isPressed)
            .animation(FoliaMotion.snappy(), value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .onHover { isHovered = $0 }
    }

    private func fillColor(tint: Color) -> Color {
        if prominent {
            if configuration.isPressed { return tint.opacity(0.78) }
            return isHovered ? tint.opacity(0.92) : tint
        }
        if configuration.isPressed {
            return tint.opacity(0.18)
        }
        return isHovered ? tint.opacity(0.11) : Color.primary.opacity(0.05)
    }
}

/// Subtle zero-drift card press feedback preserving drag-and-drop reliability.
public struct FoliaCardPressButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.988 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(FoliaMotion.press, value: configuration.isPressed)
    }
}

/// Reusable hover-wash modifier for List rows and tappable containers.
/// Never attaches a zero-distance DragGesture (which swallows NSOutlineView/NSTableView mouseDown on macOS).
public struct FoliaHoverHighlightModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color
    @State private var isHovered = false

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovered ? tint.opacity(0.09) : Color.clear)
            )
            .animation(FoliaMotion.snappy(), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

public extension View {
    func foliaInteractiveRow(cornerRadius: CGFloat = 7, tint: Color = .primary) -> some View {
        modifier(FoliaHoverHighlightModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

// MARK: - macOS-Style 13-Color Spectrum Dot Picker (No Text Names, Multicolor First, Full-Width Even Distribution)

public struct FoliaColorSpectrumPicker: View {
    @Binding public var selection: AppThemeMode
    public var dotSize: CGFloat
    public var spacing: CGFloat
    public var fillWidth: Bool

    public init(
        selection: Binding<AppThemeMode>,
        dotSize: CGFloat = 20,
        spacing: CGFloat = 8,
        fillWidth: Bool = true
    ) {
        self._selection = selection
        self.dotSize = dotSize
        self.spacing = spacing
        self.fillWidth = fillWidth
    }

    public var body: some View {
        let modes = AppThemeMode.allCases
        HStack(spacing: fillWidth ? 0 : spacing) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { index, mode in
                FoliaColorDotButton(
                    mode: mode,
                    isSelected: selection == mode,
                    dotSize: dotSize
                ) {
                    selection = mode
                }
                if fillWidth && index < modes.count - 1 {
                    Spacer(minLength: 2)
                }
            }
        }
        .frame(maxWidth: fillWidth ? .infinity : nil)
    }
}

public struct FoliaColorDotButton: View {
    public let mode: AppThemeMode
    public let isSelected: Bool
    public let dotSize: CGFloat
    public let action: () -> Void

    @State private var isHovered = false

    public init(mode: AppThemeMode, isSelected: Bool, dotSize: CGFloat = 20, action: @escaping () -> Void) {
        self.mode = mode
        self.isSelected = isSelected
        self.dotSize = dotSize
        self.action = action
    }

    private var ringColor: Color {
        mode == .multicolor ? Color(hex: "#007AFF") : Color(hex: mode.dotHex)
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                // macOS System Settings outer focus/selection halo ring
                Circle()
                    .strokeBorder(
                        isSelected
                            ? ringColor
                            : (isHovered ? ringColor.opacity(0.45) : Color.clear),
                        lineWidth: isSelected ? 2.2 : 1.5
                    )
                    .frame(width: dotSize + 7, height: dotSize + 7)

                // Jewel color circle (Conic rainbow spectrum for .multicolor, pure spectral hue for others)
                Group {
                    if mode == .multicolor {
                        Circle()
                            .fill(
                                AngularGradient(
                                    colors: [
                                        Color(hex: "#FF3B30"),
                                        Color(hex: "#FF9500"),
                                        Color(hex: "#FFCC00"),
                                        Color(hex: "#34C759"),
                                        Color(hex: "#00C7BE"),
                                        Color(hex: "#007AFF"),
                                        Color(hex: "#5856D6"),
                                        Color(hex: "#AF52DE"),
                                        Color(hex: "#FF2D55"),
                                        Color(hex: "#FF3B30"),
                                    ],
                                    center: .center
                                )
                            )
                    } else {
                        Circle()
                            .fill(Color(hex: mode.dotHex))
                    }
                }
                .frame(width: dotSize, height: dotSize)
                .overlay(
                    // Subtle optical spherical catchlight + rim depth
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.clear, Color.black.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.black.opacity(0.16), lineWidth: 0.6)
                )
                .shadow(
                    color: isHovered ? ringColor.opacity(0.42) : Color.black.opacity(0.12),
                    radius: isHovered ? 5 : 1.5,
                    y: isHovered ? 1.5 : 0.5
                )
            }
            .frame(width: dotSize + 8, height: dotSize + 8)
            .contentShape(Circle())
        }
        .buttonStyle(ColorDotPressStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
    }
}

private struct ColorDotPressStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : (isHovered ? 1.13 : 1.0))
            .animation(FoliaMotion.press, value: configuration.isPressed)
            .animation(FoliaMotion.momentum(), value: isHovered)
    }
}

// MARK: - 10-Spectrum Adaptive Light & Dark Theme Palette

public struct FoliaThemePalette: Sendable, Equatable {
    public let mode: AppThemeMode
    public let preferredColorScheme: ColorScheme?
    public let usesCustomCanvas: Bool
    public let isEInkMonochrome: Bool

    // Light tonal architecture
    public let lightCanvasHex: String
    public let lightSurfaceHex: String
    public let lightSecondarySurfaceHex: String
    public let lightSidebarHex: String
    public let lightListWellHex: String
    public let lightCardHex: String
    public let lightCardHoverHex: String
    public let lightPdfBackdropHex: String
    public let lightTextHex: String
    public let lightSecondaryTextHex: String

    // Dark tonal architecture
    public let darkCanvasHex: String
    public let darkSurfaceHex: String
    public let darkSecondarySurfaceHex: String
    public let darkSidebarHex: String
    public let darkListWellHex: String
    public let darkCardHex: String
    public let darkCardHoverHex: String
    public let darkPdfBackdropHex: String
    public let darkTextHex: String
    public let darkSecondaryTextHex: String

    // Dual complementary accents
    public let accentHex: String
    public let secondaryAccentHex: String

    // Legacy compatibility accessors (Light defaults)
    public var canvasHex: String { lightCanvasHex }
    public var surfaceHex: String { lightSurfaceHex }
    public var secondarySurfaceHex: String { lightSecondarySurfaceHex }
    public var sidebarHex: String { lightSidebarHex }
    public var listWellHex: String { lightListWellHex }
    public var cardSurfaceHex: String { lightCardHex }
    public var cardHoverHex: String { lightCardHoverHex }
    public var textHex: String { lightTextHex }
    public var secondaryTextHex: String { lightSecondaryTextHex }
    public var pdfBackdropHex: String { lightPdfBackdropHex }

    public var canvasColor: Color { Color(hex: lightCanvasHex) }
    public var surfaceColor: Color { Color(hex: lightSurfaceHex) }
    public var secondarySurfaceColor: Color { Color(hex: lightSecondarySurfaceHex) }
    public var primaryTextColor: Color { Color(hex: lightTextHex) }
    public var secondaryTextColor: Color { Color(hex: lightSecondaryTextHex) }
    public var accentColor: Color { Color(hex: accentHex) }
    public var secondaryAccentColor: Color { Color(hex: secondaryAccentHex) }

    public func resolvedCanvasColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkCanvasHex : lightCanvasHex)
    }

    public func resolvedSurfaceColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkSurfaceHex : lightSurfaceHex)
    }

    public func resolvedListWellColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkListWellHex : lightListWellHex)
    }

    public func resolvedCardColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkCardHex : lightCardHex)
    }

    public func resolvedCardHoverColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkCardHoverHex : lightCardHoverHex)
    }

    public func resolvedBarTintColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkSidebarHex : lightSidebarHex).opacity(isDark ? 0.78 : 0.76)
    }

    public func resolvedSidebarColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkSidebarHex : lightSidebarHex)
    }

    public func resolvedReaderSubbarColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkCanvasHex : lightCanvasHex)
    }

    public func resolvedUnifiedChromeNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkSidebarHex : lightSidebarHex)
    }

    public func resolvedInsetPanelColor(isDark: Bool) -> Color {
        Color(hex: isDark ? darkCardHex : lightCardHex).opacity(isDark ? 0.88 : 0.94)
    }

    public var editorPaperNSColor: NSColor {
        usesCustomCanvas ? Self.nsColor(hex: lightCanvasHex) : .textBackgroundColor
    }

    public func resolvedEditorPaperNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkCanvasHex : lightCanvasHex)
    }

    public func resolvedEditorTextNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkTextHex : lightTextHex)
    }

    public func resolvedEditorSecondaryNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkSecondaryTextHex : lightSecondaryTextHex)
    }

    public func resolvedEditorCodeBlockNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkSurfaceHex : lightSurfaceHex)
    }

    public func resolvedEditorInlineCodeNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkSecondarySurfaceHex : lightSecondarySurfaceHex)
    }

    public var editorTextNSColor: NSColor {
        usesCustomCanvas ? Self.nsColor(hex: lightTextHex) : .labelColor
    }

    public var editorSecondaryNSColor: NSColor {
        usesCustomCanvas ? Self.nsColor(hex: lightSecondaryTextHex) : .secondaryLabelColor
    }

    public var rulerBackgroundNSColor: NSColor {
        usesCustomCanvas ? Self.nsColor(hex: lightSurfaceHex) : NSColor.controlBackgroundColor.withAlphaComponent(0.6)
    }

    public func resolvedRulerBackgroundNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkSurfaceHex : lightSurfaceHex)
    }

    public var pdfBackdropNSColor: NSColor {
        usesCustomCanvas ? Self.nsColor(hex: lightPdfBackdropHex) : .windowBackgroundColor
    }

    public func resolvedPDFBackdropNSColor(isDark: Bool) -> NSColor {
        Self.nsColor(hex: isDark ? darkPdfBackdropHex : lightPdfBackdropHex)
    }

    public func settingsHeaderNSColor(systemIsDark: Bool) -> NSColor {
        Self.nsColor(hex: systemIsDark ? darkSidebarHex : lightSidebarHex)
    }

    public func resolvedColorScheme(systemIsDark: Bool) -> ColorScheme {
        preferredColorScheme ?? (systemIsDark ? .dark : .light)
    }

    public func resolvedAppearanceName(systemIsDark: Bool) -> NSAppearance.Name {
        switch preferredColorScheme {
        case .dark: return .darkAqua
        case .light: return .aqua
        case nil: return systemIsDark ? .darkAqua : .aqua
        @unknown default: return systemIsDark ? .darkAqua : .aqua
        }
    }

    public func resolvedNSAppearance(systemIsDark: Bool) -> NSAppearance? {
        NSAppearance(named: resolvedAppearanceName(systemIsDark: systemIsDark))
    }

    public static func palette(for mode: AppThemeMode) -> FoliaThemePalette {
        switch mode {
        case .multicolor:
            return FoliaThemePalette(
                mode: .multicolor,
                preferredColorScheme: nil,
                usesCustomCanvas: false,
                isEInkMonochrome: false,
                lightCanvasHex: "#FFFFFF",
                lightSurfaceHex: "#F4F5F8",
                lightSecondarySurfaceHex: "#E8EAEF",
                lightSidebarHex: "#F2F3F7",
                lightListWellHex: "#ECEEF3",
                lightCardHex: "#FFFFFF",
                lightCardHoverHex: "#FAFBFD",
                lightPdfBackdropHex: "#EAECEF",
                lightTextHex: "#1D1D1F",
                lightSecondaryTextHex: "#686B74",
                darkCanvasHex: "#15171D",
                darkSurfaceHex: "#1B1E26",
                darkSecondarySurfaceHex: "#262A35",
                darkSidebarHex: "#171920",
                darkListWellHex: "#111318",
                darkCardHex: "#20232D",
                darkCardHoverHex: "#282C38",
                darkPdfBackdropHex: "#0E1015",
                darkTextHex: "#EEF0F6",
                darkSecondaryTextHex: "#969BA9",
                accentHex: "#007AFF",
                secondaryAccentHex: "#E0463A"
            )
        case .crimson:
            return FoliaThemePalette(
                mode: .crimson,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#FCF9F6",
                lightSurfaceHex: "#F4EEE9",
                lightSecondarySurfaceHex: "#EAE1DA",
                lightSidebarHex: "#F3EEEA",
                lightListWellHex: "#ECE5DF",
                lightCardHex: "#FFFDFB",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E9E2DC",
                lightTextHex: "#241D1C",
                lightSecondaryTextHex: "#6F5F5D",
                darkCanvasHex: "#191516",
                darkSurfaceHex: "#211B1D",
                darkSecondarySurfaceHex: "#2D2427",
                darkSidebarHex: "#1C1718",
                darkListWellHex: "#141011",
                darkCardHex: "#262022",
                darkCardHoverHex: "#30282B",
                darkPdfBackdropHex: "#110E0F",
                darkTextHex: "#F3ECEB",
                darkSecondaryTextHex: "#AE9D9C",
                accentHex: "#D93B36",
                secondaryAccentHex: "#C97E36"
            )
        case .coral:
            return FoliaThemePalette(
                mode: .coral,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#FDF8FA",
                lightSurfaceHex: "#F5EDF1",
                lightSecondarySurfaceHex: "#ECE0E6",
                lightSidebarHex: "#F4EDF0",
                lightListWellHex: "#EEE4E9",
                lightCardHex: "#FFFDFF",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#EAE0E5",
                lightTextHex: "#261C20",
                lightSecondaryTextHex: "#735F67",
                darkCanvasHex: "#191518",
                darkSurfaceHex: "#221C20",
                darkSecondarySurfaceHex: "#2E252B",
                darkSidebarHex: "#1C171A",
                darkListWellHex: "#141013",
                darkCardHex: "#272025",
                darkCardHoverHex: "#32292F",
                darkPdfBackdropHex: "#110E10",
                darkTextHex: "#F4EDF1",
                darkSecondaryTextHex: "#B19DA6",
                accentHex: "#DF5484",
                secondaryAccentHex: "#E39268"
            )
        case .amber:
            return FoliaThemePalette(
                mode: .amber,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#FAF3E6",
                lightSurfaceHex: "#F2E7D5",
                lightSecondarySurfaceHex: "#E7D7BE",
                lightSidebarHex: "#F2EAE0",
                lightListWellHex: "#EBE1D3",
                lightCardHex: "#FFFDF8",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E8DCCB",
                lightTextHex: "#2D2114",
                lightSecondaryTextHex: "#745A3E",
                darkCanvasHex: "#191613",
                darkSurfaceHex: "#221D18",
                darkSecondarySurfaceHex: "#2E2720",
                darkSidebarHex: "#1C1814",
                darkListWellHex: "#13110E",
                darkCardHex: "#27221C",
                darkCardHoverHex: "#312B23",
                darkPdfBackdropHex: "#100E0B",
                darkTextHex: "#F2EAE0",
                darkSecondaryTextHex: "#B09F8C",
                accentHex: "#E67A1E",
                secondaryAccentHex: "#4F8A5B"
            )
        case .ochre:
            return FoliaThemePalette(
                mode: .ochre,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#FBF7EC",
                lightSurfaceHex: "#F3ECDC",
                lightSecondarySurfaceHex: "#E8DEC8",
                lightSidebarHex: "#F1ECE1",
                lightListWellHex: "#EAE3D4",
                lightCardHex: "#FFFDF7",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E7DFCE",
                lightTextHex: "#262117",
                lightSecondaryTextHex: "#6E634C",
                darkCanvasHex: "#181713",
                darkSurfaceHex: "#211F19",
                darkSecondarySurfaceHex: "#2D2A21",
                darkSidebarHex: "#1B1A15",
                darkListWellHex: "#13120E",
                darkCardHex: "#26241D",
                darkCardHoverHex: "#302D24",
                darkPdfBackdropHex: "#100F0C",
                darkTextHex: "#F2EFE4",
                darkSecondaryTextHex: "#ACA592",
                accentHex: "#C99616",
                secondaryAccentHex: "#3F698C"
            )
        case .olive:
            return FoliaThemePalette(
                mode: .olive,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F7F9F1",
                lightSurfaceHex: "#EFF2E7",
                lightSecondarySurfaceHex: "#E3E8D8",
                lightSidebarHex: "#F0F2EA",
                lightListWellHex: "#E8ECE0",
                lightCardHex: "#FEFFFC",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E4E8DC",
                lightTextHex: "#1E2518",
                lightSecondaryTextHex: "#5D6952",
                darkCanvasHex: "#151813",
                darkSurfaceHex: "#1D211A",
                darkSecondarySurfaceHex: "#282E23",
                darkSidebarHex: "#171B15",
                darkListWellHex: "#11140F",
                darkCardHex: "#22271F",
                darkCardHoverHex: "#2B3227",
                darkPdfBackdropHex: "#0E100C",
                darkTextHex: "#EEF2E9",
                darkSecondaryTextHex: "#9EA994",
                accentHex: "#779F32",
                secondaryAccentHex: "#C89D38"
            )
        case .celadon:
            return FoliaThemePalette(
                mode: .celadon,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F3F8F5",
                lightSurfaceHex: "#EBF2EE",
                lightSecondarySurfaceHex: "#DEE9E3",
                lightSidebarHex: "#EDF1EE",
                lightListWellHex: "#E5EDE8",
                lightCardHex: "#FCFFFD",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E1EAE4",
                lightTextHex: "#18261F",
                lightSecondaryTextHex: "#54695E",
                darkCanvasHex: "#131916",
                darkSurfaceHex: "#1A221E",
                darkSecondarySurfaceHex: "#242F29",
                darkSidebarHex: "#161C19",
                darkListWellHex: "#0F1411",
                darkCardHex: "#1F2823",
                darkCardHoverHex: "#27332D",
                darkPdfBackdropHex: "#0D110F",
                darkTextHex: "#EAF2EE",
                darkSecondaryTextHex: "#95A99E",
                accentHex: "#259656",
                secondaryAccentHex: "#B8883C"
            )
        case .teal:
            return FoliaThemePalette(
                mode: .teal,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F2F8F9",
                lightSurfaceHex: "#E9F1F3",
                lightSecondarySurfaceHex: "#DCE8EA",
                lightSidebarHex: "#ECF1F2",
                lightListWellHex: "#E4ECEE",
                lightCardHex: "#FCFEFF",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E0E9EC",
                lightTextHex: "#162427",
                lightSecondaryTextHex: "#52686D",
                darkCanvasHex: "#12181B",
                darkSurfaceHex: "#182125",
                darkSecondarySurfaceHex: "#222E33",
                darkSidebarHex: "#151C1F",
                darkListWellHex: "#0E1315",
                darkCardHex: "#1D272C",
                darkCardHoverHex: "#253238",
                darkPdfBackdropHex: "#0C1012",
                darkTextHex: "#EAF2F4",
                darkSecondaryTextHex: "#93A9AF",
                accentHex: "#0E9AA5",
                secondaryAccentHex: "#3C78C8"
            )
        case .sky:
            return FoliaThemePalette(
                mode: .sky,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F5FAFE",
                lightSurfaceHex: "#ECF4FA",
                lightSecondarySurfaceHex: "#DFECF5",
                lightSidebarHex: "#EEF4F8",
                lightListWellHex: "#E6EFF6",
                lightCardHex: "#FDFEFF",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E2ECF4",
                lightTextHex: "#16232E",
                lightSecondaryTextHex: "#52687A",
                darkCanvasHex: "#121820",
                darkSurfaceHex: "#18212C",
                darkSecondarySurfaceHex: "#222E3D",
                darkSidebarHex: "#151C25",
                darkListWellHex: "#0E131A",
                darkCardHex: "#1D2734",
                darkCardHoverHex: "#253242",
                darkPdfBackdropHex: "#0C1016",
                darkTextHex: "#ECF3F9",
                darkSecondaryTextHex: "#94A9BD",
                accentHex: "#209CEE",
                secondaryAccentHex: "#46B8A6"
            )
        case .cobalt:
            return FoliaThemePalette(
                mode: .cobalt,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F8FAFD",
                lightSurfaceHex: "#EFF3F9",
                lightSecondarySurfaceHex: "#E3EAF4",
                lightSidebarHex: "#EEF1F6",
                lightListWellHex: "#E7ECF3",
                lightCardHex: "#FFFFFF",
                lightCardHoverHex: "#FAFDFE",
                lightPdfBackdropHex: "#E3E8F0",
                lightTextHex: "#171E29",
                lightSecondaryTextHex: "#5B6575",
                darkCanvasHex: "#131721",
                darkSurfaceHex: "#191F2C",
                darkSecondarySurfaceHex: "#232B3C",
                darkSidebarHex: "#151A25",
                darkListWellHex: "#0F121B",
                darkCardHex: "#1E2535",
                darkCardHoverHex: "#262F43",
                darkPdfBackdropHex: "#0C0F16",
                darkTextHex: "#EDF1F8",
                darkSecondaryTextHex: "#95A0B6",
                accentHex: "#1C74E8",
                secondaryAccentHex: "#17A598"
            )
        case .indigo:
            return FoliaThemePalette(
                mode: .indigo,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#F8F8FD",
                lightSurfaceHex: "#F0F0F9",
                lightSecondarySurfaceHex: "#E4E4F4",
                lightSidebarHex: "#EFEFF6",
                lightListWellHex: "#E8E8F3",
                lightCardHex: "#FFFFFF",
                lightCardHoverHex: "#FBFBFF",
                lightPdfBackdropHex: "#E4E4F0",
                lightTextHex: "#1A1A2B",
                lightSecondaryTextHex: "#5F607A",
                darkCanvasHex: "#151622",
                darkSurfaceHex: "#1C1D2D",
                darkSecondarySurfaceHex: "#27283D",
                darkSidebarHex: "#171826",
                darkListWellHex: "#10111C",
                darkCardHex: "#222336",
                darkCardHoverHex: "#2B2C44",
                darkPdfBackdropHex: "#0D0E17",
                darkTextHex: "#EFEFF8",
                darkSecondaryTextHex: "#9B9DB8",
                accentHex: "#5856D6",
                secondaryAccentHex: "#38C89E"
            )
        case .violet:
            return FoliaThemePalette(
                mode: .violet,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: false,
                lightCanvasHex: "#FAF7FC",
                lightSurfaceHex: "#F3EEF7",
                lightSecondarySurfaceHex: "#E8E0F0",
                lightSidebarHex: "#F2EEF5",
                lightListWellHex: "#EBE5F0",
                lightCardHex: "#FFFDFF",
                lightCardHoverHex: "#FFFFFF",
                lightPdfBackdropHex: "#E7E0EC",
                lightTextHex: "#231B28",
                lightSecondaryTextHex: "#6D5E76",
                darkCanvasHex: "#18151E",
                darkSurfaceHex: "#201C28",
                darkSecondarySurfaceHex: "#2C2636",
                darkSidebarHex: "#1B1722",
                darkListWellHex: "#131018",
                darkCardHex: "#262130",
                darkCardHoverHex: "#302A3C",
                darkPdfBackdropHex: "#100D14",
                darkTextHex: "#F2EEF6",
                darkSecondaryTextHex: "#A89BB3",
                accentHex: "#A44CD6",
                secondaryAccentHex: "#E06896"
            )
        case .ink:
            return FoliaThemePalette(
                mode: .ink,
                preferredColorScheme: nil,
                usesCustomCanvas: true,
                isEInkMonochrome: true,
                lightCanvasHex: "#F5F4F0",
                lightSurfaceHex: "#ECEBE6",
                lightSecondarySurfaceHex: "#E1E0DB",
                lightSidebarHex: "#EEEDE9",
                lightListWellHex: "#E5E4DF",
                lightCardHex: "#FFFFFF",
                lightCardHoverHex: "#FAFAFA",
                lightPdfBackdropHex: "#DFDED9",
                lightTextHex: "#161615",
                lightSecondaryTextHex: "#585854",
                darkCanvasHex: "#161718",
                darkSurfaceHex: "#1E1F21",
                darkSecondarySurfaceHex: "#292B2E",
                darkSidebarHex: "#1A1B1D",
                darkListWellHex: "#121314",
                darkCardHex: "#232528",
                darkCardHoverHex: "#2C2E32",
                darkPdfBackdropHex: "#0F1011",
                darkTextHex: "#EFEFE9",
                darkSecondaryTextHex: "#9C9E9A",
                accentHex: "#5C6066",
                secondaryAccentHex: "#B84638"
            )
        }
    }

    private static func nsColor(hex: String) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return .textBackgroundColor
        }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

// MARK: - Artistic Theme Skin Backdrop (Applied ONLY to Non-Document-Preview Areas When Theme Switch is ON)

/// Renders the active color's curated fine-art skin (e.g., Chinese Ink-Wash Shan-Shui for Ink, Qinglv for Teal,
/// Cinnabar Plum for Crimson, etc.) with automatic hue-preserving Dark Mode inversion & contrast protection.
public struct FoliaThemeSkinBackdrop: View {
    public let palette: FoliaThemePalette
    public let isDark: Bool
    public let isEnabled: Bool
    /// Controls artwork prominence: `.full` for empty workspace / Bookshelf Gallery, `.chrome` for Sidebar / List / Inspector.
    public var prominence: Prominence

    public enum Prominence {
        case full
        case chrome
        case subtle
    }

    public init(
        palette: FoliaThemePalette,
        isDark: Bool,
        isEnabled: Bool,
        prominence: Prominence = .chrome
    ) {
        self.palette = palette
        self.isDark = isDark
        self.isEnabled = isEnabled
        self.prominence = prominence
    }

    private var imageOpacity: Double {
        switch prominence {
        case .full: return isDark ? 0.62 : 0.96
        case .chrome: return isDark ? 0.44 : 0.78
        case .subtle: return isDark ? 0.30 : 0.56
        }
    }

    public var body: some View {
        let fallbackBase = prominence == .full
            ? palette.resolvedCanvasColor(isDark: isDark)
            : palette.resolvedListWellColor(isDark: isDark)

        ZStack {
            fallbackBase

            if isEnabled {
                GeometryReader { geo in
                    Group {
                        if isDark {
                            if palette.isEInkMonochrome {
                                // Invert Xuan paper -> deep night obsidian with glowing silver-mist mountains!
                                Image(palette.mode.skinAssetName)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .colorInvert()
                                    .contrast(1.06)
                                    .opacity(imageOpacity)
                            } else {
                                // Invert luminance while rotating hue 180° back to preserve authentic pigment color in Dark Mode!
                                Image(palette.mode.skinAssetName)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .colorInvert()
                                    .hueRotation(.degrees(180))
                                    .saturation(1.12)
                                    .opacity(imageOpacity)
                            }
                        } else {
                            Image(palette.mode.skinAssetName)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .opacity(imageOpacity)
                        }
                    }
                    .clipped()
                }
                .allowsHitTesting(false)

                // Soft atmospheric veil keeping foreground typography WCAG-crisp
                if prominence == .chrome {
                    fallbackBase.opacity(isDark ? 0.38 : 0.24)
                        .allowsHitTesting(false)
                } else if prominence == .subtle {
                    fallbackBase.opacity(isDark ? 0.52 : 0.42)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - Window-Coordinate-Aligned Continuous Skin Backdrop (Zero Split Seams Across Columns)

private struct FoliaWindowFrameKey: EnvironmentKey {
    static let defaultValue: CGRect = .zero
}

public extension EnvironmentValues {
    var foliaWindowFrame: CGRect {
        get { self[FoliaWindowFrameKey.self] }
        set { self[FoliaWindowFrameKey.self] = newValue }
    }
}

/// Renders the active color's curated fine-art skin locked to the root window's `.global` frame
/// so Sidebar, DocumentList, Empty Workspace, Bookshelf Gallery, and Inspector all share ONE single continuous
/// artwork with zero vertical cuts or safe-area offsets across column boundaries.
public struct FoliaWindowAlignedSkinBackdrop: View {
    @Environment(\.foliaWindowFrame) private var windowFrame
    public let palette: FoliaThemePalette
    public let isDark: Bool
    public let isEnabled: Bool
    public var prominence: FoliaThemeSkinBackdrop.Prominence
    public var fallbackColor: Color?

    public init(
        palette: FoliaThemePalette,
        isDark: Bool,
        isEnabled: Bool,
        prominence: FoliaThemeSkinBackdrop.Prominence = .chrome,
        fallbackColor: Color? = nil
    ) {
        self.palette = palette
        self.isDark = isDark
        self.isEnabled = isEnabled
        self.prominence = prominence
        self.fallbackColor = fallbackColor
    }

    private var imageOpacity: Double {
        switch prominence {
        case .full: return isDark ? 0.64 : 0.96
        case .chrome: return isDark ? 0.56 : 0.92
        case .subtle: return isDark ? 0.46 : 0.84
        }
    }

    public var body: some View {
        let base = fallbackColor ?? (prominence == .full
            ? palette.resolvedCanvasColor(isDark: isDark)
            : palette.resolvedListWellColor(isDark: isDark))

        ZStack {
            base

            if isEnabled {
                GeometryReader { geo in
                    let localGlobal = geo.frame(in: .global)
                    let useGlobal = windowFrame.width > 120 && windowFrame.height > 120
                    let targetW = useGlobal ? windowFrame.width : geo.size.width
                    let targetH = useGlobal ? windowFrame.height : geo.size.height
                    let offsetX = useGlobal ? (windowFrame.minX - localGlobal.minX) : 0
                    let offsetY = useGlobal ? (windowFrame.minY - localGlobal.minY) : 0

                    Color.clear
                        .overlay(alignment: .topLeading) {
                            Group {
                                if isDark {
                                    if palette.isEInkMonochrome {
                                        Image(palette.mode.skinAssetName)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: targetW, height: targetH)
                                            .colorInvert()
                                            .contrast(1.06)
                                            .opacity(imageOpacity)
                                    } else {
                                        Image(palette.mode.skinAssetName)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: targetW, height: targetH)
                                            .colorInvert()
                                            .hueRotation(.degrees(180))
                                            .saturation(1.12)
                                            .opacity(imageOpacity)
                                    }
                                } else {
                                    Image(palette.mode.skinAssetName)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: targetW, height: targetH)
                                        .opacity(imageOpacity)
                                }
                            }
                            .frame(width: targetW, height: targetH)
                            .clipped()
                            .offset(x: offsetX, y: offsetY)
                        }
                        .clipped()
                }
                .allowsHitTesting(false)

                if prominence == .chrome {
                    base.opacity(isDark ? 0.24 : 0.14)
                        .allowsHitTesting(false)
                } else if prominence == .subtle {
                    base.opacity(isDark ? 0.34 : 0.22)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - Native macOS Structural Vibrancy & Liquid Glass Surfaces

public struct FoliaVibrancyBackdrop: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
    }
}

public struct FoliaHairlineDivider: View {
    public let isDark: Bool

    public init(isDark: Bool) {
        self.isDark = isDark
    }

    public var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(isDark ? 0.11 : 0.075))
            .frame(height: 0.5)
    }
}

public struct FoliaScrollEdgeFade: View {
    public let baseColor: Color
    public let height: CGFloat

    public init(baseColor: Color, height: CGFloat = 12) {
        self.baseColor = baseColor
        self.height = height
    }

    public var body: some View {
        LinearGradient(
            colors: [baseColor, baseColor.opacity(0)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

public struct FoliaUnifiedHeaderBar: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    public let palette: FoliaThemePalette
    public let isDark: Bool
    public var skinEnabled: Bool

    public init(palette: FoliaThemePalette, isDark: Bool, skinEnabled: Bool = false) {
        self.palette = palette
        self.isDark = isDark
        self.skinEnabled = skinEnabled
    }

    public var body: some View {
        ZStack {
            if skinEnabled {
                if !reduceTransparency {
                    Rectangle().fill(.ultraThinMaterial).opacity(isDark ? 0.42 : 0.34)
                }
                palette.resolvedBarTintColor(isDark: isDark).opacity(isDark ? 0.22 : 0.16)
            } else if !reduceTransparency && !palette.usesCustomCanvas {
                Rectangle().fill(.ultraThinMaterial)
                palette.resolvedBarTintColor(isDark: isDark).opacity(0.85)
            } else {
                palette.resolvedSidebarColor(isDark: isDark)
            }
            LinearGradient(
                colors: [
                    Color.white.opacity(isDark ? 0.04 : (skinEnabled ? 0.20 : 0.36)),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

public struct FoliaOutlineResizeHandle: View {
    @Binding public var width: CGFloat
    public let minWidth: CGFloat
    public let maxWidth: CGFloat

    @State private var dragStartWidth: CGFloat?
    @State private var isHovered = false

    public init(width: Binding<CGFloat>, minWidth: CGFloat = 200, maxWidth: CGFloat = 560) {
        self._width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(isHovered ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.09))
                .frame(width: isHovered ? 2 : 0.5)
        }
        .frame(width: 7)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = width
                    }
                    let proposed = (dragStartWidth ?? width) + value.translation.width
                    width = min(max(proposed, minWidth), maxWidth)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                }
        )
    }
}

public struct FoliaLiquidGlassBar: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    public let palette: FoliaThemePalette
    public let isDark: Bool

    public init(palette: FoliaThemePalette, isDark: Bool) {
        self.palette = palette
        self.isDark = isDark
    }

    public var body: some View {
        ZStack {
            if !reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
                palette.resolvedBarTintColor(isDark: isDark)
            } else {
                palette.resolvedSidebarColor(isDark: isDark)
            }
            LinearGradient(
                colors: [
                    Color.white.opacity(isDark ? 0.07 : 0.48),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

public struct FoliaGlassSpecularBorder: View {
    public let cornerRadius: CGFloat
    public let isDark: Bool
    public let isActive: Bool
    public let accentColor: Color
    public let lineWidth: CGFloat

    public init(
        cornerRadius: CGFloat = 13,
        isDark: Bool,
        isActive: Bool = false,
        accentColor: Color = .accentColor,
        lineWidth: CGFloat = 0.85
    ) {
        self.cornerRadius = cornerRadius
        self.isDark = isDark
        self.isActive = isActive
        self.accentColor = accentColor
        self.lineWidth = lineWidth
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.strokeBorder(
            LinearGradient(
                colors: isActive
                    ? [
                        accentColor.opacity(isDark ? 0.88 : 0.72),
                        accentColor.opacity(isDark ? 0.42 : 0.34),
                    ]
                    : [
                        Color.white.opacity(isDark ? 0.14 : 0.88),
                        Color.primary.opacity(isDark ? 0.07 : 0.08),
                    ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: isActive ? max(lineWidth, 1.35) : lineWidth
        )
    }
}

public struct FoliaGlassCardSurface: View {
    public let palette: FoliaThemePalette
    public let isDark: Bool
    public let isSelected: Bool
    public let isHovered: Bool
    public let cornerRadius: CGFloat
    public let translucentOverSkin: Bool

    public init(
        palette: FoliaThemePalette,
        isDark: Bool,
        isSelected: Bool = false,
        isHovered: Bool = false,
        cornerRadius: CGFloat = 13,
        translucentOverSkin: Bool = false
    ) {
        self.palette = palette
        self.isDark = isDark
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.cornerRadius = cornerRadius
        self.translucentOverSkin = translucentOverSkin
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill = isHovered
            ? palette.resolvedCardHoverColor(isDark: isDark)
            : palette.resolvedCardColor(isDark: isDark)
        let cardOpacity: Double = translucentOverSkin ? (isDark ? 0.78 : 0.82) : 1.0

        ZStack {
            shape.fill(baseFill.opacity(cardOpacity))
            if isSelected {
                shape.fill(
                    LinearGradient(
                        colors: [
                            palette.accentColor.opacity(isDark ? 0.22 : 0.12),
                            palette.accentColor.opacity(isDark ? 0.12 : 0.05),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isDark ? (isSelected ? 0.09 : 0.05) : 0.55),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            )
        }
        .overlay(
            FoliaGlassSpecularBorder(
                cornerRadius: cornerRadius,
                isDark: isDark,
                isActive: isSelected,
                accentColor: palette.accentColor,
                lineWidth: isSelected ? 1.35 : 0.8
            )
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.30 : 0.05),
            radius: 1.5,
            x: 0,
            y: 0.5
        )
        .shadow(
            color: isSelected
                ? palette.accentColor.opacity(isDark ? 0.22 : 0.12)
                : Color.black.opacity(isDark ? (isHovered ? 0.36 : 0.24) : (isHovered ? 0.10 : 0.06)),
            radius: isSelected ? 10 : (isHovered ? 8 : 5),
            x: 0,
            y: isSelected ? 4 : (isHovered ? 3 : 2)
        )
    }
}

public struct FoliaGlassPillSurface: View {
    public let palette: FoliaThemePalette
    public let isDark: Bool
    public let isActive: Bool
    public let isHovered: Bool
    public let cornerRadius: CGFloat

    public init(
        palette: FoliaThemePalette,
        isDark: Bool,
        isActive: Bool = false,
        isHovered: Bool = false,
        cornerRadius: CGFloat = 10
    ) {
        self.palette = palette
        self.isDark = isDark
        self.isActive = isActive
        self.isHovered = isHovered
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if isActive {
                shape.fill(palette.resolvedCardColor(isDark: isDark))
                shape.fill(palette.accentColor.opacity(isDark ? 0.18 : 0.11))
            } else if isHovered {
                shape.fill(palette.resolvedCardColor(isDark: isDark).opacity(isDark ? 0.82 : 0.88))
            } else {
                shape.fill(palette.resolvedCardColor(isDark: isDark).opacity(isDark ? 0.42 : 0.56))
            }

            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isDark ? (isActive ? 0.11 : 0.045) : (isActive ? 0.72 : 0.42)),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .overlay(
            FoliaGlassSpecularBorder(
                cornerRadius: cornerRadius,
                isDark: isDark,
                isActive: isActive,
                accentColor: palette.accentColor,
                lineWidth: isActive ? 1.15 : 0.75
            )
        )
        .shadow(
            color: Color.black.opacity(isActive ? (isDark ? 0.28 : 0.08) : 0),
            radius: isActive ? 6 : 0,
            x: 0,
            y: isActive ? 2 : 0
        )
    }
}

// MARK: - Diff-Only NSWindow Appearance Sync

public struct WindowAppearanceBridge: NSViewRepresentable {
    public let palette: FoliaThemePalette
    public let systemIsDark: Bool
    public let transparentTitlebar: Bool
    public let seamlessToolbar: Bool
    public let customBackgroundHex: String?
    public let windowTitle: String?

    public init(
        palette: FoliaThemePalette,
        systemIsDark: Bool,
        transparentTitlebar: Bool = false,
        seamlessToolbar: Bool = false,
        customBackgroundHex: String? = nil,
        windowTitle: String? = nil
    ) {
        self.palette = palette
        self.systemIsDark = systemIsDark
        self.transparentTitlebar = transparentTitlebar
        self.seamlessToolbar = seamlessToolbar
        self.customBackgroundHex = customBackgroundHex
        self.windowTitle = windowTitle
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let coord = context.coordinator
        let snapshot = self
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window {
                coord.applyIfNeeded(to: window, config: snapshot)
            }
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        context.coordinator.applyIfNeeded(to: window, config: self)
    }

    @MainActor
    public final class Coordinator {
        private var lastWindowNumber: Int?
        private var lastAppearanceName: NSAppearance.Name?
        private var lastBackgroundKey: String?
        private var lastTitle: String?

        func applyIfNeeded(to window: NSWindow, config: WindowAppearanceBridge) {
            let targetAppearanceName = config.palette.resolvedAppearanceName(systemIsDark: config.systemIsDark)
            let isDarkTarget = (targetAppearanceName == .darkAqua)
            let targetBgKey: String
            let targetColor: NSColor
            if let customHex = config.customBackgroundHex {
                targetBgKey = "custom:\(customHex)"
                targetColor = Self.nsColor(hex: customHex)
            } else {
                targetBgKey = "chrome:\(config.palette.mode.rawValue):\(isDarkTarget)"
                targetColor = config.palette.resolvedUnifiedChromeNSColor(isDark: isDarkTarget)
            }
            let sameWindow = (lastWindowNumber == window.windowNumber)

            if !sameWindow || lastAppearanceName != targetAppearanceName {
                window.appearance = NSAppearance(named: targetAppearanceName)
                lastAppearanceName = targetAppearanceName
            }

            if !sameWindow || lastBackgroundKey != targetBgKey {
                window.backgroundColor = targetColor
                lastBackgroundKey = targetBgKey
            }

            if !sameWindow {
                if config.transparentTitlebar {
                    window.styleMask.insert(.fullSizeContentView)
                    window.titlebarAppearsTransparent = true
                    window.titlebarSeparatorStyle = .none
                    window.titleVisibility = .hidden
                    window.isMovableByWindowBackground = true
                    window.toolbar = nil
                } else if config.seamlessToolbar {
                    window.styleMask.insert(.fullSizeContentView)
                    window.titlebarAppearsTransparent = true
                    window.titlebarSeparatorStyle = .none
                } else {
                    window.titlebarAppearsTransparent = false
                }
                lastWindowNumber = window.windowNumber
            }

            if !config.transparentTitlebar, let title = config.windowTitle, (!sameWindow || lastTitle != title) {
                window.title = title
                lastTitle = title
            }
        }

        private static func nsColor(hex: String) -> NSColor {
            let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
                return .windowBackgroundColor
            }
            let r = CGFloat((val >> 16) & 0xFF) / 255.0
            let g = CGFloat((val >> 8) & 0xFF) / 255.0
            let b = CGFloat(val & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        }
    }
}

// MARK: - Dynamic macOS Main Menu Bar Localizer

@MainActor
public enum MenuBarLocalizer {
    private static let topLevelPairs: [(zh: String, en: String)] = [
        ("文件", "File"), ("编辑", "Edit"), ("显示", "View"), ("视图", "View"),
        ("格式", "Format"), ("文献", "Library"), ("窗口", "Window"), ("帮助", "Help"),
    ]

    private static let itemPairs: [(zh: String, en: String)] = [
        ("关于 Folia", "About Folia"), ("Folia 帮助", "Folia Help"), ("设置…", "Settings…"), ("偏好设置…", "Settings…"),
        ("服务", "Services"), ("隐藏 Folia", "Hide Folia"), ("隐藏其他", "Hide Others"),
        ("全部显示", "Show All"), ("退出 Folia", "Quit Folia"), ("新建窗口", "New Window"),
        ("新建标签页", "New Tab"), ("关闭", "Close"), ("关闭窗口", "Close Window"),
        ("关闭全部", "Close All"), ("保存", "Save"), ("另存为…", "Save As…"),
        ("页面设置…", "Page Setup…"), ("打印…", "Print…"), ("撤销", "Undo"), ("重做", "Redo"),
        ("剪切", "Cut"), ("拷贝", "Copy"), ("复制", "Copy"), ("粘贴", "Paste"),
        ("粘贴并匹配样式", "Paste and Match Style"), ("删除", "Delete"), ("全选", "Select All"),
        ("查找", "Find"), ("拼写和语法", "Spelling and Grammar"), ("替换", "Substitutions"),
        ("转换", "Transformations"), ("语音", "Speech"), ("自动填充", "AutoFill"),
        ("开始听写…", "Start Dictation…"), ("表情与符号", "Emoji & Symbols"),
        ("显示标签页栏", "Show Tab Bar"), ("隐藏标签页栏", "Hide Tab Bar"),
        ("显示所有标签页", "Show All Tabs"), ("显示工具栏", "Show Toolbar"),
        ("隐藏工具栏", "Hide Toolbar"), ("自定义工具栏…", "Customize Toolbar…"),
        ("显示边栏", "Show Sidebar"), ("隐藏边栏", "Hide Sidebar"),
        ("进入全屏幕", "Enter Full Screen"), ("退出全屏幕", "Exit Full Screen"),
        ("最小化", "Minimize"), ("缩放", "Zoom"), ("填充", "Fill"), ("居中", "Center"),
        ("移动与调整大小", "Move & Resize"), ("全屏平铺", "Full Screen Tile"),
        ("将窗口移到屏幕左侧", "Tile Window to Left of Screen"),
        ("将窗口移到屏幕右侧", "Tile Window to Right of Screen"),
        ("替换平铺窗口", "Replace Tiled Window"), ("从套装中移除窗口", "Remove Window from Set"),
        ("前置全部窗口", "Bring All to Front"), ("显示上一个标签页", "Show Previous Tab"),
        ("显示下一个标签页", "Show Next Tab"), ("将标签页移到新窗口", "Move Tab to New Window"),
        ("合并所有窗口", "Merge All Windows"), ("Folia 帮助", "Folia Help"), ("搜索", "Search"),
    ]

    public static func apply(isEnglish: Bool) {
        let langCode = isEnglish ? "en" : "zh-Hans"
        if (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first != langCode {
            UserDefaults.standard.set([langCode], forKey: "AppleLanguages")
        }
        localizeMainMenuNow(isEnglish: isEnglish)
        DispatchQueue.main.async {
            localizeMainMenuNow(isEnglish: isEnglish)
        }
    }

    private static func localizeMainMenuNow(isEnglish: Bool) {
        guard let mainMenu = NSApp.mainMenu else { return }
        for topItem in mainMenu.items {
            if let mapped = mapTitle(topItem.title, pairs: topLevelPairs, isEnglish: isEnglish) {
                if topItem.title != mapped { topItem.title = mapped }
                if let sub = topItem.submenu, sub.title != mapped { sub.title = mapped }
            }
            if let submenu = topItem.submenu {
                localizeSubmenu(submenu, isEnglish: isEnglish)
            }
        }
    }

    private static func localizeSubmenu(_ menu: NSMenu, isEnglish: Bool) {
        for item in menu.items {
            if let mapped = mapTitle(item.title, pairs: itemPairs, isEnglish: isEnglish), item.title != mapped {
                item.title = mapped
            }
            if let nested = item.submenu {
                if let mapped = mapTitle(nested.title, pairs: itemPairs, isEnglish: isEnglish), nested.title != mapped {
                    nested.title = mapped
                }
                localizeSubmenu(nested, isEnglish: isEnglish)
            }
        }
    }

    private static func mapTitle(_ current: String, pairs: [(zh: String, en: String)], isEnglish: Bool) -> String? {
        for pair in pairs {
            if isEnglish && current == pair.zh { return pair.en }
            if !isEnglish && current == pair.en { return pair.zh }
        }
        return nil
    }
}

// MARK: - Live Bilingual Localization

public enum L10n {
    public static func text(_ zh: String, en: String, language: AppLanguage) -> String {
        language.prefersEnglish ? en : zh
    }

    public static func smartViewName(_ view: SmartView, language: AppLanguage) -> String {
        guard language.prefersEnglish else { return view.name }
        switch view.id {
        case "builtin.all": return "All Documents"
        case "builtin.recent": return "Recently Imported"
        case "builtin.starred": return "Starred"
        case "builtin.annotated": return "Annotated"
        case "builtin.gallery": return "Gallery"
        case "builtin.notes": return "Notes"
        default: return view.name
        }
    }

    public static func smartViewIcon(_ view: SmartView) -> String {
        view.iconName
    }

    public static func smartViewTint(_ view: SmartView, palette: FoliaThemePalette) -> Color {
        if palette.isEInkMonochrome {
            return Color.primary.opacity(0.78)
        }
        switch view.id {
        case "builtin.all": return Color(hex: "#3B82F6")
        case "builtin.recent": return Color(hex: "#0EA5E9")
        case "builtin.starred": return Color(hex: "#F59E0B")
        case "builtin.annotated": return Color(hex: "#EC4899")
        case "builtin.gallery": return Color(hex: "#D96B27")
        case "builtin.notes": return Color(hex: "#10B981")
        default: return palette.accentColor
        }
    }
}
