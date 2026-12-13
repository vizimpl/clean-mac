# Czysty Dysk – historia zmian

© VIZIM · www.vizim.pl

## 2.0 (2026-12-13)
- **Chmura** (nowa zakładka): pliki iCloud Drive, Dropbox, OneDrive i Google Drive pobrane na dysk; „Zwolnij lokalne kopie” – pliki zostają w chmurze (niezsynchronizowane i przypięte są pomijane).
- **Reguły folderów** (nowa zakładka, jak Hazel): np. instalatory w Pobranych starsze niż 30 dni; podgląd pasujących plików, sprawdzanie co 6 h, domyślnie tylko powiadomienie, automatyczne przenoszenie do Kosza po osobnym potwierdzeniu.
- **Monitor** (nowa zakładka): wykresy procesora, pamięci, GPU, sieci i temperatury z ostatniej godziny, kondycja i cykle baterii, procesy wg CPU/pamięci z możliwością zakończenia własnych.
- **Mapa miejsca**: wykres dwupoziomowy (sunburst) – zewnętrzny pierścień pokazuje zawartość podfolderów; wybrany element zostaje po zjechaniu kursorem z wykresu (poprawka: przycisków „Otwórz tutaj”/„Pokaż w Finderze” nie dało się kliknąć).
- **Deinstalator**: przycisk „Resetuj…” – usuwa ustawienia, cache i dane aplikacji, aplikacja zostaje (i uruchamia się ponownie, jeśli działała).
- **Podobne zdjęcia**: tryb „Biblioteka Zdjęć” (PhotoKit) – usuwanie do albumu „Ostatnio usunięte”, bez pobierania z iCloud.
- Pasek boczny: czytelna stopka z wolnym miejscem (tło zamiast nakładania się na listę).
- Testy: reguły, chmura, podział folderów; `--selftest`: chmura, GPU, bateria, reguły.

## 1.9 (2026-12-13)
- Sprawdzanie nowych wersji Czystego Dysku (GitHub Releases, raz na dobę): baner w Przeglądzie, pozycja w pasku menu, „Sprawdź teraz” w Ustawieniach. Pobieranie przez stronę wydania na github.com.
- Homebrew: nieaktualne pakiety w „Aktualizacjach” (pojedynczo lub wszystkie), `brew cleanup` z podglądem zwalnianego miejsca, aplikacje z cask oznaczone w Deinstalatorze i wypisywane z Homebrew po odinstalowaniu.
- Asystent (powiadomienia systemowe, z kliknięciem przenoszącym do zakładki): Kosz > 5 GB, aplikacja zużywająca ≥ 20% pamięci (min. 4 GB) przez 5 minut, aplikacje nieotwierane od pół roku, cotygodniowy skan adware w tle. Wyłączany w Ustawieniach.
- Mapa miejsca: wykres kołowy (pierścień) z legendą, wybieraniem i wchodzeniem do folderów; przełącznik wykres/lista.
- Nowa zakładka „Pobrane”: pliki pogrupowane wg typu (instalatory, archiwa, obrazy, wideo, audio, dokumenty, foldery) i wieku, tylko do Kosza.
- `--engine-test`: 4 nowe testy; `--selftest`: GitHub, Homebrew, asystent.

## 1.8 (2026-12-13)
- Wykrywanie aplikacji wyrzuconej do Kosza (jak „Smart Delete” w App Cleaner i Lemon): okno z listą resztek do usunięcia; dane aplikacji domyślnie odznaczone; pomija aktualizacje (stara wersja w Koszu, nowa zainstalowana) i aplikacje usuwane Deinstalatorem; „Nie pytaj o tę aplikację”; wyłączane w Ustawieniach.
- Nowa zakładka „Ochrona”: stan SIP, Gatekeepera, FileVault, zapory, aktualizacji zabezpieczeń i XProtect; skaner śladów adware według wzorców – znane nazwy, agenty uruchamiane z ukrytych/tymczasowych folderów, skrypty pobierające kod, niepodpisane agenty (bez usług Homebrew), ukryte programy w Application Support, profile konfiguracji, rozszerzenia przeglądarek Chromium zmieniające wyszukiwarkę; lista wszystkich rozszerzeń.
- Nowa zakładka „Uprawnienia i Wi-Fi”: uprawnienia aplikacji z bazy TCC (kamera, mikrofon, ekran, pliki…) z cofaniem przez `tccutil`; zapamiętane sieci Wi-Fi do zapomnienia.
- Nowa zakładka „Domyślne aplikacje”: 36 typów plików i odnośników (przeglądarka, poczta, PDF, obrazy, wideo, archiwa, kod).
- Poprawka Deinstalatora: foldery nazwane dokładnie jak identyfikator aplikacji (np. `~/Library/Caches/com.firma.app`) nie były rozpoznawane jako resztki.
- `--engine-test`: 6 nowych testów (wzorce adware, resztki po aplikacji w Koszu).
- Stały podpis lokalnym certyfikatem „VIZIM Czysty Dysk Local Signing” (gdy jest w pęku kluczy) – macOS pamięta Pełny dostęp do dysku między wersjami.

