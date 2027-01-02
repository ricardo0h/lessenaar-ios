# lessenaar-ios

Lessenaar als iOS-app voor de iPad en de iPhone (via TestFlight), met MIDI via CoreMIDI. Deze app vervangt MIDIWeb Browser als de
plek waar Lessenaar draait. Besluit en overstap: issue #183 in de (privé) repo `piano-practice-tracker`.

Tot het omzetten na 1 dec (#183) staat in de app nog het lees-token, dus Sync, Melden en Afronden schrijven nog niet naar de data-repo.

## Versies

De **versie** zegt wat de schil kan en gaat alleen omhoog in de PR die hem iets nieuws laat kunnen. De **build** is de
hoeveelste run van de CI (`<run>.<poging>`) en loopt vanzelf op. Op het meetscherm staan ze als `0.2 (29.1)`; in de
user agent staat alleen de versie. Besluit: ADR-10 in `piano-practice-tracker`. Nieuwste bovenaan, per versie hooguit
drie punten.

| Versie | Wat de schil erbij kan | Eerste build |
| --- | --- | --- |
| 0.2 | MIDI-uit en de iPhone als tweede apparaat<br>Bladmuziek scannen naar een eigen map<br>Terugval op de laatste goede versie van de site | de eerste na 27.1. Alles in deze rij zat al in 27.1, dat nog 0.1 heette: 0.2 is een hernummering |
| 0.1 | De proef: de site in een WKWebView met MIDI-in via CoreMIDI, en het scherm blijft aan | 5.2 |

Van `main` naar het toestel, in vier stations: 1 op `main` · 2 TestFlight-build (vanzelf) · 3 geïnstalleerd via
TestFlight · 4 getest. Elke build krijgt vanzelf één issue hier: `Testen: schil build <n> (versie <x>)` met hooguit
vijf stappen, of `Schil-build <n> mislukt` als hij niet in TestFlight kwam. Een gelukte build sluit de oudere; de
maandbuild laat een onbeantwoord test-issue van een build met een wijziging open.

## Hoe het werkt

- Een WKWebView laadt de gepubliceerde site `https://ricardo0h.github.io/lessenaar/`. Updates van de app komen dus van
  de site zelf, zonder nieuwe build. De opslag (IndexedDB) is van deze app en hangt aan die URL.
- `Lessenaar/Resources/midi-polyfill.js` geeft de pagina `navigator.requestMIDIAccess`. `MIDIBridge.swift` luistert
  met CoreMIDI naar alle bronnen en geeft de ruwe pakketten door; de polyfill splitst ze in losse berichten, zoals Web MIDI.
  De webapp blijft ongewijzigd.
- Is er een instrument aangesloten (USB of Bluetooth), dan geeft de brug alleen dat door. De netwerksessie van iOS en
  virtuele poorten van andere apps (zoals `MIDIWeb Out`) alleen als er niets anders is.
- **MIDI-uit:** de bestemmingen staan als `MIDIAccess.outputs` in de pagina, met dezelfde voorkeur (een echt instrument
  gaat voor). `output.send(data, timestamp)` en `output.clear()` werken zoals Web MIDI in een browser: `timestamp` in de
  tijd van `performance.now()`, leeg of voorbij is meteen; de brug plant het in met de tijdstempel van CoreMIDI. Sysex
  staat uit. Gaat de pagina weg of de app naar de achtergrond, dan stopt wat nog ingepland stond en gaan alle noten uit.
- **Scherm aan:** `Lessenaar/Resources/wake-lock.js` vervangt `navigator.wakeLock`. Vraagt de pagina een lock (bij het
  openen van de lezer), dan zet de app `isIdleTimerDisabled`; bij loslaten, sluiten van de lezer of naar de achtergrond
  weer uit. Zo werkt het op elke iOS-versie, ook waar de wake lock van WKWebView het scherm niet aan houdt.
- **Bladmuziek scannen:** de documentscanner van iOS (VisionKit) scant een of meer pagina's, de schil maakt er één PDF van
  (A4-breed, JPEG) en opent de bestandskiezer om hem te bewaren, bijvoorbeeld in de NAS-map `bladmuziek` (SMB in
  Bestanden). Daarna kies je hem in Lessenaar zoals elke PDF. De scan gaat niet naar de pagina en niet over het netwerk;
  de tijdelijke kopie in de app gaat na bewaren of stoppen weg (ADR-2: PDF's nooit naar GitHub). De camera vraagt eerst
  toestemming (tekst in `project.yml`, `NSCameraUsageDescription`). Code: `Lessenaar/BladmuziekScanner.swift`.
- **Brug voor de webapp:** `Lessenaar/Resources/schil.js` zet `window.lessenaarSchil` (bevroren, alleen in de schil):
  - `lessenaarSchil.scan({ naam })` → `Promise`. `naam` is optioneel: voorstel voor de bestandsnaam (zonder `.pdf`), dat
    Ricardo nog kan aanpassen.
  - Bewaard: `{ bewaard: true, naam: 'Scan 2026-11-30 14.05.pdf', paginas: 3 }`. Gestopt in de scanner, bij de naam of in
    de bestandskiezer: `{ bewaard: false, paginas }` (geen fout). Afgewezen met een `Error` als er al een scan loopt
    (`'bezig'`) of het niet kan (geen camera, geen toestemming; de reden staat in `message`, in het Nederlands).
  - De webapp toont een knop alleen als `window.lessenaarSchil && typeof window.lessenaarSchil.scan === 'function'`;
    in Safari en MIDIWeb Browser bestaat de brug niet. `tests/scan.test.mjs` bewaakt de vorm.
  - Tot de webapp die knop heeft: meetscherm (drie vingers) → **Bladmuziek scannen**.
- Meetscherm: **houd drie vingers ongeveer een seconde op het scherm**. Het toont de vertraging van het MIDI-pakket in
  iOS tot de app de noot heeft verwerkt (mediaan, p95, max), hoeveel pakketten er gemist zijn, de bronnen, de
  bestemmingen (MIDI-uit), en of het scherm nu aan blijft. De knop **Testnoot** speelt de middelste C kort op elke bestemming.
- **Terugval op de laatste goede versie:** start een versie van de site goed (geladen, opslag open en de zelftest van
  precies die versie zonder rood), dan bewaart de schil die versie (HTML en pdf.js) in `Application Support/Terugval`.
  Eén kopie; de schil haalt de site daarvoor opnieuw op en bewaart alleen als het dezelfde versie is.
  - Laadt de nieuwe versie niet (geen netwerk, een HTTP-fout, het script start niet na 4 s, of na 15 s nog steeds
    "Bibliotheek openen…"/leeg, of na 20 s nog niet geladen), dan zie je "Lessenaar laadt niet" met **Opnieuw proberen**
    en, als er een kopie is, **Vorige versie gebruiken**. Nooit stil; een rode zelftest is geen "laadt niet" (de webapp meldt
    dat zelf).
  - De kopie laadt met `loadSimulatedRequest` op precies `https://ricardo0h.github.io/lessenaar/`: dezelfde origin en
    dus dezelfde IndexedDB en localStorage, geen `file://` of eigen schema. Een gele balk zegt dat het de vorige versie
    is, met **Nieuwe versie proberen**. In die modus staat `api.github.com` dicht (content rule): geen sync, back-up of
    melding, zodat een oude versie niets ouds naar de data-repo schrijft. pdf.js komt uit de kopie, dus PDF's openen ook
    zonder wifi. Herladen gaat naar de kopie, niet stil naar het netwerk.
  - Veiligheid: kent de opslag bij het openen Lessenaar niet (geen `lessenaar.`-sleutel in localStorage, dus niet
    dezelfde opslag) of kan de oude versie de bibliotheek niet openen, dan stopt de schil de kopie meteen.
  - De regels staan in `Lessenaar/Resources/terugval.js` (`peil`, `oordeel`, `bron`), getest in `tests/terugval.test.mjs`,
    ook tegen de live site (de namen die het leest: `APP_VERSION`, `store`, `lessenaar.selftest`, `#main`, `PDFJS`).
  - Wat de webapp zou kunnen aanbieden, zodat de schil niet hoeft te raden: een bericht aan de schil als het opstarten
    klaar is en als de zelftest klaar is (bijv. `webkit.messageHandlers.lessenaarSchil.postMessage({ type: 'zelftest', versie, rood })`).
  - "Nieuwe versie proberen" haalt eerst de kopie weg (leeg scherm, GitHub nog dicht) en laadt pas daarna de site;
    gaat een gestopte kopie weg, dan blijft het scherm leeg met de keuze, ook na een herstart van het WebContent-proces.
  - Op de achtergrond telt de tijd niet mee voor "laadt niet".
  - Bekende gevolgen: de oude versie draait haar eigen zelftest en schrijft geblokkeerde verzoeken in haar foutlog; dat
    (alleen diagnose, geen data) gaat later met de nieuwe versie mee. Wordt de app gesloten tijdens de eerste zelftest van
    een versie, dan wordt die versie nooit "goed" en blijft de vorige kopie staan. Een oude versie schrijft in dezelfde
    IndexedDB; wat alleen een nieuwere versie kent, is daar niet tegen beschermd.
  - Meetscherm: "Deze pagina" (laatste oordeel) en "Vorige versie bewaard". Geen knop om de kopie zomaar te openen: die
    komt alleen in beeld als de nieuwe versie niet laadt (testen: vliegtuigmodus aan en de app opnieuw starten).
- Geen service worker (WKWebView heeft er zonder App-Bound Domains geen). Zonder wifi en zonder bewaarde versie zie je
  "Lessenaar laadt niet" en een knop Opnieuw proberen.
- **iPad en iPhone** (`TARGETED_DEVICE_FAMILY` 1,2). De iPad is het thuis van de data; de iPhone is een tweede apparaat
  dat alleen sessies en meldingen toevoegt (ADR-8, #127 in `piano-practice-tracker`). Dat regelt de webapp, niet de schil.
- **Kenmerk in de user agent:** de schil zet `Lessenaar-iOS/<versie> (iPhone)` of `Lessenaar-iOS/<versie> (iPad)` achter
  de user agent (`WebViewController.userAgentMark`, versie = `CFBundleShortVersionString`). Op de iPad is de rest van de
  UA die van desktop-Safari ("Macintosh"), dus het apparaat staat er expliciet in. De webapp leest dit kenmerk om de
  iPhone als tweede apparaat te behandelen (`deviceRole` → `toevoeger`); `tests/useragent.test.mjs` bewaakt het formaat
  en draait `writerLabel`, `appleMobile` en `deviceRole` van de live site ertegen. Zonder die rol op de site is de CI rood. Niet veranderen zonder de webkant.
- **iPhone-scherm:** staand en liggend (niet ondersteboven). Boven en onder loopt de pagina door tot de rand en regelt
  ze de safe area zelf (`viewport-fit=cover`); links en rechts houdt de schil de safe area vrij, zodat de notch of het
  Dynamic Island in liggende stand niet over de pagina valt. Het meetscherm (drie vingers) werkt ook op de iPhone.

## Bouwen

Er is geen Mac nodig. `.github/workflows/ios.yml`:

1. `polyfill` (Linux): `node --test tests/*.test.mjs`, tegen de gepubliceerde site (het MIDI-blok, `requestWakeLock` en
   de UA-functies), plus MIDI-uit (`tests/midi-uit.test.mjs`) en het kenmerk in de user agent (`tests/useragent.test.mjs`).
2. `build` (macOS): `xcodegen generate` en een simulatorbuild zonder ondertekenen. Draait bij elke PR.
3. `testflight` (macOS): bij elke merge naar `main`, met de hand, en **elke 1e van de maand** (TestFlight-builds
   verlopen na 90 dagen). Registreert de bundle-id, archiveert met automatisch ondertekenen via de App Store
   Connect API-sleutel en uploadt naar TestFlight. Buildnummer: `<run>.<poging>` van de workflow.
4. `melden` (Linux): na elke run op `main` en de maandbuild, ook als die mislukt of wordt afgebroken: het issue van de
   build (`ci/build-issue.mjs`, getest in `tests/versie.test.mjs`).

GitHub zet de maandbuild uit na 60 dagen zonder commits in deze repo; je krijgt dan een mail. Weer aanzetten:
Actions → iOS → **Enable workflow**, en daarna **Run workflow** op `main` voor een verse build.

De API-sleutel moet de rol **Admin** hebben: archiveren maakt op een schone runner zelf certificaten aan, en de export
gebruikt een door Apple beheerd distributiecertificaat.

Dat ontwikkelcertificaat is na de build waardeloos (de sleutel stond alleen op de runner) maar telt mee voor het maximum
van het account; vol = `Your account has reached the maximum number of certificates`. Daarom ruimt `ci/asc.py` op: vóór
het archiveren wat eerdere builds achterlieten (`Created via API`), erna dat van de build zelf. Distributiecertificaten
en certificaten die je zelf aanmaakte blijven staan (`tests/certificaten.test.mjs`).

Secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`. Optioneel de variabele `APPLE_TEAM_ID`; zonder die komt de team-id uit
App Store Connect (`seedId` van de bundle-id).

Lokaal testen tegen een eigen kopie van de pagina: eerst `lessenaar --build /tmp/site` in `piano-practice-tracker`, dan
`LESSENAAR_HTML=/tmp/site/index.html node --test tests/*.test.mjs`.
