import MeldoKit
import MeldoState
import SwiftUI

/// Mehr → WebUntis: the import waits for Untis to approve Meldo as an integration
/// partner, so this build only says so. Data imported by an earlier version stays
/// until the student deletes it here.
struct UntisPendingView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingDelete = false

    private var hasUntisData: Bool {
        model.data.untis != nil || model.data.untisTimetable != nil || model.data.untisExtras != nil
            || Keychain.hasUntisSecrets
    }

    var body: some View {
        ContentUnavailableView {
            Label(L("Wartet auf Freigabe durch Untis"), systemImage: "hourglass")
        } description: {
            Text(L("In dieser Version und in den kommenden Versionen nicht verfügbar, bis Untis die Anbindung freigibt. Bis dahin trägst du deinen Stundenplan selbst ein."))
        } actions: {
            if hasUntisData {
                Button(L("WebUntis-Daten löschen"), role: .destructive) { confirmingDelete = true }
            }
        }
        .navigationTitle(L("WebUntis"))
        .confirmationDialog(L("WebUntis-Daten löschen?"), isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(L("WebUntis-Daten löschen"), role: .destructive) {
                let removed = model.mutate {
                    $0.untis = nil
                    $0.untisTimetable = nil
                    $0.untisExtras = nil
                }
                if removed { Keychain.deleteUntisSecrets() }
            }
        } message: {
            Text(L("Der gespeicherte WebUntis-Stundenplan, Prüfungen, Fehlzeiten, Neuigkeiten und deine Anmeldung werden gelöscht, bei eingeschaltetem Sync auch auf deinen anderen Geräten. Fächer und Stunden, die schon in Meldo übernommen wurden, bleiben."))
        }
    }
}
