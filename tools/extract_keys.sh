#!/bin/zsh
# Odświeża Localization/keys.json – listę tekstów interfejsu do tłumaczenia (po zmianach w Sources).
set -e
cd "$(dirname "$0")/.."
O=$(mktemp -d)
swiftc -c -wmo -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 Sources/*.swift \
  -o "$O/x.o" -emit-localized-strings -emit-localized-strings-path "$O" 2>/dev/null
python3 - "$O" <<'PY'
import json, glob, sys
keys = []
for f in sorted(glob.glob(sys.argv[1] + "/*.stringsdata")):
    d = json.load(open(f))
    if "EngineTest" in d["source"]: continue
    for t in d["tables"].values():
        for e in t:
            if e["key"] not in keys: keys.append(e["key"])
json.dump(keys, open("Localization/keys.json", "w"), ensure_ascii=False, indent=0)
print(f"→ {len(keys)} kluczy w Localization/keys.json")
PY
rm -rf "$O"
python3 tools/gen_strings.py "$(mktemp -d)" Localization/keys.json -v | grep -v "^→ lokalizacje"
