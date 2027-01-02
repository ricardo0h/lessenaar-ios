# lessenaar-ios

iOS-schil om Lessenaar (WKWebView + CoreMIDI): Lessenaar op de iPad en de iPhone (besluit ADR-8 in piano-practice-tracker,
27 nov 2026). De regels en de werkwijze staan in de `CLAUDE.md` van die repo en gelden hier ook (Nederlands, branch + PR, zelf mergen bij groene CI).

- **Deze repo is publiek.** Geen persoonlijke data: geen stuktitels, lesdata, cursusnamen, tokens of sleutels.
- De webapp (bron in `piano_practice/web/src/` daar) wordt hier nooit gewijzigd of gekopieerd; de schil laadt de gepubliceerde site.
- De MIDI-polyfill houdt zich aan wat het blok `midiIn` (`MIDI-IN-BEGIN/END`) gebruikt; `tests/polyfill.test.mjs`
  draait dat blok van de live site tegen de polyfill. Verandert `midiIn`, dan faalt deze test in de CI hier.
- MIDI-uit: `MIDIAccess.outputs` met `send(data, timestamp)` en `clear()` volgens de Web MIDI-spec (`tests/midi-uit.test.mjs`);
  native: bestemmingen in `MIDIBridge.swift`, berichten `send`/`clear` van de pagina.
- Kenmerk in de user agent: `Lessenaar-iOS/<versie> (iPhone)` of `(iPad)` (`userAgentMark`); de webapp leest dat precies zo
  (#127). `tests/useragent.test.mjs` bewaakt het.
- Scherm aan: `wake-lock.js` vervangt `navigator.wakeLock` en native zet `isIdleTimerDisabled`; `tests/wakelock.test.mjs`
  draait `requestWakeLock` van de live site ertegen.
- Brug voor de webapp: `window.lessenaarSchil` uit `schil.js` (nu alleen `scan()`); de vorm staat in de README en
  `tests/scan.test.mjs`. Een wijziging aan de vorm kan een knop in de webapp breken: alleen uitbreiden.
- **Terugval (risicocode: bepaalt of de app laadt):** de kopie laadt altijd op dezelfde URL (`loadSimulatedRequest`),
  nooit via `file://` of een eigen schema; in terugvalmodus blijft `api.github.com` dicht. `terugval.js` leest namen uit
  de webapp; `tests/terugval.test.mjs` bewaakt die tegen de live site. Reviewer op Opus.
- Web Inspector (`isInspectable`) alleen binnen `#if DEBUG`: een TestFlight-build is niet te inspecteren, zodat een gekoppelde
  Mac de opslag van de pagina niet kan uitlezen (`tests/inspecteerbaar.test.mjs`).
- `testflight` draait ook elke 1e van de maand (builds verlopen na 90 dagen).
- **Versie en build (ADR-10 in piano-practice-tracker):** `MARKETING_VERSION` gaat omhoog in de PR die de schil iets
  nieuws laat kunnen, samen met een rij bovenaan "Versies" in de README (`tests/versie.test.mjs`); de build zet de CI.
  De job `melden` maakt per build één issue (`ci/build-issue.mjs`). Zeg bij "is het live?" het station (README).
- Swift kun je in de cloud-sandbox niet bouwen: de CI (`build`) is de compiler. Een merge naar `main` gaat naar TestFlight.
