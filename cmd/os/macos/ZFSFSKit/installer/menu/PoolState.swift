// SPDX-License-Identifier: CDDL-1.0
import Foundation
import Darwin

struct PoolFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

func word(_ de: String, _ en: String, _ fr: String, _ es: String) -> String {
    switch InstallLanguage.preferred {
    case .de: de
    case .en: en
    case .fr: fr
    case .es: es
    }
}

func nameOK(_ name: String) -> Bool {
    name.range(of: #"\A[A-Za-z][A-Za-z0-9._-]{0,62}\z"#, options: .regularExpression) != nil &&
        !["mirror", "raidz", "draid", "spare", "log"].contains(name)
}

func capture(_ url: URL, _ args: [String]) throws -> Data {
    let process = Process(), pipe = Pipe()
    process.executableURL = url
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = FileHandle.standardError
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw PoolFailure("\(url.lastPathComponent) (\(process.terminationStatus))")
    }
    return data
}

struct PoolRecord: Codable, Equatable, Sendable {
    let pool: String
    let members: [String]
    let sizes: [Int64]
    let guid: String

    func checked(_ name: String) throws -> Self {
        guard nameOK(name), name == pool, let g = UInt64(guid), g > 0, String(g) == guid,
              members.count == 4, sizes.count == 4, Set(members).count == 4,
              members.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
              sizes.allSatisfy({ $0 >= 67108864 && $0.isMultiple(of: 4096) }) else {
            throw PoolFailure("pool.json")
        }
        return self
    }
}

struct Partition: Sendable, Equatable {
    let uuid: String
    let device: String
    let parent: String
    let size: Int64
    var description: String {
        "\(device)  ·  \(ByteCountFormatter.string(fromByteCount: size, countStyle: .decimal))  ·  \(uuid)"
    }
}

struct Inventory {
    private struct List: Decodable {
        struct Disk: Decodable {
            struct Part: Decodable {
                let DeviceIdentifier: String
                let DiskUUID: String?
                let Size: Int64?
                let Content: String?
                let MountPoint: String?
            }
            let DeviceIdentifier: String
            let Partitions: [Part]?
            let Content: String?
        }
        let AllDisksAndPartitions: [Disk]
    }

    var sizes: [String: Int64] = [:]
    var duplicates = Set<String>()
    var failing = Set<String>()
    var choices: [Partition] = []
    static func scan(choose: Bool = false) throws -> Inventory {
        let tool = URL(fileURLWithPath: "/usr/sbin/diskutil")
        let data = try capture(tool, ["list", "-plist"])
        return try read(data, choose: choose) { parent in
            try capture(tool, ["info", "-plist", parent])
        }
    }

    static func read(_ data: Data, choose: Bool, details: (String) throws -> Data) throws -> Inventory {
        let listing = try PropertyListDecoder().decode(List.self, from: data)
        var inventory = Inventory()
        for disk in listing.AllDisksAndPartitions where disk.Content == "GUID_partition_scheme" {
            let parent = disk.DeviceIdentifier
            guard parent.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else { continue }
            let parts = disk.Partitions ?? []
            for part in parts {
                guard let id = part.DiskUUID.flatMap(UUID.init(uuidString:))?.uuidString else { continue }
                if inventory.sizes[id] != nil { inventory.duplicates.insert(id) }
                let zfs = ["ZFS", "APPLE_ZFS", "6A898CC3-1DD2-11B2-99A6-080020736631"].contains(part.Content?.uppercased() ?? "")
                inventory.sizes[id] = zfs ? (part.Size ?? 0) : 0
                guard zfs, choose, (part.MountPoint ?? "").isEmpty,
                      let size = part.Size, size >= 67108864, size.isMultiple(of: 4096),
                      parts.filter({ $0.Content != "EFI" }).count == 1,
                      part.DeviceIdentifier.range(of: "^\(parent)s[0-9]+$", options: .regularExpression) != nil,
                      let raw = try? details(parent),
                      let meta = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
                      meta["IORegistryEntryName"] as? String == "TerraMas TDAS Media",
                      meta["BusProtocol"] as? String == "USB",
                      meta["SolidState"] as? Bool == true,
                      meta["Internal"] as? Bool == false,
                      meta["VirtualOrPhysical"] as? String == "Physical",
                      meta["Writable"] as? Bool == true else { continue }
                if (meta["SMARTStatus"] as? String)?.lowercased() == "failing" {
                    inventory.failing.insert(id)
                    continue
                }
                inventory.choices.append(Partition(uuid: id, device: part.DeviceIdentifier, parent: parent, size: size))
            }
        }
        inventory.choices.removeAll { inventory.duplicates.contains($0.uuid) }
        return inventory
    }

    func available(excluding used: Set<String>) -> [Partition] {
        choices.filter { !used.contains($0.uuid) }
    }
}

