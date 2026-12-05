import Foundation
import SwiftUI

@main
enum Launcher {
    static func main() {
        if CommandLine.arguments.contains("--install-models") {
            Task {
                do {
                    guard let manifest = Bundle.main.url(forResource: "models", withExtension: "json") else { throw ModelInstallError.invalidManifest }
                    let decoded = try JSONDecoder().decode([ModelAsset].self, from: Data(contentsOf: manifest))
                    let assets = ModelAsset.select(decoded, for: .current)
                    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pisa/Models")
                    try await ModelInstaller(root: root, assets: assets).install { value in
                        if value.verifying { print("Verifying", value.path) }
                    }
                    print("MODEL_INSTALL_OK"); exit(0)
                } catch { print("MODEL_INSTALL_FAILED", error.localizedDescription); exit(1) }
            }
            dispatchMain()
        }
        PisaApp.main()
    }
}
