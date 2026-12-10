import SwiftUI

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Badge: View {
    let text: String
    var color: Color = .gray
    var body: some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.25), in: Capsule()).foregroundStyle(color)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading) {
            Text(value).font(.title2.bold().monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct PersonRow: View {
    let p: PersonDTO
    var body: some View {
        HStack {
            Circle().fill(Palette.category(p.category)).frame(width: 10, height: 10)
            VStack(alignment: .leading) {
                Text(p.name).font(.body)
                Text([p.years, p.occupation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if p.layer != "documented" { Badge(text: p.layer, color: .purple) }
            if p.isTestFixture { Badge(text: "test", color: .gray) }
        }
    }
}

/// Vertical line of people with the link label between each step (used by calculator, FameLines and PathFinder).
struct ChainView: View {
    let steps: [ChainStep]
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "circle.fill").font(.system(size: 6)).padding(.top, 6)
                        .foregroundStyle(Palette.status(s.edgeStatus ?? "verified"))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.name).font(.subheadline)
                        if let l = s.stepLabel { Text(l).font(.caption2).foregroundStyle(.secondary) }
                    }
                    if let st = s.edgeStatus, st != "verified" { Badge(text: st, color: Palette.status(st)) }
                }
            }
        }
    }
}

/// Search-as-you-type person picker shown in a sheet.
struct PersonPicker: View {
    let title: String
    let onPick: (PersonDTO) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var results: [PersonDTO] = []

    var body: some View {
        NavigationStack {
            List(results) { p in
                Button { onPick(p); dismiss() } label: { PersonRow(p: p) }.buttonStyle(.plain)
            }
            .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always))
            .task(id: q) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                results = (try? await APIClient.shared.fetch("api/people", query: ["q": q, "limit": "40"])) ?? []
            }
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct ErrorText: View {
    let error: String?
    var body: some View { if let error { Text(error).font(.footnote).foregroundStyle(.red) } }
}

extension Error {
    var message: String { (self as? LocalizedError)?.errorDescription ?? localizedDescription }
}
