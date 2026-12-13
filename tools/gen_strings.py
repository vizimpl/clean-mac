#!/usr/bin/env python3
"""Generuje <lang>.lproj/Localizable.strings i InfoPlist.strings z Localization/*.tsv.

TSV: klucz (pl) \t en \t de \t ru \t fr \t zh-Hans ; "\\n" w komórce = nowa linia.
Klucz bez tłumaczenia (np. nazwy własne, czyste formaty) zostaje bez zmian.
Sprawdza, czy specyfikatory formatu w tłumaczeniu zgadzają się z kluczem.
Użycie: gen_strings.py <katalog_Resources> [plik_kluczy.json]
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LANGS = ["en", "de", "ru", "fr", "zh-Hans"]
SPEC = re.compile(r"%(?:(\d+)\$)?(lld|ld|d|@|f|%)")

INFOPLIST = {
    "pl": ("Czysty Dysk używa Findera do opróżniania Kosza oraz System Events do zarządzania elementami logowania.", "© 2026 VIZIM · www.vizim.pl"),
    "en": ("Czysty Dysk uses Finder to empty the Trash and System Events to manage login items.", "© 2026 VIZIM · www.vizim.pl"),
    "de": ("Czysty Dysk verwendet den Finder zum Leeren des Papierkorbs und System Events zur Verwaltung der Anmeldeobjekte.", "© 2026 VIZIM · www.vizim.pl"),
    "ru": ("Czysty Dysk использует Finder для очистки Корзины и System Events для управления объектами входа.", "© 2026 VIZIM · www.vizim.pl"),
    "fr": ("Czysty Dysk utilise le Finder pour vider la Corbeille et System Events pour gérer les éléments d’ouverture.", "© 2026 VIZIM · www.vizim.pl"),
    "zh-Hans": ("Czysty Dysk 使用访达清倒废纸篓，并使用 System Events 管理登录项。", "© 2026 VIZIM · www.vizim.pl"),
}

PHOTOS = {
    "pl": "Czysty Dysk szuka podobnych zdjęć w bibliotece Zdjęć. Usunięte zdjęcia trafiają do albumu „Ostatnio usunięte”.",
    "en": "Czysty Dysk looks for similar photos in your Photos library. Deleted photos go to the Recently Deleted album.",
    "de": "Czysty Dysk sucht ähnliche Fotos in deiner Fotos-Mediathek. Gelöschte Fotos landen im Album „Zuletzt gelöscht“.",
    "ru": "Czysty Dysk ищет похожие снимки в медиатеке «Фото». Удалённые снимки попадают в альбом «Недавно удалённые».",
    "fr": "Czysty Dysk recherche des photos similaires dans votre photothèque. Les photos supprimées vont dans l’album Suppressions récentes.",
    "zh-Hans": "Czysty Dysk 会在“照片”图库中查找相似照片。删除的照片会移到“最近删除”相簿。",
}


def specs(s):
    """Lista specyfikatorów w kolejności argumentów (pozycyjne → posortowane)."""
    out, pos = [], 0
    for m in SPEC.finditer(s):
        if m.group(2) == "%":
            continue
        pos += 1
        out.append((int(m.group(1)) if m.group(1) else pos, m.group(2)))
    return [t for _, t in sorted(out)]


def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")


def main():
    res = sys.argv[1]
    args = [a for a in sys.argv[2:] if a != "-v"]
    keys = json.load(open(args[0])) if args else None
    table = {l: {} for l in LANGS}
    errors = 0
    for f in sorted(glob.glob(os.path.join(ROOT, "Localization", "*.tsv"))):
        for n, line in enumerate(open(f, encoding="utf-8"), 1):
            if line.startswith("#") or not line.strip():
                continue
            cells = [c.replace("\\n", "\n") for c in line.rstrip("\n").split("\t")]
            if len(cells) != 1 + len(LANGS):
                print(f"✗ {os.path.basename(f)}:{n}: {len(cells)} kolumn"); errors += 1; continue
            key = cells[0]
            for lang, val in zip(LANGS, cells[1:]):
                if specs(val) != specs(key):
                    print(f"✗ {os.path.basename(f)}:{n} [{lang}] formaty {specs(val)} ≠ {specs(key)}"); errors += 1
                table[lang][key] = val
    if keys is not None:
        miss = [k for k in keys if k not in table["en"]]
        if "-v" in sys.argv:
            for k in miss:
                print(f"  bez tłumaczenia (zostaje jak w kluczu): {k!r}")
        print(f"→ kluczy bez tłumaczenia: {len(miss)}")
    if errors:
        sys.exit(f"✗ {errors} błędów w tłumaczeniach")
    allkeys = sorted(set(keys or []) | set(table["en"]))
    for lang in ["pl"] + LANGS:
        d = os.path.join(res, f"{lang}.lproj"); os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "Localizable.strings"), "w", encoding="utf-8") as o:
            for k in allkeys:
                v = k if lang == "pl" else table[lang].get(k, k)
                o.write(f'"{esc(k)}" = "{esc(v)}";\n')
        ae, cp = INFOPLIST[lang]
        with open(os.path.join(d, "InfoPlist.strings"), "w", encoding="utf-8") as o:
            o.write(f'"NSAppleEventsUsageDescription" = "{esc(ae)}";\n"NSHumanReadableCopyright" = "{esc(cp)}";\n'
                    f'"NSPhotoLibraryUsageDescription" = "{esc(PHOTOS[lang])}";\n')
    print(f"→ lokalizacje: {', '.join(['pl'] + LANGS)} ({len(allkeys)} kluczy)")


if __name__ == "__main__":
    main()
