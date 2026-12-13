# Czysty Dysk

Natywny program do sprzątania dysku dla macOS, napisany w SwiftUI z interfejsem Liquid Glass.
Autor: [VIZIM](https://www.vizim.pl) · [English below](#english)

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
- Duże i stare pliki.
- Duplikaty (SHA-256) i podobne zdjęcia (Vision).
- Mapa miejsca: wykres pierścieniowy lub lista.
- Ukryte pliki (`.DS_Store`, `._*`, dotfiles) z przełącznikiem widoczności w Finderze.

**Ochrona**
- Stan SIP, Gatekeepera, FileVault, zapory i XProtect.
- Skaner śladów adware według wzorców.
- Uprawnienia aplikacji (TCC) z możliwością ich cofnięcia.
- Zapamiętane sieci Wi-Fi.

**System**
- Deinstalator z resztkami oraz wykrywanie aplikacji wyrzuconych do Kosza.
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

- **Requires** a Mac with Apple silicon and macOS 26 or later.
- **Interface languages:** Polish, English, German, Russian, French and Simplified Chinese. The app follows the system's primary language and falls back to English.

**Features**
- System junk, caches and logs, purgeable space and unused app languages.
- DaVinci Resolve cleanup and browser privacy.
- Downloads grouped by type and age, large and old files, duplicates and similar photos, a space map (donut chart or list) and hidden files.
- Uninstaller with leftover detection, including apps dragged to the Trash.
- App updates (Sparkle) and Homebrew packages with `brew cleanup`, login items with signature checks, extensions, default apps and maintenance tasks.
- Security status and an adware pattern scan, app permissions (TCC) and remembered Wi-Fi networks.
- Menu bar monitor for disk, RAM, CPU, network, temperatures and fans, plus scheduled cleanup.
- Assistant notifications (large Trash, memory-hungry apps, unused apps, new adware traces) and a daily check for new releases on GitHub.

**Safety**
- User files are never deleted permanently, only moved to the Trash.
- Risky items are unchecked by default and need a second confirmation.
- Protected paths are enforced.
- Every deletion is logged.

**Build:** run `./build.sh`. Only the Command Line Tools are needed. Tests: `--engine-test`, `--selftest`.

**License:** the code is under [GPL-3.0](LICENSE). The "Czysty Dysk" and VIZIM names, logo and app icon are not covered by the license, so forks must use a different name and icon.
