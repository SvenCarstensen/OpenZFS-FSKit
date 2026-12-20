# Vorhandenen FSKit-Pool lokal verwenden

Verwende den Wrapper als normaler Benutzer auf macOS. Er benötigt einen
bereits angelegten SSD-Pool sowie die lokal gebauten Programme
`zfs-fskit-pool` und `zfs-fskit-files`. Die Poolanlage und die Ausgabe der
vier Mitgliedsreferenzen beschreibt die [SSD-Anleitung](SSDS.md).

Speichere Poolname und Mitgliedsreferenzen in Slotreihenfolge in
`build/pool.json` im Projektverzeichnis. Die Platzhalter stehen für die
Werte aus der Poolanlage.

```json
{"pool":"POOLNAME","members":["REF1","REF2","REF3","REF4"]}
```

`build` benötigt Modus `0700` und `pool.json` Modus `0600`. Beide müssen
dir gehören und frei von Symlinks und erweiterten ACLs sein. Die Datei
bleibt außerhalb von Git. Entferne eine gesetzte Variable
`ZFS_FSKIT_SOCKET` vor dem Aufruf.

```sh
./scripts/fskit-local.py status
./scripts/fskit-local.py scrub
./scripts/fskit-local.py serve-ro
./scripts/fskit-local.py serve
```

`serve-ro` öffnet den Pool schreibgeschützt. `serve` erlaubt zusätzlich
Uploads. Starte jeweils einen Dienst im Vordergrund. Er verwendet den
Socket `build/s` und lässt sich mit `Ctrl-C` beenden. Beende ihn vor
`status` oder `scrub`.

Verwende in einem zweiten Terminal `ls`, `put SOURCE NAME` und
`get NAME DEST`. `NAME` bezeichnet eine Datei im Wurzelverzeichnis des
Pools. Relative lokale Pfade beziehen sich auf das Aufrufverzeichnis.
Der Dateiclient erstellt neue Zieldateien exklusiv und meldet vorhandene
Ziele als Fehler.

```sh
./scripts/fskit-local.py ls
./scripts/fskit-local.py put './quelle.txt' beispiel.txt
./scripts/fskit-local.py get beispiel.txt './kopie.txt'
```

Der eigenständige Test verwendet simulierte Programme und Konfigurationen
unter `.local-build/`. Bei langen Projektpfaden legt er sein temporäres
Verzeichnis direkt im Projekt an, damit der Socket-Pfad kurz genug bleibt.

```sh
python3 tests/fskit/test_local.py -v
```
