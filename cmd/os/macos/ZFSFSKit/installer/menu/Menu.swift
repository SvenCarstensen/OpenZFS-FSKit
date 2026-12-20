// SPDX-License-Identifier: CDDL-1.0
import AppKit
import Darwin
import Foundation

@main
struct OpenZFSMenu {
    @MainActor static func main() {
        umask(0o077)
        if CommandLine.arguments.dropFirst().first == "--action" {
            do {
                try Request.run(Array(CommandLine.arguments.dropFirst(2)))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(("✗ " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        let app = NSApplication.shared
        let controller = MenuController()
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var jobs: [ObjectIdentifier: () throws -> Void] = [:]
    private var catalog: Catalog?
    private var failure: String?
    private var refreshing = false
    private var cancelTitle: String { word("Abbrechen","Cancel","Annuler","Cancelar") }
    private var nextTitle: String { word("Weiter","Continue","Continuer","Continuar") }
    private var warning: Bool {
        failure != nil || catalog?.rows.contains(where: \.warning) == true || catalog?.pending.isEmpty == false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.autosaveName = "OpenZFS FSKit"
        draw()
        refresh()
        Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func draw() {
        guard let button = item.button else { return }
        let label = warning ? word("OpenZFS – Prüfung erforderlich", "OpenZFS – check required",
                                   "OpenZFS – vérification nécessaire", "OpenZFS – revisar") : "OpenZFS FSKit"
        let busy = catalog?.rows.contains(where: { $0.activity?.active == true }) ?? false
        let symbol = busy ? "arrow.triangle.2.circlepath" : "externaldrive.connected.to.line.below"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ??
            NSImage(systemSymbolName: "externaldrive", accessibilityDescription: label)
        button.imagePosition = warning ? .imageLeading : .imageOnly
        button.attributedTitle = NSAttributedString(string: warning ? " ●" : "", attributes: [
            .foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 13, weight: .bold)])
        button.toolTip = ([label] + (catalog?.rows.map { "\($0.pool) · \($0.status)" } ?? [])).joined(separator:"\n")
        button.setAccessibilityLabel(label)
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            defer { refreshing = false; draw() }
            do {
                catalog = try await Task.detached(priority: .utility) { try Catalog.scan() }.value
                failure = nil
            } catch { failure = error.localizedDescription }
        }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ text: String, _ symbol: String? = nil, enabled: Bool = true,
                     job: (() throws -> Void)? = nil) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: job == nil ? nil : #selector(performJob(_:)), keyEquivalent: "")
        entry.target = self
        entry.isEnabled = enabled && job != nil
        if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if let job { jobs[ObjectIdentifier(entry)] = job }
        menu.addItem(entry)
        return entry
    }

    @objc private func performJob(_ sender: NSMenuItem) {
        guard let job = jobs[ObjectIdentifier(sender)] else { return }
        NSApp.activate()
        do { try job() }
        catch { show("OpenZFS FSKit",error.localizedDescription) }
        refresh()
    }

    private func show(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle:"OK")
        alert.runModal()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        jobs.removeAll()
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "OpenZFS FSKit  ·  RAIDZ1"))
        if let failure {
            add(menu, failure, "exclamationmark.triangle")
        } else if let catalog {
            if catalog.rows.isEmpty {
                add(menu, word("Keine Pools registriert","No registered pools","Aucun pool enregistré","No hay pools registrados"))
            }
            for row in catalog.rows {
                let pending = catalog.pending[row.pool]
                let icon = row.warning || pending != nil ? "exclamationmark.triangle.fill" :
                    (row.mount == nil ? "externaldrive" : "externaldrive.fill")
                let title = pending != nil && row.activity?.active != true ?
                    word("Austausch offen", "Replacement pending", "Remplacement en attente", "Sustitución pendiente") : row.status
                let child = NSMenu()
                child.autoenablesItems = false
                let entry = add(menu, "\(row.pool)   ·   \(title)", icon)
                entry.submenu = child
                entry.isEnabled = true
                populate(child,row,pending)
            }
        } else {
            add(menu, word("Laufwerke werden geprüft …","Checking drives…","Vérification des disques…","Comprobando discos…"))
        }
        menu.addItem(.separator())
        add(menu,word("RAIDZ1-Pool anlegen…","Create RAIDZ1 pool…","Créer un pool RAIDZ1…","Crear pool RAIDZ1…"),"plus.circle") { [weak self] in
            try self?.create()
        }
        add(menu,word("Pool übernehmen…","Register existing pool…","Enregistrer un pool…","Registrar pool existente…"),
            "square.and.arrow.down") { [weak self] in try self?.registerPool() }
        add(menu,word("Aktualisieren","Refresh","Actualiser","Actualizar"),"arrow.clockwise") { [weak self] in self?.refresh() }
        menu.addItem(.separator())
        add(menu,word("OpenZFS öffnen…","Open OpenZFS…","Ouvrir OpenZFS…","Abrir OpenZFS…"),"macwindow") { [weak self] in
            try self?.openHost()
        }
        add(menu,word("Menü beenden","Quit menu","Quitter le menu","Salir del menú"),"power") {
            NSApp.terminate(nil)
        }
    }

