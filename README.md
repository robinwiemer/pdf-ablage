# PDF-Ablage

Native macOS-App für eine bessere PDF-Ansicht in bestehenden Finder- und OneDrive-Ordnern. SwiftUI/AppKit, PDFKit, lokale Vision-OCR und SQLite-FTS5; Sparkle 2 für signierte Programmupdates aus einem privaten GitHub-Repository. Die PDF-Verarbeitung bleibt lokal; es gibt keine eigene Cloud-Synchronisierung.

## Starten

Die fertige App liegt unter **`dist/PDF-Ablage.app`**. Zum Installieren **`dist/PDF-Ablage-Mac.zip`** entpacken und die App in **Programme** ziehen. Eine bereits laufende Vorgängerversion vorher beenden. Anschließend die neue App öffnen und **Ordner öffnen** wählen. Mehrere Ordner können gleichzeitig geöffnet bleiben. Die App speichert die Ordnerliste und die Auswahl für den nächsten Start.

Das erzeugte Paket ist für Apple Silicon gebaut, benötigt mindestens macOS 14 und ist lokal/ad hoc signiert. Eine Developer-ID-Notarisierung ist nicht enthalten. Zum eigenen Bauen reichen die Apple Command Line Tools mit Swift; vollständiges Xcode ist nicht erforderlich.

## Private Programmupdates ab Version 0.3.0

Die App prüft beim Start und danach alle vier Stunden nach einer neuen fertigen GitHub-Version. Der Schalter **PDF-Ablage → Automatisch nach Updates suchen** kann diese Prüfung abschalten. **Nach Updates suchen …** prüft jederzeit manuell. Bei einer neuen Version erscheint das Installationsfenster; die App lädt das Paket, prüft dessen Signatur, installiert es und startet neu. Vor dem Neustart wird der Arbeitsbereich gespeichert. Quellcode und Downloads können vollständig privat bleiben.

Die Version mit eingebautem Updater muss auf jedem Mac zunächst einmal manuell installiert werden. Ältere Versionen bis 0.2.2 haben noch keine Update-Funktion. Die bisherige Voraussetzung bleibt: Apple Silicon und macOS 14 oder neuer. Ein kostenpflichtiges Apple-Entwicklerkonto ist für diesen privaten Ablauf nicht eingerichtet; beim ersten Start kann macOS die Freigabe unter **Systemeinstellungen → Datenschutz & Sicherheit → Dennoch öffnen** verlangen.

Version **0.3.1** korrigiert den Abruf privater GitHub-Feeds. Version 0.3.0 muss dafür einmal manuell ersetzt werden; danach bleibt die Signaturprüfung vollständig aktiv.

### GitHub einmalig einrichten

1. Dieses Verzeichnis in **GitHub Desktop** öffnen; es ist bereits ein lokales Git-Repository. Die Dateien committen und **Publish repository** wählen. Konto: `robinwiemer`, Name: `pdf-ablage`, **Keep this code private** eingeschaltet lassen. Der vorbereitete Update-Kanal ist `robinwiemer/pdf-ablage`. `.build/`, `dist/` und private Schlüsseldateien werden nicht in Git aufgenommen.
2. Für den Mac, der neue Versionen veröffentlicht, auf GitHub einen **fine-grained personal access token** erstellen: Resource owner `robinwiemer`, **Only select repositories → pdf-ablage**, **Repository permissions → Contents → Read and write**. Das Veröffentlichungsskript verwendet eine bestehende GitHub-CLI-Anmeldung oder den für dieses Projekt im Schlüsselbund gespeicherten App-Zugang (auf dem Veröffentlichungs-Mac mit Contents: Read and write). Andernfalls wird der Token verdeckt abgefragt und vom Skript nicht gespeichert. Einen Ablaufzeitpunkt passend zur gewünschten Nutzung wählen; bei Ablauf muss ein neuer Token erstellt werden.
3. **Neue-Version.command** doppelklicken. Für die erste Veröffentlichung `0.3.0` verwenden. Das Skript baut und signiert lokal, lässt den Quellstand in GitHub Desktop committen und hochladen und veröffentlicht anschließend das private Release. Falls ein GitHub-Token abgefragt wird, diesen ausschließlich in das lokale Terminal eingeben. Beim ersten Signieren die macOS-Schlüsselbundabfrage für `sign_update` beziehungsweise `generate_appcast` erlauben.
4. Auf jedem Mac in der App **PDF-Ablage → GitHub für Updates verbinden …** wählen. Der Link öffnet die Erstellung eines passenden Tokens. Für Macs, die nur Updates laden, genügt **Contents → Read** für dieses eine Repository. Den Token in das geschützte Eingabefeld einfügen und verbinden. Er wird im macOS-Schlüsselbund dieses Macs gespeichert und weder in den Programmcode noch in die Ordnerdateien geschrieben. Die Verbindung lässt sich dort auch trennen oder erneuern. GitHub Desktop allein meldet die PDF-App nicht an.