## 1.7 (2026-12-13)
- Nowa zakładka „Ukryte pliki” (jak Funter w MacCleaner Pro):
  - ukryte pliki i foldery w wybranym folderze, opcjonalnie z podfolderami, z rozmiarami i filtrem;
  - przełącznik „Pokazuj ukryte pliki w Finderze”;
  - oznaczenia: „ważne” (np. .ssh, .zshrc, .gitconfig – drugie ostrzeżenie), „zbędne” (.DS_Store, ._*), „systemowe” (Kosz, Spotlight – bez usuwania);
  - usuwanie tylko do Kosza, z wpisem w historii usunięć;
  - pliki AppleDouble (._*) są widoczne – Foundation je ukrywa, skan używa fts(3).
- Temperatury i wentylatory (jak w Lemon): procesor (średnia i najgorętszy rdzeń), SSD, bateria, obroty wentylatorów – w pasku menu i w karcie „Obciążenie”. Wyłącznie odczyt, co 8 s w tle.
- `--engine-test`: 6 nowych testów ukrytych plików; `--selftest`: czujniki i skan ukrytych.
- `tools/extract_keys.sh` – odświeżanie listy tekstów do tłumaczenia.

## 1.6 (2026-12-13)
- Interfejs w 6 językach: polski, angielski, niemiecki, rosyjski, francuski, chiński (uproszczony).
- Język wybierany automatycznie wg głównego języka systemu; dla innych języków – angielski.
- Daty w formacie wybranego języka i regionu systemu.
- Tłumaczenia w `Localization/*.tsv`; `tools/gen_strings.py` generuje pliki `.strings` przy budowaniu i sprawdza zgodność formatów (`%@`, `%lld`).
- Diagnostyka: `--lang-info`.

## 1.5 (2026-12-13)
- Test silnika usuwania (`--engine-test`) na plikach tymczasowych: tryby usuwania, pozycje do weryfikacji, dowiązania symboliczne, ścieżki chronione.
- Poprawka: ochrona `/etc` (dowiązanie do `/private/etc`) działała niepoprawnie.
- Kompilacja bez ostrzeżeń dla macOS 26/27.

## 1.4
- Audyt bezpieczeństwa:
  - pliki z Biurka, Dokumentów, Pobranych, Obrazków, Muzyki, iCloud Drive i Zdjęć nigdy nie są kasowane trwale;
  - pozycje „do weryfikacji” są domyślnie odznaczone i wymagają drugiego potwierdzenia;
  - historia usunięć w `~/Library/Logs/CzystyDysk-historia.log`;
  - pliki systemowe trafiają do Kosza zamiast `rm -rf`;
  - duplikaty i zdjęcia: zawsze zostaje jedna kopia;
  - iCloud: lokalna kopia jest usuwana tylko po wysłaniu pliku do chmury;
  - resztki po aplikacjach: aplikacje są szukane na wszystkich dyskach.
- Audyt niezawodności i wydajności:
  - limity czasu poleceń systemowych;
  - ochrona ścieżek uwzględnia dowiązania symboliczne i dyski zewnętrzne;
  - rotacja historii usunięć;
  - bateria odczytywana co 5 minut, nie co 5 sekund;
  - aktualizacje otwierają tylko adresy https.
- Wygląd Liquid Glass (macOS 26+).

## 1.3
- Nieużywane języki aplikacji (z poszanowaniem podpisu kodu).
- Odzyskiwanie miejsca „purgeable”, pomiar zgodny z Finderem.
- Cache Chromium i Electron, zrzuty ekranu, przebudowa indeksu Poczty.

## 1.2
- Konserwacja, Aktualizacje, Rozszerzenia, Pełna kontrola, lista wykluczeń.

## 1.0–1.1
- Sprzątanie (Skanuj / Skanuj i wyczyść), Prywatność, DaVinci Resolve, Deinstalator, Duże pliki, Duplikaty, Podobne zdjęcia, Mapa miejsca, Elementy startowe, pasek menu.