    private func openHost() throws {
        let tools = Tools.installed
        try tools.verify()
        let workspace = NSWorkspace.shared
        let host = workspace.runningApplications.first {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == tools.host.path
        }
        // Check the mount table again when the action is invoked. The menu
        // snapshot can predate a mount or an in-progress authorization.
        let mounts = try? Mounted.all()
        let busy = catalog == nil || failure != nil || catalog?.rows.contains(where: {
            $0.activity?.active == true ||
            (try? Catalog.read(Catalog.statusFile($0.pool), as: Activity.self))?.active == true
        }) == true
        switch HostAction.choose(running: host != nil, mounted: mounts.map { !$0.isEmpty }, busy: busy) {
        case .activate:
            // Opening the URL of an already running host can cause PlugInKit
            // to terminate the very extension that services its volumes.
            if let host {
                NSApp.yieldActivation(to: host)
                if host.activate(from: .current, options: [.activateAllWindows]) { return }
            }
        case .launch:
            let config = NSWorkspace.OpenConfiguration()
            config.allowsRunningApplicationSubstitution = false
            workspace.openApplication(at: tools.host, configuration: config)
            return
        case .overview:
            break
        }
        let volumes = (mounts ?? []).map { "\($0.pool)   ·   \($0.path)" }
        let hint = word("Verwalte deine Pools über das Menüleistensymbol. Das App-Fenster kannst du nach dem Auswerfen öffnen.",
                        "Manage pools from the menu bar. You can open the app window after ejecting the volumes.",
                        "Gérez les pools depuis la barre des menus. Vous pourrez ouvrir la fenêtre après l’éjection des volumes.",
                        "Gestiona los pools desde la barra de menús. Podrás abrir la ventana tras expulsar los volúmenes.")
        show("OpenZFS FSKit", (volumes + [hint]).joined(separator: "\n\n"))
    }

    private func populate(_ sub: NSMenu, _ row: Row, _ pending: Pending?) {
        let name = row.pool
        if let volume = row.mount {
            add(sub,word("Im Finder öffnen","Open in Finder","Afficher dans le Finder","Abrir en Finder"),"folder") {
                try Tools.installed.verify()
                Tools.installed.refreshFinder(volume)
                guard try Mounted.all().contains(volume) else { throw PoolFailure("Mount changed") }
                NSWorkspace.shared.open(URL(fileURLWithPath: volume.path))
            }
            add(sub,word("Auswerfen…","Eject…","Éjecter…","Expulsar…"),"eject") { [weak self] in
                try volume.eject()
                self?.show(name,word("Warte auf den erfolgreichen Export im Terminal, bevor du das Gehäuse trennst.",
                    "Wait for a successful export in Terminal before disconnecting.",
                    "Attendez la confirmation de l’export dans Terminal avant de débrancher le boîtier.",
                    "Espera a que Terminal confirme la exportación antes de desconectar."))
            }
        }
        guard let record = row.record else { return }
        let idle = row.mount == nil && row.activity?.active != true && !row.mismatch
        let all = idle && row.missing.isEmpty && pending == nil
        if row.mount == nil {
            add(sub,word("Verbinden…","Mount…","Monter…","Montar…"),"externaldrive.badge.plus",enabled:all) {
                try Request.launch(["mount",name])
            }
        }
        add(sub,word("Details und Laufwerke…","Details and drives…","Détails et disques…","Detalles y discos…"),
            "info.circle") { [weak self] in
            let members = record.members.enumerated().map { index, id in
                "\(index + 1)  \(row.missing.contains(id) ? "⚠ " : "")\(id)"
            }.joined(separator:"\n")
            self?.show("\(name) · \(row.status)", "RAIDZ1  ·  GUID \(record.guid)\n\(row.mount?.path ?? "")\n\n\(members)")
        }
        sub.addItem(.separator())
        add(sub,word("Status prüfen…","Check status…","Vérifier l’état…","Comprobar estado…"),
            "checkmark.shield",enabled:all) { try Request.launch(["status",name]) }
        add(sub,word("Daten prüfen (Scrub)…","Scrub pool…","Vérifier les données (scrub)…","Verificar datos (scrub)…"),
            "stethoscope",enabled:all) { try Request.launch(["scrub",name]) }
        add(sub,word("Snapshot anlegen…","Create snapshot…","Créer un instantané…","Crear instantánea…"),
            "camera",enabled:all) { [weak self] in
            if let label = self?.input("Snapshot · \(name)", "Snapshot", initial:"snapshot-\(Int(Date().timeIntervalSince1970))") {
                try Request.launch(["snapshot",name,label])
            }
        }
        if let pending {
            let pair = [pending.original.members[pending.slot],pending.target.members[pending.slot]]
            add(sub,word("Wiederaufbau abschließen…","Finalize replacement…","Finaliser le remplacement…","Finalizar sustitución…"),
                "checkmark.circle",enabled:idle) {
                try Request.launch(["finalize",name] + pair)
            }
        }
        add(sub,word("Ersatz-SSD wiederaufbauen…","Rebuild on replacement SSD…","Reconstruire sur un SSD de remplacement…",
                     "Reconstruir en un SSD de repuesto…"),"arrow.triangle.2.circlepath",enabled:idle && row.missing.count == 1) { [weak self] in
                try self?.replace(row, record, pending)
        }
        if row.mount != nil {
            add(sub,word("Für Wartung zuerst auswerfen","Eject before maintenance","Éjecter avant la maintenance","Expulsar antes del mantenimiento"))
        }
        sub.addItem(.separator())
        add(sub,word("Pool löschen…","Destroy pool…","Détruire le pool…","Eliminar pool…"),"trash",enabled:all) { [weak self] in
            let message = word("Alle Daten und Snapshots dieses Pools gehen verloren. Die Partitionstabellen bleiben erhalten.",
                               "All data and snapshots in this pool will be lost. Partition tables are preserved.",
                               "Les données et instantanés de ce pool seront perdus. Les tables de partition seront conservées.",
                               "Se perderán todos los datos y las instantáneas de este pool. Se conservan las tablas de particiones.")
            if self?.confirm(name,message + "\n\nGUID \(record.guid)\n" + record.members.joined(separator:"\n")) == true {
                try Request.launch(["destroy",name,record.guid])
            }
        }
    }

