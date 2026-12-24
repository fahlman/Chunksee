import SwiftUI
import UniformTypeIdentifiers

/// Read-only installed-game resources, and optional online player-name lookup.
struct SettingsView: View {
    @Bindable var names: PlayerNames
    @State private var isChoosingFolder = false

    private var folderText: String {
        if let folder = names.minecraftFolder { return folder.path(percentEncoded: false) }
        return names.minecraft.isFolderMissing ? String(localized: "Not available") : String(localized: "Not chosen")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Minecraft Folder") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(folderText)
                            .foregroundStyle(names.minecraftFolder == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack {
                            if names.minecraftFolder != nil || names.minecraft.isFolderMissing {
                                Button("Remove") { names.forgetMinecraftFolder() }
                            }
                            Button("Choose…") { isChoosingFolder = true }
                        }
                    }
                }
                Text("Choose your Minecraft folder (usually Library ▸ Application Support ▸ minecraft in your home folder) to use saved player names, item pictures and map colors. Pictures and colors come from the newest installed release, or the newest installed version if no release is installed. Missing pictures use symbols; unavailable map colors use the standard palette.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Minecraft on This Mac")
            }

            Section {
                Toggle("Look up other player names online", isOn: $names.looksUpOnline)
                Text("Asks Mojang for the current names of players this Mac doesn’t know. Only their player IDs are sent.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !names.online.isEmpty {
                    Button("Forget Names Found Online") { names.clearOnlineNames() }
                }
            } header: {
                Text("Online")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear { names.minecraft.findMissingFolder() }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            Task { await names.chooseMinecraftFolder(url) }
        }
        .fileDialogDefaultDirectory(Self.defaultMinecraftFolder)
    }

    /// The usual Minecraft folder, to open the panel there. Inside the sandbox the Foundation home
    /// directory APIs point at the app's container, so the real home comes from the user database.
    private static var defaultMinecraftFolder: URL? {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: dir))
            .appendingPathComponent("Library/Application Support/minecraft", isDirectory: true)
    }
}
