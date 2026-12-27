import AppKit
import SwiftUI

struct AboutView: View {
    @State private var showsLicence = false
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    var version: String {
        let release = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let release, let build { return "Version \(release) (\(build))" }
        if let release { return "Version \(release)" }
        return "Development build"
    }

    var licence: String? {
        guard let url = bundle.url(forResource: "LICENSE", withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    var attribution: String {
        bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "Nikki James Pack"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                appIcon
                    .frame(width: 108, height: 108)
                    .accessibilityHidden(true)
                Text("MacDreamView")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(version)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.83))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background {
                ZStack {
                    Color(red: 0.045, green: 0.068, blue: 0.17)
                    RadialGradient(colors: [Color(red: 0.04, green: 0.35, blue: 0.48), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 270)
                    RadialGradient(colors: [Color(red: 0.30, green: 0.16, blue: 0.49), .clear],
                                   center: .bottomTrailing, startRadius: 0, endRadius: 285)
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                Text("Sync your monitor’s colours to your Govee lights over your local network.")
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                HStack {
                    Text(attribution)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Button("MIT Licence") { showsLicence = true }
                        .disabled(licence == nil)
                }
            }
            .padding(24)
        }
        .frame(width: 440)
        .sheet(isPresented: $showsLicence) {
            LicenceView(text: licence ?? "")
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        if let url = bundle.url(forResource: "MacDreamView", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "display")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.white)
        }
    }
}

private struct LicenceView: View {
    @Environment(\.dismiss) private var dismiss
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MIT Licence")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 550, height: 430)
    }
}