Neue Versionen werden bewusst als **GitHub Release** veröffentlicht. Ein Commit oder Push alleine verteilt noch kein Update. Entwürfe und Vorabversionen werden nicht installiert. Der Publisher lädt zuerst das ZIP in einen privaten Release-Entwurf, erzeugt den Feed mit der authentifizierten GitHub-Asset-Adresse, signiert ihn erneut und veröffentlicht erst dann das vollständige Release. Bereits veröffentlichte Versionen werden nicht überschrieben.

### Neue Version veröffentlichen

**Neue-Version.command** führt durch den Ablauf. Alternativ im Terminal:

```sh
./scripts/release.sh 0.3.1           # App bauen, Buildnummer erhöhen, ZIP signieren
# Änderungen in GitHub Desktop committen und Push origin ausführen
./scripts/release.sh 0.3.1 --publish # privates Release vollständig veröffentlichen
```

Die Versionsnummer muss steigen; eine neue Versionsnummer erhöht auch die interne Buildnummer. Zum Veröffentlichen müssen der lokale Git-Stand und der Hauptzweig `main` auf GitHub übereinstimmen. Der Publisher bricht bei einem öffentlichen Repository ab. Zum Veröffentlichen wird Python 3 mit der Standardbibliothek benötigt; GitHub CLI ist nicht erforderlich. Der optionale Umgebungswert `PDF_ABLAGE_GITHUB_TOKEN` wird nur während des jeweiligen Prozesses verwendet.

Der private Update-Signierschlüssel liegt unter dem Konto `de.robinwiemer.pdfablage` im macOS-Schlüsselbund des ursprünglichen Macs. Er bleibt dort; `Resources/Updates.json` enthält nur den öffentlichen Prüfschlüssel, das Repository und den Kontonamen. Neue Versionen deshalb auf diesem Mac signieren und den Schlüsselbund im normalen Mac-Backup sichern. Andere Macs benötigen zum Installieren nur ihren GitHub-Zugang. Da die App lokal/ad hoc signiert wird, kann macOS nach dem Austausch einer Version den Zugriff auf den gespeicherten GitHub-Zugang erneut bestätigen lassen.

GitHub erhält bei einer Prüfung die technisch nötigen Anfragen zu Repository und Release. PDF-Dateien, OCR-Texte und Suchindex werden nicht an GitHub übertragen. Der Updater verwendet HTTPS, prüft den signierten Feed und die Paket-Signatur vor dem Entpacken und bewahrt keine GitHub-Zugangsschlüssel in Git oder Konfigurationsdateien auf.

### Update-Prüfungen

```sh
python3 scripts/update-smoke.py    # vorher ./scripts/build-app.sh ausführen
```