// Reopening the host by URL can replace its Launch Services registration.
// PlugInKit then terminates the extension even if it is serving a volume.
enum HostAction: Equatable {
    case activate, overview, launch

    static func choose(running: Bool, mounted: Bool?, busy: Bool) -> HostAction {
        if running { return .activate }
        return mounted == false && !busy ? .launch : .overview
    }
}

struct Mounted: Equatable, Sendable {
    let pool: String
    let path: String
    let id: [Int32]
    let readOnly: Bool

    static func all() throws -> [Mounted] {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { throw PoolFailure("getmntinfo") }
        defer { free(entries) }
        return UnsafeBufferPointer(start: entries, count: Int(count)).compactMap { v in
            func field<T>(_ value: T) -> String {
                withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            let source = field(v.f_mntfromname)
            let prefix = "zfs://localhost/"
            guard v.f_flags_ext & UInt32(MNT_EXT_FSKIT) != 0, v.f_flags & UInt32(MNT_ROOTFS) == 0,
                  field(v.f_fstypename) == "zfs", source.hasPrefix(prefix) else { return nil }
            let pool = String(source.dropFirst(prefix.count))
            let path = field(v.f_mntonname)
            guard nameOK(pool), path.hasPrefix("/Volumes/"), path.split(separator: "/").count == 2 else { return nil }
            return Mounted(pool: pool, path: path, id: [v.f_fsid.val.0, v.f_fsid.val.1],
                           readOnly: v.f_flags & UInt32(MNT_RDONLY) != 0)
        }
    }

    func eject() throws {
        guard try Self.all().contains(self) else { throw PoolFailure("Mount changed") }
        if Darwin.unmount(path, 0) == 0 { return }
        guard errno == EPERM || errno == EACCES else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard try Self.all().contains(self) else { throw PoolFailure("Mount changed") }
        _ = try capture(URL(fileURLWithPath: "/usr/sbin/diskutil"), ["unmount", path])
    }
}

struct Activity: Codable, Sendable {
    let guid: String
    let operation: String
    let pid: Int32
    let timestamp: Date
    let state: String

    var active: Bool {
        state == "running" && pid > 1 && kill(pid, 0) == 0
    }

    static func parseHealth(_ log: String, record: PoolRecord) -> String? {
        let prefix = "FSKIT_HEALTH \(record.pool) \(record.guid) "
        return log.split(separator: "\n").reversed().first(where: { $0.hasPrefix(prefix) })
            .map { String($0.dropFirst(prefix.count)) }
    }
}

struct Row: Sendable {
    let pool: String
    let record: PoolRecord?
    let mount: Mounted?
    let missing: [String]
    let mismatch: Bool
    let activity: Activity?
    let unregistered: Bool

    var warning: Bool {
        if mismatch || (record == nil && !unregistered) { return true }
        if !missing.isEmpty && (missing.count < 4 || mount != nil) { return true }
        guard let activity else { return false }
        if activity.state == "running" { return !activity.active }
        if activity.state == "ALERT" || activity.state == "failed" { return true }
        return mount != nil && (activity.state == "UNKNOWN" ||
                (activity.operation == "mount" && activity.state == "ONLINE" &&
                 (activity.pid <= 1 || kill(activity.pid, 0) != 0 ||
                    Date().timeIntervalSince(activity.timestamp) > 45)))
    }

    var status: String {
        if mismatch { return word("Laufwerke prüfen", "Check devices", "Vérifier les disques", "Revisar discos") }
        if record == nil && !unregistered { return word("Konfiguration prüfen", "Check configuration", "Vérifier la configuration", "Revisar configuración") }
        if activity?.active == true {
            switch activity?.operation {
            case "replace": return word("SSD wird wiederaufgebaut", "Rebuilding SSD", "Reconstruction du SSD", "Reconstruyendo SSD")
            case "scrub": return word("Datenprüfung läuft", "Scrub in progress", "Vérification en cours", "Verificando datos")
            default: return word("Vorgang läuft", "In progress", "En cours", "En curso")
            }
        }
        if !missing.isEmpty && (missing.count < 4 || mount != nil) {
            return word("\(missing.count) von 4 fehlen", "\(missing.count) of 4 missing", "\(missing.count) sur 4 absents", "Faltan \(missing.count) de 4")
        }
        if warning { return word("Prüfung erforderlich", "Check required", "Vérification nécessaire", "Se necesita revisión") }
        if let mount {
            if mount.readOnly { return word("Nur Lesen", "Read only", "Lecture seule", "Solo lectura") }
            if activity?.state == "ONLINE" { return "ONLINE" }
            return word("Eingehängt", "Mounted", "Monté", "Montado")
        }
        if missing.count == 4 { return word("Getrennt", "Disconnected", "Déconnecté", "Desconectado") }
        return word("Ausgeworfen", "Unmounted", "Démonté", "Desmontado")
    }
}
