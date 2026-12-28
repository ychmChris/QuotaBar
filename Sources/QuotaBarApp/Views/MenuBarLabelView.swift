import AppKit
import SwiftUI
import QuotaCore

struct MenuBarLabelView: View {
    let store: QuotaStore

    var body: some View {
        let style = store.settings.menuBarStyle
        let reading = store.menuBarReading

        HStack(spacing: 4) {
            switch style {
            case .dualBars:
                Image(nsImage: MenuBarGlyphRenderer.dualBarsImage(
                    topLabel: reading.topLabel,
                    bottomLabel: reading.bottomLabel,
                    topPercent: reading.topPercent,
                    bottomPercent: reading.bottomPercent,
                    topHealth: store.health(for: reading.topPercent),
                    bottomHealth: store.health(for: reading.bottomPercent)
                ))
            case .dualPercent:
                Image(nsImage: MenuBarGlyphRenderer.dualBarsImage(
                    topLabel: reading.topLabel,
                    bottomLabel: reading.bottomLabel,
                    topPercent: reading.topPercent,
                    bottomPercent: reading.bottomPercent,
                    topHealth: store.health(for: reading.topPercent),
                    bottomHealth: store.health(for: reading.bottomPercent)
                ))
                Text(percentReadoutString(reading: reading))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            case .lowestPercent:
                Image(systemName: "gauge.with.dots.needle.67percent")
                Text(formatPercent(store.overallLowestRemaining))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            case .iconOnly:
                Image(systemName: "gauge.with.dots.needle.67percent")
            }
        }
    }

    private func percentReadoutString(reading: MenuBarReading) -> String {
        if reading.isSingleAccountMode {
            return "\(formatPercent(reading.topPercent)) / \(formatPercent(reading.bottomPercent))"
        }
        var parts: [String] = []
        for entry in store.codexMenuBarEntries.prefix(3) {
            parts.append("\(entry.shortTag) \(formatPercent(entry.remaining))")
        }
        if store.settings.geminiEnabled {
            parts.append("G \(formatPercent(store.geminiBarRemaining))")
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " ")
    }

    private func formatPercent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return "\(Int(value.rounded()))%"
    }
}

/// Draws crisp Retina-ready labeled dual-bar status icons (e.g., `5h` top & `7d` bottom for a selected account,
/// or `C` top & `G` bottom in overview mode) with clear colors for healthy, warning, 0% depleted, and offline states.
enum MenuBarGlyphRenderer {
    static func dualBarsImage(
        topLabel: String,
        bottomLabel: String,
        topPercent: Double?,
        bottomPercent: Double?,
        topHealth: QuotaHealth,
        bottomHealth: QuotaHealth
    ) -> NSImage {
        let maxLabelLen = max(topLabel.count, bottomLabel.count)
        let labelAreaWidth: CGFloat = maxLabelLen >= 2 ? 12.5 : 8.5
        let barWidth: CGFloat = 24.0
        let width: CGFloat = labelAreaWidth + barWidth + 2.0
        let height: CGFloat = 17.0

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            drawRow(
                label: topLabel,
                y: 9.5,
                labelAreaWidth: labelAreaWidth,
                barWidth: barWidth,
                percent: topPercent,
                health: topHealth
            )
            drawRow(
                label: bottomLabel,
                y: 1.5,
                labelAreaWidth: labelAreaWidth,
                barWidth: barWidth,
                percent: bottomPercent,
                health: bottomHealth
            )
            return true
        }

        image.isTemplate = false
        return image
    }

    private static func drawRow(
        label: String,
        y: CGFloat,
        labelAreaWidth: CGFloat,
        barWidth: CGFloat,
        percent: Double?,
        health: QuotaHealth
    ) {
        let rowHeight: CGFloat = 5.5
        let barX: CGFloat = labelAreaWidth + 1.0
        let barRect = NSRect(x: barX, y: y, width: barWidth, height: rowHeight)
        let radius = rowHeight / 2.0

        // 1. Draw crisp micro-label ("5h"/"7d" or "C"/"G") on the left using high-contrast semantic colors.
        let labelColor: NSColor
        if percent == nil {
            labelColor = NSColor(white: 0.58, alpha: 0.75)
        } else if health == .depleted || health == .critical {
            labelColor = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
        } else if health == .warning {
            labelColor = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
        } else {
            labelColor = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
        }

        let fontSize: CGFloat = label.count >= 2 ? 6.5 : 7.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: labelColor
        ]
        let attrStr = NSAttributedString(string: label, attributes: attrs)
        let textSize = attrStr.size()
        let textX = max(0, labelAreaWidth - textSize.width - 1.0)
        let textY = y + (rowHeight - textSize.height) / 2.0 - 0.5
        attrStr.draw(at: NSPoint(x: textX, y: textY))

        // 2. Draw bar track.
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: radius, yRadius: radius)

        guard let percent else {
            NSColor(white: 0.55, alpha: 0.16).setFill()
            trackPath.fill()
            NSColor(white: 0.58, alpha: 0.65).setStroke()
            trackPath.lineWidth = 0.75
            trackPath.stroke()
            return
        }

        let clamped = max(0, min(100, percent))
        let fillColor = nsColor(for: health)

        if clamped <= 0.5 {
            // 0% Depleted: red-tinted track + bright red border + red alert pip on the left.
            NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.26).setFill()
            trackPath.fill()
            NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.95).setStroke()
            trackPath.lineWidth = 0.9
            trackPath.stroke()

            let pipRect = NSRect(x: barRect.minX + 0.9, y: barRect.minY + 0.9, width: rowHeight - 1.8, height: rowHeight - 1.8)
            let pipPath = NSBezierPath(ovalIn: pipRect)
            NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0).setFill()
            pipPath.fill()
            return
        }

        // Active remaining quota (> 0%): clear track + bright semantic fill.
        NSColor(white: 0.55, alpha: 0.22).setFill()
        trackPath.fill()
        NSColor(white: 0.58, alpha: 0.7).setStroke()
        trackPath.lineWidth = 0.7
        trackPath.stroke()

        let ratio = CGFloat(clamped / 100.0)
        let fillWidth = min(barRect.width, max(rowHeight, barRect.width * ratio))
        let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: fillWidth, height: barRect.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        fillPath.fill()
    }

    private static func nsColor(for health: QuotaHealth) -> NSColor {
        switch health {
        case .healthy: NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
        case .warning: NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
        case .critical, .depleted: NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
        }
    }
}
