import SwiftUI
import ChunkseeIndex

struct MobTypeDetails: View {
    let session: WorldSession
    let kind: MobTypes.Kind
    @Environment(\.locale) private var locale
    @Environment(\.gameNames) private var gameNames

    var body: some View {
        Form {
            Section {
                LabeledContent("Saved Mobs", value: kind.count.formatted(.number.locale(locale)))
                Text("These positions come from the last save. Mobs may move or disappear when the world is played.")
                    .foregroundStyle(.secondary)
            } header: {
                InspectorHeading(title: Text(gameNames.mobName(kind.id, in: session.presentation.selectedIndex.mobTypes, locale: locale)), symbol: CreatureGroup.mob.symbol,
                                 picture: .mob(kind.id))
            }
            Section("Appearances") {
                Picker("Show on Map", selection: Binding {
                    session.visibility.appearance(for: kind)
                } set: { appearance in
                    session.visibility.mobAppearances[kind.id] = appearance
                    session.visibility.mobTypes.insert(kind.id)
                }) {
                    Text("All Appearances").tag(Optional<MobAppearance>.none)
                    ForEach(kind.variants) { variant in
                        Text(gameNames.creatureAppearance(variant.appearance.saved, for: kind.id, locale: locale)).tag(Optional(variant.appearance))
                    }
                }
                ForEach(kind.variants) { variant in
                    LabeledContent(gameNames.creatureAppearance(variant.appearance.saved, for: kind.id, locale: locale), value: variant.count.formatted(.number.locale(locale)))
                }
            }
        }
        .formStyle(.grouped)
    }
}
