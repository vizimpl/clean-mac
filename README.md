# Czysty Dysk

Natywny program do sprzątania dysku dla macOS, napisany w SwiftUI z interfejsem Liquid Glass.
Autor: [VIZIM](https://www.vizim.pl) · [English below](#english)

## ⬇️ Pobierz gotową aplikację

Nie trzeba niczego kompilować ani instalować narzędzi – wystarczy pobrać gotowy program:

**[Pobierz Czysty Dysk (DMG)](https://github.com/vizimpl/clean-mac/releases/latest/download/CzystyDysk.dmg)** · [ZIP](https://github.com/vizimpl/clean-mac/releases/latest/download/CzystyDysk.zip) · [wszystkie wersje](https://github.com/vizimpl/clean-mac/releases)

1. Otwórz pobrany plik DMG i przeciągnij **Czysty Dysk** do folderu **Aplikacje**.
2. Przy pierwszym uruchomieniu kliknij aplikację prawym przyciskiem → **Otwórz** → **Otwórz** (aplikacja nie jest notaryzowana przez Apple, więc macOS pyta o zgodę tylko ten jeden raz).
3. Dla pełnego skanu nadaj **Pełny dostęp do dysku**: Ustawienia systemowe → Prywatność i ochrona → Pełny dostęp do dysku.

Nowe wersje program wykrywa sam i pokazuje informację o aktualizacji.

> ⚠️ **Uwaga:** aplikacja jest w początkowej fazie rozwoju. Zalecamy korzystać z niej ostrożnie i mieć aktualną kopię zapasową (np. Time Machine). VIZIM nie ponosi odpowiedzialności za utracone pliki ani inne problemy wynikające z użytkowania aplikacji.

**Wymagania:** Mac z procesorem Apple (M1 lub nowszy), macOS 26 lub nowszy.
**Języki interfejsu:** polski, angielski, niemiecki, rosyjski, francuski, chiński (uproszczony). Program wybiera główny język systemu, a dla innych języków wyświetla się po angielsku.

## Funkcje

**Sprzątanie**
- Śmieci systemowe: cache aplikacji i przeglądarek (także Chromium/Electron), logi, Kosz, Xcode, narzędzia programisty (Homebrew, npm, pip…), załączniki Poczty, instalatory, kopie iPhone'a, zrzuty ekranu.
- Dwa tryby: „Tylko skanuj” (raport) oraz „Skanuj i wyczyść” (lista do przejrzenia i odznaczenia przed usunięciem).
- Odzyskiwanie miejsca „purgeable” i nieużywanych języków aplikacji (z zachowaniem ważnego podpisu).
- DaVinci Resolve: cache renderowania, stare kopie projektów, media proxy, logi.
- Prywatność: historia, ciasteczka i cache przeglądarek oraz ślady ostatnio używanych plików.

**Pliki**
- Pobrane: folder Pobrane pogrupowany wg typu i wieku.
- Chmura: zwalnianie lokalnych kopii plików iCloud Drive, Dropbox, OneDrive i Google Drive (pliki zostają w chmurze).
- Reguły folderów: automatyczne porządki, np. stare instalatory w Pobranych (tylko do Kosza).
- Duże i stare pliki.
- Duplikaty (SHA-256) i podobne zdjęcia (Vision) – w folderach i w bibliotece Zdjęć.
- Mapa miejsca: wykres dwupoziomowy (sunburst) lub lista.
- Ukryte pliki (`.DS_Store`, `._*`, dotfiles) z przełącznikiem widoczności w Finderze.

**Ochrona**
- Stan SIP, Gatekeepera, FileVault, zapory i XProtect.
- Skaner śladów adware według wzorców.
- Uprawnienia aplikacji (TCC) z możliwością ich cofnięcia.
- Zapamiętane sieci Wi-Fi.

**System**
- Deinstalator z resztkami, reset aplikacji oraz wykrywanie aplikacji wyrzuconych do Kosza.
- Monitor: wykresy CPU, pamięci, GPU, sieci i temperatur z ostatniej godziny, kondycja baterii, procesy.
- Aktualizacje aplikacji (Sparkle) i pakietów Homebrew, `brew cleanup`; aplikacje z cask w Deinstalatorze.
- Elementy startowe z weryfikacją podpisów.
- Rozszerzenia (Quick Look, Audio Units, VST, OFX…).
- Domyślne aplikacje.
- Konserwacja: DNS, Spotlight, Launch Services, indeks Poczty…

**Pasek menu**
- Wolne miejsce, RAM, CPU, sieć, temperatury i wentylatory.
- Szybkie sprzątanie i automatyczne sprzątanie w tle (launchd).

**Asystent**
- Powiadomienia: duży Kosz, aplikacja zużywająca dużo pamięci, aplikacje nieużywane od pół roku, nowe ślady adware.
- Codzienne sprawdzanie nowej wersji Czystego Dysku w GitHub Releases (można wyłączyć).

## Bezpieczeństwo

- Pliki z Biurka, Dokumentów, Pobranych, Obrazków, Muzyki, iCloud Drive i bibliotek Zdjęć nigdy nie są usuwane trwale – co najwyżej trafiają do Kosza.
- Pozycje, które mogą być ważne, są domyślnie odznaczone i wymagają drugiego potwierdzenia.
- Ścieżki systemowe i główne foldery użytkownika są chronione. Dowiązania symboliczne nie są śledzone.
- Każde usunięcie trafia do historii: `~/Library/Logs/CzystyDysk-historia.log`.

## Budowanie

Wystarczą Command Line Tools, Xcode nie jest potrzebny:

```sh
./build.sh                 # → build/Czysty Dysk.app
```

Jeśli w pęku kluczy jest certyfikat do podpisu „VIZIM Czysty Dysk Local Signing”, `build.sh` podpisuje nim aplikację. Wtedy macOS zachowuje Pełny dostęp do dysku między kolejnymi wersjami. Bez certyfikatu aplikacja dostaje podpis ad-hoc.

Testy i diagnostyka (niczego nie usuwają poza plikami tymczasowymi testu):

```sh
"build/Czysty Dysk.app/Contents/MacOS/CzystyDysk" --engine-test   # silnik usuwania na plikach tymczasowych
"build/Czysty Dysk.app/Contents/MacOS/CzystyDysk" --selftest      # odczyt: rozmiary, czujniki, ochrona
"build/Czysty Dysk.app/Contents/MacOS/CzystyDysk" --scan          # podgląd sprzątania w terminalu
CZYSTYDYSK_LANG=de "build/Czysty Dysk.app/Contents/MacOS/CzystyDysk" --lang-info
```

## Tłumaczenia

- Teksty w kodzie są po polsku i pełnią rolę kluczy (`String(localized:)`). Tłumaczenia są w `Localization/*.tsv`, w kolumnach: pl, en, de, ru, fr, zh-Hans.
- Po dodaniu tekstów w kodzie uruchom `tools/extract_keys.sh`: pokazuje teksty bez tłumaczenia.
- `build.sh` generuje pliki `.strings` i sprawdza zgodność `%@` i `%lld`.

## Licencja

Kod: [GNU GPL v3](LICENSE).
Nazwa „Czysty Dysk”, nazwa i logo VIZIM oraz ikona aplikacji nie są objęte licencją. Zmodyfikowane wersje muszą mieć inną nazwę i ikonę.

---

## English

**Czysty Dysk** ("Clean Disk") is a native macOS disk cleaner written in SwiftUI with a Liquid Glass interface, made by [VIZIM](https://www.vizim.pl).

**⬇️ Download the ready-to-use app** – no building or developer tools needed: **[Czysty Dysk (DMG)](https://github.com/vizimpl/clean-mac/releases/latest/download/CzystyDysk.dmg)** · [ZIP](https://github.com/vizimpl/clean-mac/releases/latest/download/CzystyDysk.zip). Open the DMG, drag the app to Applications, and on first launch right-click → Open (the app is not notarized). New versions are detected automatically.

> ⚠️ The app is in an early stage of development. Use it with care and keep a current backup (e.g. Time Machine). VIZIM is not liable for lost files or any other problems resulting from its use.

- **Requires** a Mac with Apple silicon and macOS 26 or later.
- **Interface languages:** Polish, English, German, Russian, French and Simplified Chinese. The app follows the system's primary language and falls back to English.

**Features**
- System junk, caches and logs, purgeable space and unused app languages.
- DaVinci Resolve cleanup and browser privacy.
- Downloads grouped by type and age, freeing local copies of iCloud Drive/Dropbox/OneDrive/Google Drive files, Hazel-style folder rules, large and old files, duplicates and similar photos (folders and the Photos library), a space map (sunburst chart or list) and hidden files.
- Uninstaller with leftover detection and app reset, including apps dragged to the Trash.
- App updates (Sparkle) and Homebrew packages with `brew cleanup`, login items with signature checks, extensions, default apps and maintenance tasks.
- Security status and an adware pattern scan, app permissions (TCC) and remembered Wi-Fi networks.
- System monitor with one-hour history charts (CPU, memory, GPU, network, temperature), battery health and processes.
- Menu bar monitor for disk, RAM, CPU, network, temperatures and fans, plus scheduled cleanup.
- Assistant notifications (large Trash, memory-hungry apps, unused apps, new adware traces) and a daily check for new releases on GitHub.

**Safety**
- User files are never deleted permanently, only moved to the Trash.
- Risky items are unchecked by default and need a second confirmation.
- Protected paths are enforced.
- Every deletion is logged.

**Build:** run `./build.sh`. Only the Command Line Tools are needed. Tests: `--engine-test`, `--selftest`.

**License:** the code is under [GPL-3.0](LICENSE). The "Czysty Dysk" and VIZIM names, logo and app icon are not covered by the license, so forks must use a different name and icon.