Die Prüfung erzeugt ausschließlich künstliche, sandboxgeschützte Test-Apps unter `.build/qa/`. Sie prüft authentifizierten Download, Weiterleitungen ohne Weitergabe des Zugangsschlüssels an den anderen Host, tatsächlichen Austausch der App und Neustart, „bereits aktuell“ sowie Ablehnung manipulierter Feeds und Pakete. Die Test-Signierschlüssel sind unabhängig vom echten Schlüssel und werden danach gelöscht. Sie verändert weder die produktive App noch vorhandene PDFs. Die Kernprüfungen simulieren zusätzlich private GitHub-Antworten, fehlende Berechtigungen, abgelaufene Tokens, unvollständige Releases und fehlendes Internet.

## Arbeiten mit Dateien

- Links: geöffnete Ordner und Unterordner. Mitte: PDFs im ausgewählten Ordner. Rechts: PDF-Anzeige mit Seitennavigation, Zoom, Textauswahl und Drucken.
- **Finder-Ordner in die linke Leiste ziehen:** öffnet einen oder mehrere Ordner als zusätzliche Stammordner. Das funktioniert auch über vorhandenen Einträgen. Die Ordner bleiben an ihrem Ort und nach einem App-Neustart geöffnet; doppelte Einträge werden vermieden.
- **Ordner innerhalb der linken Leiste ziehen:** den Namen oder das Symbol auf den gewünschten Zielordner ziehen und dort loslassen. Der Ordner wird samt Unterordnern und allen Dateien tatsächlich im Finder/OneDrive verschoben. Das funktioniert auch zwischen verschiedenen geöffneten Stammordnern. Die App klappt den Zielpfad anschließend auf und wählt den verschobenen Ordner aus. Geöffnete Unterordner, Dokumentauswahl, Datumseinstellungen und vorhandene Suchtexte folgen dem neuen Ort.
- Ein zuvor separat geöffneter Hauptordner erscheint nach dem Verschieben im Zielbaum; sein zusätzlicher Eintrag auf der obersten Ebene entfällt. Beispiel: `2026/Media Markt/Glienicke Nordbahn` lässt sich zu `2026/Glienicke Nordbahn` umordnen. Auch drei separat geöffnete Ordner `2026`, `Media Markt` und `Glienicke Nordbahn` lassen sich so zusammenordnen. Ist der Ordner bereits direkt im Ziel enthalten, wird nur der zusätzliche Haupteintrag entfernt.
- Ein bereits vorhandener gleichnamiger Zielordner bleibt erhalten; der verschobene Ordner erhält einen Zusatz wie `Projekt (2)`. Ordner werden nicht zusammengeführt. Ein Verschieben in sich selbst oder einen eigenen Unterordner ist gesperrt. Ein Abwurf im freien Bereich verschiebt keine internen Ordner.
- **Externe PDFs hineinziehen:** kopiert sie in den hervorgehobenen Ordner oder den aktuell ausgewählten Ordner. Das Original bleibt erhalten.
- **PDFs innerhalb der App ziehen:** verschiebt sie in den Zielordner. Alternativ das Kontextmenü „Verschieben …“ benutzen.
- Gleiche Namen beim Kopieren oder Verschieben bekommen Zusätze wie `Rechnung (2).pdf`. Umbenennen überschreibt keine vorhandene Datei.
- Neue Ordner entstehen direkt in der vorhandenen Ablage. Änderungen durch Finder oder OneDrive werden beobachtet; beim Aktivieren der App wird zusätzlich abgeglichen.
- **Ordner schließen** entfernt nur den Verweis aus der App. Es löscht keine Dateien.
- Nicht erreichbare Ordner bleiben in der Seitenleiste. Das Kontextmenü bietet „Ordner erneut zuordnen …“.

## Dokumentdatum und Sortierung

Das Pfeilmenü über der mittleren Liste stellt **Dokumentdatum**, **Dateiname** oder **Änderungsdatum** sowie die Reihenfolge ein. Standard ist „Dokumentdatum · Neueste zuerst“. PDFs ohne Dokumentdatum stehen bei dieser Sortierung immer am Ende. Gleiche Datumswerte werden nach Dateinamen sortiert.

