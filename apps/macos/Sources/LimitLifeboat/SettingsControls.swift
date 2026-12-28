import SwiftUI

/// Keep a setting's explanation beside its control, including at narrow widths.
struct SettingsLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, _ detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(title)
                .fontWeight(detail == nil ? .regular : .medium)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsGroup<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                content
            }
            .padding(DS.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.75))
        }
    }
}

struct SettingsToggle: View {
    let title: String
    let detail: String?
    let isOn: Binding<Bool>

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.isOn = isOn
    }

    var body: some View {
        Toggle(isOn: isOn) {
            SettingsLabel(title, detail)
                .accessibilityHidden(true)
        }
        .toggleStyle(.switch)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
    }
}
