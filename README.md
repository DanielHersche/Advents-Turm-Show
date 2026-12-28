# Turm-Show Adventskerzen – info-beamer-Paket

Stand: 30.11.2026 · mit Synchronisation mehrerer Türme

## Was das Paket macht

- **Kalender:** 1.–24.12.2026. Satz K1 ab Di 1.12., K2 ab So 6.12., K3 ab So 13.12. und K4 ab So 20.12. bis Do 24.12.
- **Zeitfenster pro Tag:** morgens 06:00–08:00, abends 16:45–22:00
- **Ablauf pro Zeitfenster:** Intro einmal, danach läuft der Loop nahtlos bis zum Fensterende, dann das Outro einmal, danach schwarz
- **Beamer:** wird vor Showbeginn aus dem Standby geholt und nach dem Outro wieder in den Standby geschickt, per HDMI-CEC und/oder PJLink über LAN
- **Vier-Ecken-Korrektur:** aus dem Paket «Eckenkorrektur» übernommen, mit Messraster und Prüfraster
- **Synchron auf mehreren Türmen:** Alle Geräte starten Intro, jeden Loop-Durchgang und das Outro auf die Hundertstelsekunde gleichzeitig, ohne dass sie miteinander verbunden sein müssen (siehe unten)

| Zeitpunkt (Beispiel Abend) | Was passiert |
|---|---|
| 16:44:00 | Shutter zu, Beamer einschalten (Vorlauf 60 s). Er wärmt hinter geschlossenem Shutter auf. |
| 16:44:56 | Shutter öffnen (3 s + Wartezeit 1 s vor Start), das Bild ist noch schwarz |
| 16:45:00 | Intro startet exakt um 16:45:00 nach Systemuhr, auf allen Türmen gleichzeitig. Danach der Loop. |
| 22:00:00 | Outro startet |
| 22:00:22 | Shutter zu (Outro-Dauer 20 s + 2 s Reserve) |
| 22:02:00 | Beamer geht in den Standby (Nachlauf 120 s), der Shutter bleibt zu |

## Dateien

| Datei | Zweck |
|---|---|
| `package.json` | Paketangaben, Plattformen pi-4 und pi-5 |
| `node.json` | Einstellungsmaske im Dashboard: Kalender, Filme, Beamer, Geometrie |
| `node.lua` | Wiedergabe: Intro → Loop → Outro, Überblendung, Eckenkorrektur |
| `service` | **ohne Endung!** Python-Dienst mit Kalender und Beamersteuerung (CEC/PJLink) |
| `messraster.png`, `pruefraster.png` | Raster zum Einmessen |
| `empty.png`, `package.png` | Platzhalter und Paketsymbol |

Aufgabenteilung: Nur der Dienst kennt Datum und Uhrzeit. Er meldet dem Node jede Sekunde die Uhrzeit und den Ablaufplan: Satz K1–K4, Start- und Endzeit, Intro- und Loop-Länge und ob der Shutter offen ist. `node.lua` spielt danach ab.

## Synchronisation mehrerer Türme

Die Pis reden nicht miteinander. Jeder rechnet alle Zeitpunkte aus der Systemuhr (NTP) und den Filmlängen:

- **Intro** startet exakt zur Startzeit des Fensters (z. B. 16:45:00.000).
- **Loop-Durchgang k** startet exakt bei Startzeit + Intro-Länge + k × Loop-Länge. Jeder Durchgang ist ein eigener, vorgeladener Film. Damit summieren sich kleine Abweichungen des Videodecoders über den Abend nicht auf.
- **Outro** startet an der ersten Loop-Grenze nach der Endzeit (Loop-Länge > 0) bzw. exakt zur Endzeit mit Überblendung (Loop-Länge 0).
- **Filmlängen** liest der Dienst selbst aus den MP4-/MOV-Dateien und schreibt sie ins Protokoll (`Filmlaenge k1_loop (…): 20.000 s`). Steht dort «unbekannt», wird die eingetragene Loop-Länge verwendet. Ist auch die 0, läuft der Turm **nicht** synchron (Warnung im Protokoll).
- **Verspätet:** Ist der Shutter zur Startzeit noch nicht bestätigt offen, oder startet ein Pi mitten in der Show neu, steigt er am nächsten Loop-Beginn ein, wieder synchron. Das Intro fällt dann aus.
- **Satzwechsel während des Outros** (z. B. Silvester um Mitternacht): Läuft nach dem Outro schon die Show eines anderen Satzes, wird deren Loop vorgeladen und am Ende des Outros nahtlos eingeschnitten. Voraussetzung: Eine Loop-Grenze liegt in den letzten 1,5 s des Outros.
- **Dauerbetrieb und Einmessen:** Der Loop läuft im Raster ab Mitternacht. Der Film beginnt am nächsten Loop-Beginn, ohne Intro. So laufen auch Tests auf beiden Türmen synchron.