Ein Datum am Anfang des Dateinamens wird in den Formen `21.06.2026 - Betreff.pdf` und `2026-06-21 - Betreff.pdf` erkannt und auf Kalendergültigkeit geprüft. Ein bereits im PDF gespeichertes Dokumentdatum hat Vorrang. Das Dokumentdatum ist unabhängig vom Erstellungs- und Änderungsdatum des Dateisystems.

- **Neue PDFs hineinziehen:** das erkannte Datum wird automatisch in die Zielkopie geschrieben. Die Quelldatei bleibt unverändert. Ein bereits gespeichertes Dokumentdatum wird übernommen.
- **Bestehenden Ordner öffnen:** Datumswerte werden gelesen oder aus Dateinamen erkannt; vorhandene PDFs werden dabei nicht umgeschrieben.
- **Bestehende PDFs ergänzen:** im Pfeilmenü „Dokumentdaten in PDFs speichern …“ wählen. Vor dem Start werden die Anzahl und erforderliche Downloads angezeigt. Unterordner sind zunächst ausgeschlossen. Die Verarbeitung ist abbrechbar; Hinweise zu übersprungenen Dateien erscheinen im Ergebnis.
- **Datum korrigieren oder ergänzen:** Rechtsklick auf ein PDF → „Dokumentdatum ändern …“. Das Kalenderdatum wird im PDF gespeichert und gilt auch bei einem späteren Umbenennen.

Das Datum steht als ISO-Wert, zum Beispiel `2026-06-21`, im eigenen PDF-Metadatenfeld `PDFAblageDocumentDate`. Finder-Tags werden dafür nicht verwendet. Pro betroffenem Ordner liegt außerdem die kleine Datei **`PDF-Ablage.json`**. Sie speichert dessen Sortiereinstellung und eine Datumsliste nach Dateiname. Über OneDrive übertragen, ermöglicht diese Liste dieselbe Sortierung auf einem neuen Mac, auch solange PDF-Inhalte noch online liegen. Sobald eine Datei lokal vorliegt, wird ihr gespeichertes Datum geprüft. Die JSON-Datei sollte zusammen mit dem Ordner erhalten bleiben.

Beim Umbenennen und Verschieben in der App wird die Datumsliste angepasst. Nur aus dem Namen erkannte Daten werden nach einem Umbenennen neu ermittelt. Vorhandene, kompatible Zusatzfelder in der Ordnerdatei bleiben erhalten. Eine fremde, beschädigte oder unbekannte Version wird nicht überschrieben. Kann die Sortiereinstellung nicht im Ordner gespeichert werden, bleibt sie auf diesem Mac wirksam und die App zeigt einen Hinweis mit Wiederholungsmöglichkeit.

Verschlüsselte, signierte, schreibgeschützte und als PDF/A erkannte Dateien werden nicht umgeschrieben. Vor dem Ersetzen anderer PDFs prüft die App unter anderem Seitenansichten, Text, Kommentare, Gliederung, eingebettete Anhänge und vorhandene Metadaten. Schlägt die Prüfung fehl, bleibt das PDF unverändert; beim Import wird die unveränderte Kopie mit einem Hinweis abgelegt. Das Datum aus dem Dateinamen bleibt weiterhin für die Sortierung nutzbar.

## Inhaltssuche und OneDrive

`⌘F` sucht nach Dateinamen und PDF-Inhalten. Der gewählte Ordner und seine Unterordner bilden den Standard-Suchbereich. Während einer Suche lässt sich auf alle geöffneten Ordner umschalten. Inhaltstreffer nennen die Seite und öffnen sie direkt. Bis zu 1.000 Dokumente mit Inhaltstreffern werden angezeigt; Dateinamentreffer kommen hinzu.

