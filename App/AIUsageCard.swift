import SwiftUI

/// "Uso de IA" in a report: one row per AI with its models, a bar against the busiest one and its tokens.
/// Tokens are input plus output; the cache shows apart in the header.
struct AIUsageCard: View {
    let summary: AISummary
    /// Set when the report is narrowed to a folder or task of this project, whose AI use isn't counted apart.
    let wholeProject: String?
    /// Tokens spent in folders no project claims; nil when the report is narrowed to one project.
    let unlinkedTokens: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if summary.providers.isEmpty {
                Text(emptyMessage)
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Space.l + Theme.Space.m)
                    .padding(.bottom, Theme.Space.s)
            } else {
                card
                if let unlinkedTokens, unlinkedTokens > 0 {
                    Text("Mais \(unlinkedTokens.compact) tokens em pastas que não são de nenhum projeto")
                        .font(.zoomed(.caption))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, Theme.Space.l + Theme.Space.m)
                        .padding(.top, Theme.Space.s)
                }
            }
        }
    }

    private var emptyMessage: String {
        guard let unlinkedTokens, unlinkedTokens > 0 else { return "Nenhuma IA nesse período" }
        return "\(unlinkedTokens.compact) tokens foram gastos em pastas que não são de nenhum projeto. Escolha a pasta do projeto em Editar projeto pra eles contarem aqui."
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.l) {
            Text("\(Text("Uso de IA").fontWeight(.semibold).foregroundStyle(.primary))\(wholeProject.map { ", do projeto \($0) inteiro" } ?? "")")
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Theme.Space.s)
            if summary.cached > 0 {
                Text("\(summary.cached.compact) em cache")
            }
            if summary.tokens > 0 {
                Text("\(summary.tokens.compact) tokens")
            }
        }
        .font(.zoomed(.headline).weight(.regular).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.l + Theme.Space.m)
        .padding(.top, Theme.Space.l)
        .padding(.bottom, Theme.Space.s)
    }

    private var card: some View {
        let busiest = max(summary.providers.first?.tokens ?? 1, 1)
        return VStack(spacing: 0) {
            ForEach(Array(summary.providers.enumerated()), id: \.element.id) { index, provider in
                if index > 0 {
                    Divider().padding(.leading, Theme.Space.m)
                }
                row(provider, share: CGFloat(provider.tokens) / CGFloat(busiest))
            }
        }
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
        .padding(.horizontal, Theme.Space.l)
    }

    private func row(_ provider: AISummary.Provider, share: CGFloat) -> some View {
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                    .font(.zoomed(.body))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(provider.models.isEmpty ? "Modelo não informado" : provider.models.map(\.name).joined(separator: " · "))
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Theme.Space.s)
            Capsule()
                .fill(Theme.shareFill)
                .frame(width: Zoom.size(120) * share, height: Zoom.size(6))
                .frame(width: Zoom.size(120), alignment: .trailing)
                .accessibilityHidden(true)
            Text(provider.tokens > 0 ? provider.tokens.compact : "sem tokens")
                .font(.zoomed(.body).weight(.semibold).monospacedDigit())
                .foregroundStyle(provider.tokens > 0 ? .primary : .tertiary)
                .frame(minWidth: Zoom.size(72), alignment: .trailing)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s + 2)
        .contentShape(.rect)
        .help(tooltip(provider))
    }

    private func tooltip(_ provider: AISummary.Provider) -> String {
        var lines = ["\(provider.name): \(provider.input.compact) de entrada, \(provider.output.compact) de saída, \(provider.cached.compact) em cache"]
        lines += provider.models.map { "\($0.name): \($0.tokens.compact)" }
        return lines.joined(separator: "\n")
    }
}