Voraussetzungen:
- Alle Setups haben **dieselben Kalenderwerte** und **gleich lange Filme** (Intro und Loop je Satz).
- Beide Pis haben die richtige Zeit über **NTP**. Am besten per Kabel und mit demselben (lokalen) NTP-Server. Ohne korrekte Systemzeit startet keine Show.
- Gemessen in der Simulation: Abweichung zwischen zwei Türmen höchstens ein Bild (≤ 17 ms), auch nach 5 Stunden.

## Einstellungen im Setup

**Betrieb**
- *Betriebsart:* Automatik (Kalender), Dauerbetrieb (Test, der gewählte Satz läuft sofort) oder Beamer immer im Standby
- *Anzeige:* Betrieb oder die Einmess-Modi 1–3. In den Einmess-Modi ist der Beamer immer an.

**Kalender:** Datum als `2026-12-01` oder `1.12.2026`, Zeit als `16:45` oder `21:59:30`. *Erste Show ab* (z. B. `2026-12-01 19:15`): Vorher bleibt alles dunkel. Am Tag der ersten Show beginnt ein angeschnittenes Fenster genau zu dieser Zeit, mit Intro. Ab dem Folgetag gelten die normalen Zeiten. Die Endzeit ist der Zeitpunkt, an dem das Outro beginnt. Soll das Outro um 22:00 **fertig** sein, die Endzeit um die Outro-Länge früher setzen, zum Beispiel `21:59:40` bei 20 s Outro.

**Filme:** Pro Satz Intro, Loop und Outro. Pflicht ist nur der Loop. Fehlt das Intro, wird der Loop eingeblendet. Fehlt das Outro, wird er ausgeblendet. Format wie bisher HEVC.

**Übergänge**
- *Loop-Länge = 0:* Bei Fensterende blendet das Outro sofort über den Loop (Standard 1 s).
- *Loop-Länge > 0* (z. B. 20): Der Loop läuft bis zum Ende seines aktuellen Durchgangs weiter. Dann wird hart ins Outro geschnitten. Das passt, wenn das Outro mit dem letzten Loop-Bild beginnt. Das Outro startet dann bis zu eine Loop-Länge später, deshalb den Nachlauf entsprechend lang wählen. Die tatsächliche Loop-Länge liest der Dienst aus der Videodatei; der eingetragene Wert dient nur als Ersatz, falls die Datei nicht lesbar ist.

**Beamer ein/aus**
- *Vorlauf / Nachlauf* in Sekunden. Der Nachlauf muss länger sein als das Outro, bei Loop-Länge > 0 zusätzlich plus eine Loop-Länge.
- *HDMI-CEC:* Der Dienst sendet `tv on` / `tv off`.
- *PJLink:* IP-Adresse und Passwort des Beamers. Der Dienst fragt alle 30 s den Zustand ab und korrigiert ihn bei Bedarf. So wird ein verpasster Befehl, etwa nach einem Stromunterbruch, nachgeholt.
- Beides gleichzeitig ist möglich und empfohlen, weil es doppelt absichert.

**Shutter (nur mit PJLink)**
- *Shutter über PJLink steuern:* Beim Hochfahren bleibt der Shutter zu (`%1AVMT 31`). Der Film wird erst freigegeben, wenn der Beamer bereit ist (`%1POWR ?` = 1) und der Shutter offen ist (`%1AVMT 30`, bestätigt mit `%1AVMT ?`).
- *Outro-Dauer:* Nur wenn für den Satz ein Outro-Film gesetzt ist: So lange bleibt der Shutter nach Fensterende offen, plus 2 s Reserve. Bei Loop-Länge > 0 kommt eine Loop-Länge dazu. Ohne Outro-Film schliesst der Shutter nach der Ausblendung plus 2 s (Standard 3 s). Danach schliesst der Shutter, und der Beamer geht frühestens 3 s später in den Standby.
- *Wartezeit bis Filmfreigabe:* Pause zwischen Shutter offen und Freigabe (Standard 1 s). Der Shutter öffnet 3 s + Wartezeit vor der Startzeit, damit das Intro pünktlich beginnen kann.
- *Film spätestens nach … s starten:* Sicherheitsnetz. Kann der Shutter nicht bestätigt werden, etwa weil PJLink nicht antwortet, startet der Film trotzdem und im Protokoll steht eine Warnung.
- Am Beamer **[VERSCHLUSS EINSTELLUNGEN] → [BEIM STARTVORGANG] = [GESCHLOSSEN]** setzen. Während des Aufwärmens nimmt der Beamer PJLink-Befehle oft noch nicht an; ohne diese Einstellung kann dann kurz Licht austreten.