Lokale PDFs werden automatisch indexiert. Vorhandener Text wird übernommen; Seiten ohne Text werden lokal mit Vision in Deutsch und Englisch erkannt. Die Erkennung schreibt ausschließlich in den lokalen Suchindex und verändert die PDFs nicht.

Die App erkennt macOS-File-Provider-Platzhalter über Dateimetadaten. Online-Dateien werden weder für Hintergrundvorschauen noch für die automatische Indexierung absichtlich geladen. Ein Online-PDF wird erst durch ausdrückliche Auswahl geöffnet. „Ordner vollständig indexieren“ lädt benötigte Dateien im Suchbereich und wiederholt fehlgeschlagene Erkennungen. Das kann Datenverkehr und lokalen Speicher beanspruchen. Der Fortschritt ist sichtbar und abbrechbar; ein bereits laufender OCR-Seitenschritt kann noch zu Ende laufen.

Die Anzeige unten erklärt, wie viele PDFs bereits durchsuchbar sind. Ein unvollständiger Index bedeutet, dass die Inhaltssuche noch keine vollständige Abdeckung hat. Fehler bei beschädigten oder passwortgeschützten PDFs lassen sich dort anzeigen. Passwortgeschützte PDFs können zum Lesen entsperrt werden; Passwörter werden nicht gespeichert oder für die Hintergrundindexierung verwendet. macOS kann eine bereits begonnene Dateibereitstellung nach einem Abbruch noch abschließen.

Synchronisierung, Zugriffsrechte und Freigaben bleiben Aufgabe der vorhandenen OneDrive-Installation. Die App zeigt keinen eigenen OneDrive-Synchronisierungsstatus an und löst keine Synchronisierung über eine OneDrive-API aus. PDF-Kommentare und Seitenbearbeitung sind nicht Teil dieser Version.

## Lokale Daten

Das signierte App-Paket verwendet die macOS App Sandbox. Zugriff auf externe Ordner wird über die System-Dateiauswahl und Security-Scoped Bookmarks erteilt. Einstellungen und Volltextindex liegen im App-Container unter:

```text
~/Library/Containers/de.robinwiemer.pdfablage/Data/Library/Application Support/PDF-Ablage/
```

Die Suchdatenbank bleibt ausschließlich lokal. Die kleine `PDF-Ablage.json` enthält die übertragbaren Ordner- und Datumsangaben, keine Suchinhalte oder OCR-Texte. Symbolische Links und versteckte Inhalte werden beim Durchsuchen übersprungen.

## Tastatur

| Aktion | Kürzel |
| --- | --- |
| Ordner öffnen | `⌘O` |
| Unterordner anlegen | `⇧⌘N` |
| Ausgewählten Stammordner schließen | `⇧⌘W` |
| Suchen | `⌘F` |
| PDF verschieben | `⇧⌘M` |
| PDF im Finder zeigen | `⇧⌘R` |
| Ordner aktualisieren | `⌘R` |
| PDF drucken | `⌘P` |

## Bauen und prüfen

```sh
./scripts/build-app.sh         # Release-App und PDF-Ablage-Mac.zip unter dist/
./scripts/test.sh              # Eigenständige Kernprüfungen, ohne XCTest-Abhängigkeit
./scripts/ui-smoke.sh          # Laufende App mit ausschließlich künstlichen Testdateien
./scripts/ui-smoke.sh --clicks-only  # Gezielte Maus-/Tastaturprüfung der PDF-Zeilen
./scripts/ui-smoke.sh --folders-only  # Ordner-Drops, Unterordner und gespeicherte Lesezeichen
./scripts/ui-smoke.sh --dates-only  # Datumssortierung, Import, Kalender und Sammelverarbeitung
./scripts/ui-smoke.sh --moves-only  # Ordner verschieben, Pfade, Suchindex und gespeicherte Verweise
./scripts/ui-smoke.sh --hierarchy-only  # Native Ordnerauswahl und zeilenbezogene AppKit-Drops
```

