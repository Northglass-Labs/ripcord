import SwiftUI

/// The pages on getripcord.app that About links to. Each opens in Safari.
enum SiteLink: CaseIterable {
    case privacyPolicy, security, support

    var url: URL {
        switch self {
        case .privacyPolicy: URL(string: "https://getripcord.app/privacy")!
        case .security: URL(string: "https://getripcord.app/security")!
        case .support: URL(string: "https://getripcord.app/support")!
        }
    }

    var title: String {
        switch self {
        case .privacyPolicy: "Privacy Policy"
        case .security: "Security"
        case .support: "Support"
        }
    }

    var identifier: String {
        switch self {
        case .privacyPolicy: "about-privacy-policy"
        case .security: "about-security"
        case .support: "about-support"
        }
    }
}

struct AboutView: View {
    @Environment(\.colorScheme) private var scheme

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    MarkPlate(size: 64)
                        .padding(.bottom, 8)
                    Text("Ripcord")
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(Palette.onPlate)
                    Text("Approvals you sign on this iPhone.")
                        .font(.body)
                        .foregroundStyle(Palette.signature)
                    Text(version).font(.footnote).foregroundStyle(Palette.onPlate.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(Palette.plate, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    // A hairline in dark mode, so the plate does not vanish on the dark background.
                    if scheme == .dark {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    }
                }
                .accessibilityElement(children: .combine)

                item("Licence", "Apache-2.0", spoken: "Licence, Apache License 2.0", id: "about-licence")
                item("Third-party components", "None", id: "about-third-party-components")
                item("Privacy", "No analytics, no tracking and no accounts. Requests are end-to-end encrypted; the hub cannot read them.", id: "about-privacy")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(SiteLink.allCases, id: \.identifier) { link in
                        Link(destination: link.url) {
                            HStack {
                                Text(link.title).font(.body)
                                Spacer(minLength: 12)
                                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Palette.quiet)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityHint("Opens getripcord.app in Safari")
                        .accessibilityIdentifier(link.identifier)
                    }
                }
                Text("a Northglass Product")
                    .font(.footnote)
                    .foregroundStyle(Palette.quiet)
                    .accessibilityIdentifier("about-endorsement")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A titled value. `spoken` replaces what VoiceOver reads for the pair (the visible text stays as written).
    private func item(_ title: String, _ value: String, spoken: String? = nil, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Palette.quiet)
            Text(value).font(.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: spoken == nil ? .combine : .ignore)
        .accessibilityLabel(spoken ?? "\(title), \(value)")
        .accessibilityIdentifier(id)
    }
}
