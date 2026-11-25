import SwiftUI

struct GitHubConnectionView: View {
    @ObservedObject var updater: AppUpdater
    @ViewState private var token: String = ""
    @Environment(\.dismiss) private var dismiss
    private var tokenURL: URL {
        var components = URLComponents(string: "https://github.com/settings/personal-access-tokens/new")!
        components.queryItems = [
            URLQueryItem(name: "name", value: "PDF-Ablage auf meinem Mac"),
            URLQueryItem(name: "description", value: "Private Updates für PDF-Ablage"),
            URLQueryItem(name: "target_name", value: updater.repository.components(separatedBy: "/")[0]),
            URLQueryItem(name: "contents", value: "read")]
        return components.url!
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Private Updates", systemImage: "arrow.triangle.2.circlepath").font(.title2.bold())
            Text("Verbinde diesen Mac mit deinem privaten GitHub-Projekt. Dein Zugang wird im macOS-Schlüsselbund gespeichert.")
            if updater.isConnected {
                Label("GitHub ist verbunden", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text(updater.repository).foregroundStyle(.secondary)
            }
            Text("1. Erstelle auf GitHub einen Zugangsschlüssel (Token). Wähle unter „Only select repositories“ nur „pdf-ablage“ aus. „Contents: Read“ reicht zum Laden von Updates.")
            Link("Zugangsschlüssel auf GitHub erstellen ↗", destination: tokenURL)
            Text("2. Füge den Schlüssel hier ein. Wenn er später abläuft oder widerrufen wird, kannst du ihn hier ersetzen.")
            SecureField("GitHub-Zugangsschlüssel", text: $token).textFieldStyle(.roundedBorder).onSubmit { connect() }
            if let error = updater.connectionError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if updater.isConnected {
                    Button("Verbindung trennen") { updater.disconnect() }.disabled(updater.isConnecting || !updater.canCheckForUpdates)
                }
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(updater.isConnecting ? "Wird verbunden …" : "Verbinden") { connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || updater.isConnecting)
            }
        }
        .padding(28).frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear { token = "" }
    }
    private func connect() {
        Task {
            await updater.connect(token: token)
            if updater.isConnected { token = "" }
        }
    }
}