## Einstellungen am Panasonic PT-VMZ62 (aus dem Handbuch)

- **[PROJEKTOR EINST.] → [ECO MANAGEMENT] → [BEREITSCHAFTS MODUS] = [NORMAL]**
  - Nur so bleibt das Netzwerk im Standby aktiv und PJLink kann den Beamer wecken.
  - Bei [ECO] ist das Netzwerk aus, und der Beamer braucht ausserdem länger bis zum Bild.
- **HDMI-CEC** unter [PROJEKTOR EINST.] → [HDMI CEC]:
  - [HDMI CEC] = [EIN]
  - [GERÄT → PROJEKTOR] = [EIN-/AUSSCHALTEN]. Damit schaltet der Pi den Beamer ein und aus.
  - [PROJEKTOR → GERÄT] = [INAKTIV], damit der Beamer den Pi nicht mitschaltet.
- **PJLink** (unterstützt Klasse 1 und 2):
  - Zuerst muss ein Administrator-Passwort gesetzt sein, sonst ist die ganze Netzwerkfunktion gesperrt.
  - Dann unter [NETZWERK] → [PJLink] die [PJLink STEUERUNG] auf [EIN] stellen und ein [PJLink-PASSWORT] setzen. Dieses Passwort kommt ins Setup.
  - Der Beamer braucht eine **feste IP-Adresse**, entweder statisch oder als DHCP-Reservierung im Router.
  - Der Beamer muss per LAN im selben Netz wie der Pi hängen, im Gehäuse also über einen kleinen Switch.

## Paket anlegen

1. Neues GitHub-Repository anlegen, zum Beispiel `Turm-Show`, öffentlich. Alle Dateien hochladen. `service` **ohne** Endung hochladen und keine Kopien wie `_2` mithochladen.
2. In info-beamer: Packages → Add package → Create from url, dann die Repository-URL eingeben. Falls die Meldung «master does not exist» erscheint, die ZIP-URL `…/archive/refs/heads/main.zip` verwenden.
3. Aus dem Paket ein Setup anlegen, die zwölf Filme zuweisen und das Setup dem Gerät zuweisen.
4. Prüfen: Unter «Nodes in this package» muss bei *Service* ein Eintrag stehen.

Der bisherige «Kerzen Loop Player» bleibt unverändert und kann parallel weiterlaufen, zum Beispiel am Samsung-Testbildschirm.

## Testen im Herbst

1. **Ablauf:** Betriebsart *Automatik*. Das Datum «K1 ab» auf heute setzen, «Letzter Showtag» ebenfalls auf heute und ein Zeitfenster auf die nächsten 5 Minuten. Beobachten: Einschalten nach dem Vorlauf, Intro, Loop, Outro zur Endzeit, Standby nach dem Nachlauf.
2. **Wochenwechsel:** Für K2 das Datum morgen setzen und am nächsten Tag das Morgenfenster beobachten. Oder schneller: Satz K2 im *Dauerbetrieb* testen.
3. **Standby:** Einmal nur mit CEC testen (PJLink-IP leer), einmal nur mit PJLink (CEC aus). So weiss man, welcher Weg allein funktioniert.
4. **Protokoll:** Im Dashboard unter dem Gerät erscheinen Zeilen `[turm-show] …`, zum Beispiel `2026-12-01 16:45:00 -> Show K1 | Beamer an`.
5. Am Schluss die Kalenderwerte wieder auf Dezember stellen: 2026-12-01 / 06 / 13 / 20, Ende 2026-12-24.

## Offene Punkte / zu prüfen am Gerät

- [ ] `paused = true` und `:start()` beim Vorladen des Loops. Sonst gibt es beim Übergang vom Intro zum Loop eine kleine Lücke.
- [ ] Wie verhält sich `tv off` am Beamer: Geht er in den Standby oder wird nur das Bild schwarz?
- [ ] PJLink-Verbindung vom Pi zum Beamer (IP-Adresse, Passwort, Bereitschaftsmodus NORMAL)
- [ ] Shutter: Hochfahren ohne Lichtaustritt, Öffnen vor dem Intro, Schliessen nach dem Outro, dann Standby
- [ ] Systemzeit nach einem Neustart ohne Internet: Ohne NTP bleibt der Beamer aus, bis die Zeit stimmt.
- [ ] Zwei Pi (Süd- und Westseite): Beide Setups brauchen dieselben Kalenderwerte und gleich lange Filme. Die Eckenwerte sind je Seite eigene.
- [ ] Synchronisation am Gerät: Im Protokoll beider Pis die Zeile «Film freigegeben … Intro … s, Loop … s» vergleichen. Die Längen müssen übereinstimmen.
