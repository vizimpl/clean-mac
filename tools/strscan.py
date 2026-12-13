"""Skaner literałów tekstowych Swift (z interpolacją \\( ... )). Zwraca (start, end, linia, kolumna, tekst)."""
import re

def scan(src):
    out = []
    i, n = 0, len(src)
    line, col0 = 1, 0  # col0 = indeks początku linii

    def lc(pos):
        l = src.count("\n", 0, pos) + 1
        c = pos - (src.rfind("\n", 0, pos) + 1) + 1
        return l, c

    def read_string(j):
        # j wskazuje na otwierający "
        if src.startswith('"""', j):
            k = src.find('"""', j + 3)
            return k + 3
        k = j + 1
        while k < n:
            ch = src[k]
            if ch == '\\':
                if k + 1 < n and src[k + 1] == '(':
                    k = read_interp(k + 2)
                    continue
                k += 2
                continue
            if ch == '"':
                return k + 1
            if ch == '\n':
                return k
            k += 1
        return k

    def read_interp(k):
        depth = 1
        while k < n and depth > 0:
            ch = src[k]
            if ch == '"':
                k = read_string(k)
                continue
            if ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
            k += 1
        return k

    while i < n:
        ch = src[i]
        if src.startswith("//", i):
            i = src.find("\n", i)
            if i < 0: break
            continue
        if src.startswith("/*", i):
            i = src.find("*/", i) + 2
            continue
        if ch == '"':
            e = read_string(i)
            l, c = lc(i)
            out.append((i, e, l, c, src[i:e]))
            i = e
            continue
        i += 1
    return out
