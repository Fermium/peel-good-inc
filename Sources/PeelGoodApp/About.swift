import AppKit
import FermiumCore
import FermiumUI
import FermiumUpdates
import SwiftUI

@MainActor
enum About {
    static let issuesURL = URL(string: "https://github.com/Fermium/peel-good-inc/issues/new")!

    private static var updater: SparkleUpdater?

    static func startUpdates() { updater = SparkleUpdater(live: true) }

    static func checkForUpdates() { updater?.checkForUpdates() }

    static func view(live: Bool = true) -> some View {
        AboutView(
            identity: .current(folder: "Peel Good"),
            icon: Image(nsImage: NSApp.applicationIconImage),
            updates: live ? updater : nil,
            licence: licence()
        ) {
            VStack(spacing: 8) {
                Text("Questions or problems?").font(.headline)
                Button {
                    NSWorkspace.shared.open(issuesURL)
                } label: {
                    Label("Open an Issue on GitHub", systemImage: "exclamationmark.bubble")
                }
            }
            .padding(.top, 18)
        }
    }

    static func licence() -> Licence {
        Licence.bundled(thirdParty: packages())
    }

    private static func packages() -> [Licence.ThirdParty] {
        guard let url = Bundle.main.url(forResource: "sbom.cdx", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["components"] as? [[String: Any]] else { return [] }
        return list.map { component in
            let licences = (component["licenses"] as? [[String: Any]] ?? []).compactMap { entry in
                (entry["license"] as? [String: Any])?["id"] as? String ?? entry["expression"] as? String
            }
            let link = (component["externalReferences"] as? [[String: Any]])?.first?["url"] as? String
            return Licence.ThirdParty(
                name: component["name"] as? String ?? "?",
                version: component["version"] as? String ?? "",
                licence: licences.joined(separator: ", "),
                url: link.flatMap { URL(string: $0) }
            )
        }
    }
}