Der Build erstellt und signiert zunächst ein separates App-Paket und tauscht anschließend die fertigen Verzeichnisse atomar aus. Eine laufende ausführbare Datei wird dabei nicht überschrieben. Neue Funktionen stehen nach einem Neustart der App zur Verfügung.

Das UI-Prüfskript legt seinen eigenen Bereich unter `.build/qa/` an. Es prüft Finder-Ordner-URLs, mehrere gleichzeitig abgelegte Ordner, Duplikate und gespeicherte Ordner-Lesezeichen. Mit Mausereignissen prüft es die Auswahl über Dateiname, Vorschaubild und freie Zeilenfläche sowie die geladene PDF-Vorschau und Pfeiltastennavigation. Zusätzlich prüft es externe und interne NSItemProvider-Drops, Namenskonflikte, Unterordneranlage, OCR-Suche, mehrere geöffnete Ordner und die Wiederherstellung nach einem Prozessneustart. Dort liegen auch die Screenshots und Protokolle.

Die Kernprüfungen kontrollieren Originalintegrität, Dateioperationen, Pfadgrenzen einschließlich Symlinks, rekursive Erfassung, echte Scan-OCR, Suchbereiche, Indexinvalidierung, Download-Auswahl, Fehlerzustände und gespeicherte Ordnerverweise. Ein zusätzlicher Test erfasst 2.000 PDF-Pfade über Metadaten und prüft den Abbruch einer Erfassung. Die Prüfungen verwenden macOS-Systemdienste und müssen außerhalb einer zusätzlich beschränkten Agent-Ausführungs-Sandbox laufen.

Die Datumsprüfungen kontrollieren Kalendergrenzen, chronologische Reihenfolge, unveränderte Importquellen, den Vorrang gespeicherter Daten, Schutzfälle und den Erhalt des Suchindexes bei Metadatenänderungen. Sie simulieren außerdem einen neuen Mac, auf dem zunächst nur die Ordnerdatei angekommen ist. Der native Oberflächentest prüft den Kalenderdialog, die Sammelverarbeitung mit und ohne Unterordner, lokale Sortierung bei unbekanntem JSON sowie einen kopierten Ordner nach einem Prozessneustart.

Die Ordner-Verschiebeprüfung verwendet ausschließlich künstliche Verzeichnisbäume. Sie prüft vollständige Dateiübernahme einschließlich leerer Ordner und Begleitdateien, Namenskonflikte, Schutz vor ungültigen Zielen, PDF-Auswahl, Datumswerte, Volltextsuche und die neuen Security-Scoped Bookmarks bereits geöffneter Unterordner. Auch das Verschieben eines als Stammordner geöffneten Ordners und die Wiederherstellung nach einem Prozessneustart werden geprüft.

Die Hierarchieprüfung verwendet zusätzlich den sichtbaren nativen `NSOutlineView`: Mausauswahl des Ordnernamens, dessen Drag-Pasteboard und die AppKit-Zielermittlung an der tatsächlichen Zeilenposition. Mit synthetischen `NSDraggingInfo`-Ereignissen wird `Glienicke Nordbahn` direkt in `2026` verschoben, sowohl aus `Media Markt` heraus als auch als separat geöffneter Hauptordner. Sie prüft außerdem den Wegfall doppelter Haupteinträge und native Finder-Ordner-/PDF-Drops. Die Oberfläche verwendet dafür keine verschachtelten SwiftUI-Drop-Flächen mehr.

Das Verhalten mit einem aktiven OneDrive-Konto, echten Online-Platzhaltern, entzogenen Serverrechten und konkurrierenden Änderungen anderer Teammitglieder benötigt einen ergänzenden Praxistest in eurer Umgebung. Die automatischen Prüfungen verändern keine vorhandene OneDrive-Ablage.
