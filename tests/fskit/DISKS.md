# Direkte GPT-Partitionen für den FSKit-Testpool

`scripts/fskit-disks.py` wählt vier vorbereitete und ungemountete
GPT-Partitionen für den RAIDZ1-Testpool. ZFS schreibt direkt in diese
Partitionen. Die GPT-Partitionierung ist ein separater Vorbereitungsschritt.
Verwende vier entbehrliche Testpartitionen.

## Auswahl

- Baue auf macOS zuerst `zfs-fskit-disks` und `zfs-fskit-pool` gemäß der
  [Projektanleitung](../../README.md). Starte das Skript mit einem normalen
  Benutzerkonto.
- Jede Partition liegt auf einer eigenen externen USB-SSD, die macOS als
  `TerraMas TDAS Media`, `TDAS` und `SolidState` meldet. Bei unterstütztem
  SMART muss macOS den Zustand als `Verified` melden.
- Der GPT-Typ jeder Partition lautet
  `6A898CC3-1DD2-11B2-99A6-080020736631`. Die Partition muss mindestens
  64 MiB groß und ihre Größe ein Vielfaches von 4 KiB sein. Pro SSD ist
  eine zusätzliche, ungemountete EFI-Partition zulässig. System- und
  Entwicklungslaufwerke, APFS-Stores und belegte Partitionen sind
  ausgeschlossen.
- Gib die vier eindeutigen **GPT-Partitions-UUIDs** aus dem Feld `DiskUUID`
  von `diskutil info -plist` in der gewünschten Reihenfolge an. `plan`
  prüft die Auswahl für einen Schreibbetrieb und zeigt UUID, BSD-Gerät und
  Kapazität an. Es führt ausschließlich Inventarabfragen aus. Speichere die
  Reihenfolge der UUIDs außerhalb des Pools, da sich die BSD-Gerätenamen
  nach dem Neuanschluss ändern können.

## Pool anlegen und betreiben

Ersetze `UUID1` bis `UUID4` durch die vier geprüften GPT-Partitions-UUIDs.
`create --confirm-destroy` autorisiert das Initialisieren dieser vier
Partitionen und kann vorhandene Daten darin überschreiben. Bei physischen
SSDs startet das Skript den Gerätebroker über `/usr/bin/sudo`. Eine
etwaige Passwortabfrage erscheint direkt im Terminal. Der Broker öffnet
die ausgewählten Geräte exklusiv und gibt erhöhte Rechte vor dem Start
des Pooldiensts ab.

```sh
set -- UUID1 UUID2 UUID3 UUID4
./scripts/fskit-disks.py plan tdas_lab "$@"
./scripts/fskit-disks.py create tdas_lab "$@" --confirm-destroy
./scripts/fskit-disks.py status tdas_lab "$@"
./scripts/fskit-disks.py snapshot tdas_lab "$@" vor-test
./scripts/fskit-disks.py scrub tdas_lab "$@"
./scripts/fskit-disks.py serve-ro tdas_lab "$@"
```

`status` und `serve-ro` öffnen die Partitionen im Lesemodus. `serve`
erlaubt Schreibzugriffe. Der Dienst läuft im Vordergrund. Beende ihn mit
`Ctrl-C`, bevor du einen weiteren Poolbefehl ausführst.

Fehlt bei einem bestehenden Pool genau ein Mitglied, kannst du mit
`status` den Zustand prüfen und über `serve-ro` lesend auf die Daten
zugreifen. Setze `-` an die ursprüngliche Position der fehlenden
Partition und gib die drei übrigen GPT-Partitions-UUIDs in ihren
ursprünglichen Positionen an. Jeder andere Befehl erfordert vier
verfügbare Mitglieder. Das Beispiel lässt Mitglied 2 aus.

```sh
./scripts/fskit-disks.py status tdas_lab UUID1 - UUID3 UUID4
./scripts/fskit-disks.py serve-ro tdas_lab UUID1 - UUID3 UUID4
```

Für den Zugriff mit `zfs-fskit-files` können `serve` und `serve-ro` einen
lokalen Unix-Socket öffnen. Der kanonische absolute Pfad darf höchstens
103 Byte lang sein. Sein übergeordnetes Verzeichnis muss existieren, dir
gehören und Modus `0700` haben. Wähle einen freien Socketnamen.

```sh
socket_dir=$(mktemp -d /private/tmp/fskit.XXXXXX)
printf '%s\n' "$socket_dir/s"
./scripts/fskit-disks.py serve tdas_lab "$@" --socket "$socket_dir/s"
```

Setze im zweiten Terminal `ZFS_FSKIT_SOCKET` für `zfs-fskit-files` auf
den ausgegebenen Pfad.

## Virtueller Testbetrieb

Setze `--virtual` vor den Befehl für getrennte HDI-Testimages mit
passenden GPT-Partitionen. Für den Lesezugriff mit einem ausdrücklich
fehlenden Mitglied genügen drei Images. Die Images müssen als lokale
reguläre Dateien vorliegen und mit `hdiutil attach -nomount` verbunden sein.
Die Auswahl gleicht die GPT- und Geräteinformationen aus `diskutil` mit der
Zuordnung in `hdiutil` ab. Der Gerätebroker läuft standardmäßig mit deiner
normalen Benutzerkennung. Falls die Zugriffsrechte der virtuellen Gerätedateien
es erfordern, setze zusätzlich `--sudo` vor den Befehl.

```sh
./scripts/fskit-disks.py --virtual plan tdas_lab "$@"
./scripts/fskit-disks.py --virtual status tdas_lab "$@"
```

## Selektortests

```sh
python3 -B tests/fskit/test_disks.py -v
```

Die Selektortests simulieren die Inventarabfragen und den Gerätebroker.
Die temporären Image-Dateien entstehen unter `.local-build/`. Die
Hardware- und FSKit-Integration erfordern separate Tests.
