import SwiftUI
import UIKit
import WorldTreeKit

/// Visual language: midnight blue and emerald with gold accents; adapts to light and dark mode.
enum Theme {
    static let gold = Color(red: 0.83, green: 0.69, blue: 0.35)
    static let goldLight = Color(red: 0.94, green: 0.84, blue: 0.55)
    static let emerald = Color(red: 0.07, green: 0.58, blue: 0.43)
    static let midnight = Color(red: 0.05, green: 0.09, blue: 0.20)

    static let background = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.03, green: 0.06, blue: 0.13, alpha: 1) : UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1)
    })
    static let card = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.07, green: 0.12, blue: 0.22, alpha: 1) : UIColor.white
    })
    static let cardBorder = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.83, green: 0.69, blue: 0.35, alpha: 0.25) : UIColor(red: 0.83, green: 0.69, blue: 0.35, alpha: 0.35)
    })
    static let heroGradient = LinearGradient(colors: [midnight, Color(red: 0.02, green: 0.24, blue: 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(for status: EvidenceStatus) -> Color {
        switch status {
        case .verified: return emerald
        case .strong: return Color(red: 0.25, green: 0.65, blue: 0.45)
        case .partial: return gold
        case .unverified: return .gray
        case .conflicting: return .orange
        case .insufficient: return Color(red: 0.55, green: 0.55, blue: 0.65)
        case .disproven: return .red
        }
    }

    static func color(for severity: EvidenceFlag.Severity) -> Color {
        switch severity { case .impossible: return .red; case .error: return .orange; case .warning: return gold; case .info: return .blue }
    }

    static func color(for side: MatchSide) -> Color {
        switch side { case .paternal: return .blue; case .maternal: return .pink; case .both: return .purple; case .unknown: return .gray }
    }

    static func symbol(for engine: FameEngine) -> String { engine.symbol }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

struct SectionTitle: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Theme.gold)
            if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatusBadge: View {
    let status: EvidenceStatus
    var short = false
    var body: some View {
        Text(short ? status.shortLabel : status.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.color(for: status).opacity(0.18), in: Capsule())
            .foregroundStyle(Theme.color(for: status))
            .accessibilityLabel("Evidence status: \(status.label)")
    }
}

struct TagBadge: View {
    let text: String
    var color: Color = Theme.gold
    var body: some View {
        Text(text).font(.caption2.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

struct DemoBadge: View {
    var body: some View { TagBadge(text: "DEMO", color: .purple).accessibilityLabel("Demonstration data, not real") }
}

struct LayerBadge: View {
    let layer: HistoricityLayer
    var body: some View {
        if layer != .documented { TagBadge(text: layer.label, color: .indigo) }
    }
}

struct StatTile: View {
    let value: String
    let label: String
    var symbol: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(Theme.gold) }
                Text(value).font(.title2.weight(.bold)).monospacedDigit()
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

struct InfoNote: View {
    let text: String
    var symbol = "info.circle"
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Theme.gold)
            Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 12).padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [Theme.gold, Theme.goldLight], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(Theme.midnight)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

extension View {
    func screenBackground() -> some View { self.background(Theme.background.ignoresSafeArea()) }
}

extension Person {
    var initials: String {
        let a = givenName.first.map(String.init) ?? ""
        let b = surname.first.map(String.init) ?? ""
        return (a + b).isEmpty ? "?" : (a + b).uppercased()
    }
}

struct PersonAvatar: View {
    let name: String
    let sex: Sex
    var size: CGFloat = 40
    var body: some View {
        let initials = name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        Circle()
            .fill(sex == .female ? Color.pink.opacity(0.25) : sex == .male ? Color.blue.opacity(0.25) : Theme.gold.opacity(0.25))
            .overlay(Text(initials.isEmpty ? "?" : initials).font(.system(size: size * 0.38, weight: .semibold)))
            .overlay(Circle().stroke(Theme.gold.opacity(0.6), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct PersonRow: View {
    let person: Person
    var detail: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            PersonAvatar(name: person.displayName, sex: person.sex)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(person.displayName).font(.body.weight(.medium))
                    if person.isDemo { DemoBadge() }
                    LayerBadge(layer: person.layer)
                }
                Text(detail ?? person.lifespan).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Formats a byte count for display.
func formatBytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