    private func input(_ title: String, _ detail: String, initial: String = "", danger: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x:0,y:0,width:385,height:26))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if danger {
            alert.alertStyle = .critical
            alert.addButton(withTitle:cancelTitle)
            alert.addButton(withTitle:word("Bestätigen","Confirm","Confirmer","Confirmar")).hasDestructiveAction = true
        } else {
            alert.addButton(withTitle:nextTitle)
            alert.addButton(withTitle:cancelTitle)
        }
        guard alert.runModal() == (danger ? .alertSecondButtonReturn : .alertFirstButtonReturn) else { return nil }
        return field.stringValue
    }

    private func confirm(_ pool: String, _ text: String) -> Bool {
        let prompt = word("Gib zur Bestätigung den Poolnamen ein.", "Type the pool name to confirm.",
                          "Saisissez le nom du pool pour confirmer.", "Escribe el nombre del pool para confirmar.")
        return input(pool, text + "\n\n" + prompt,danger:true) == pool
    }

    private var noCandidate: String {
        word("Benötigt werden freie TerraMaster-SSDs mit je einer leeren GPT-Partition vom Typ ZFS. Prüfe die Verkabelung und die Partitionsgröße. Es wird nichts formatiert.",
             "Use available TerraMaster SSDs with one empty GPT ZFS partition each. Check the connections and partition size. No drives will be formatted.",
             "Chaque SSD TerraMaster doit avoir une partition GPT ZFS vide. Vérifiez la connexion et la taille. Aucun disque ne sera formaté.",
             "Cada SSD TerraMaster requiere una partición GPT ZFS vacía. Comprueba las conexiones y el tamaño. No se formateará ningún disco.")
    }

    private func choose(_ title: String, from options: [Partition], count: Int) throws -> [Partition]? {
        guard options.count >= count else { throw PoolFailure(noCandidate) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = word("Wähle genau \(count). Kontrolliere Gerät und Partitions-UUID.",
                                     "Select exactly \(count). Check the device and partition UUID.",
                                     "Sélectionnez exactement \(count). Vérifiez le disque et l’UUID de partition.",
                                     "Selecciona exactamente \(count). Comprueba el disco y el UUID de partición.")
        let boxes = options.map { NSButton(checkboxWithTitle: $0.description,target:nil,action:nil) }
        let stack = NSStackView(views:boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        let button = alert.addButton(withTitle:nextTitle)
        alert.addButton(withTitle:cancelTitle)
        button.isEnabled = false
        let timer = Timer(timeInterval:0.1,repeats:true) { _ in
            MainActor.assumeIsolated { button.isEnabled = boxes.filter { $0.state == .on }.count == count }
        }
        RunLoop.main.add(timer, forMode:.modalPanel)
        defer { timer.invalidate() }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let selection = zip(boxes, options).compactMap { $0.state == .on ? $1 : nil }
        guard selection.count == count && Set(selection.map(\.parent)).count == count else { throw PoolFailure(noCandidate) }
        return selection
    }

    private func create() throws {
        let title = word("RAIDZ1-Pool anlegen","Create RAIDZ1 pool","Créer un pool RAIDZ1","Crear pool RAIDZ1")
        guard let name = input(title,word("Poolname","Pool name","Nom du pool","Nombre del pool")) else { return }
        guard nameOK(name) else { throw PoolFailure("A–Z, a–z, 0–9, . _ - (1–63)") }
        let current = try Catalog.scan(choose:true)
        guard !current.rows.contains(where: { $0.pool == name || $0.mismatch || ($0.record == nil && !$0.unregistered) }) else {
            throw PoolFailure(word("Registrierung prüfen.","Check registration.","Vérifiez l’enregistrement.","Revisa el registro."))
        }
        guard let drives = try choose(title,from:current.options,count:4) else { return }
        let message = word("Die vier gewählten Partitionen werden initialisiert. Vorhandene Daten können verloren gehen.",
                           "The four selected partitions will be initialized. Existing data may be lost.",
                           "Les quatre partitions seront initialisées. Les données existantes risquent d’être perdues.",
                           "Se inicializarán las cuatro particiones. Se pueden perder los datos existentes.")
        if confirm(name, message + "\n\n" + drives.map(\.description).joined(separator:"\n")) {
            try Request.launch(["create",name] + drives.map(\.uuid))
        }
    }

    private func replace(_ row: Row, _ record: PoolRecord, _ pending: Pending?) throws {
        guard row.missing.count == 1, let old = row.missing.first, let i = record.members.firstIndex(of:old) else { return }
        let current = try Catalog.scan(choose:true)
        guard current.rows.contains(where: { $0.record == record && $0.mount == nil && $0.missing == [old] }) else {
            throw PoolFailure(noCandidate)
        }
        let new: String
        if let pending {
            new = pending.target.members[pending.slot]
        } else {
            let options = current.options.filter { $0.size >= record.sizes[i] }
            guard let selected = try choose("\(row.pool) · SSD \(i+1)",from:options,count:1) else { return }
            new = selected[0].uuid
        }
        let message = word("Die neue Partition wird nach erfolgreicher Prüfung überschrieben. Während des Wiederaufbaus weder Terminal schließen noch das Gehäuse trennen.",
                           "The new partition will be overwritten after checks pass. Keep Terminal open and the enclosure connected during rebuild.",
                           "La nouvelle partition sera écrasée après vérification. Gardez Terminal ouvert et le boîtier branché pendant la reconstruction.",
                           "Se sobrescribirá la nueva partición tras verificarla. Mantén Terminal abierto y la caja conectada durante la reconstrucción.")
        let alert = NSAlert()
        alert.messageText = "\(row.pool) · SSD \(i+1)"
        alert.informativeText = "\(old)\n→ \(new)\n\n" + message
        alert.addButton(withTitle: cancelTitle)
        alert.addButton(withTitle: word("Nur prüfen","Check only","Vérifier seulement","Solo comprobar"))
        alert.addButton(withTitle: word("Wiederaufbauen…","Rebuild…","Reconstruire…","Reconstruir…"))
        switch alert.runModal() {
        case .alertSecondButtonReturn: try Request.launch(["plan",row.pool,old,new])
        case .alertThirdButtonReturn:
            if confirm(row.pool, "\(old)\n→ \(new)\n\n" + message) {
                try Request.launch(["replace",row.pool,old,new])
            }
        default: break
        }
    }

    private func registerPool() throws {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.json]
        dialog.allowsMultipleSelection = false
        dialog.canChooseDirectories = false
        dialog.resolvesAliases = false
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw PoolFailure("pool.json") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              (1...16384).contains(st.st_size),
              let data = try file.read(upToCount: 16385), data.count == st.st_size else {
            throw PoolFailure("pool.json")
        }
        let parsed = try JSONDecoder().decode(PoolRecord.self,from:data)
        let record = try parsed.checked(parsed.pool)
        let alert = NSAlert()
        alert.messageText = record.pool
        alert.informativeText = "RAIDZ1  ·  GUID \(record.guid)\n\n" + record.members.joined(separator:"\n")
        alert.addButton(withTitle:word("Übernehmen","Register","Enregistrer","Registrar"))
        alert.addButton(withTitle:cancelTitle)
        if alert.runModal() == .alertFirstButtonReturn {
            try Request.launch(["register-config",record.pool,url.path])
        }
    }
}
