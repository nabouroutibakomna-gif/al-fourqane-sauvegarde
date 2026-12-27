#!/usr/bin/env python3
"""Phrase secrète (entrée standard) -> clé d'ouverture au format « age ». Même calcul que la page du téléphone."""
import hashlib
import sys
import unicodedata

ALPHABET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def normaliser(p):
    """Majuscules, accents et espaces en trop ne comptent pas : moins de risque d'erreur au clavier."""
    p = "".join(c for c in unicodedata.normalize("NFKD", p) if not unicodedata.combining(c))
    return " ".join(p.replace("\u2019", "'").lower().split())


def bech32(prefixe, octets):
    bits = int.from_bytes(octets, "big") << (-len(octets) * 8 % 5)
    n = (len(octets) * 8 + 4) // 5
    mots = [(bits >> (5 * (n - 1 - i))) & 31 for i in range(n)]
    c = 1
    for v in [ord(x) >> 5 for x in prefixe] + [0] + [ord(x) & 31 for x in prefixe] + mots + [0] * 6:
        h = c >> 25
        c = ((c & 0x1FFFFFF) << 5) ^ v
        for i, g in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
            c ^= g if (h >> i) & 1 else 0
    c ^= 1
    return prefixe + "1" + "".join(ALPHABET[m] for m in mots + [(c >> (5 * (5 - i))) & 31 for i in range(6)])


if __name__ == "__main__":
    graine = hashlib.scrypt(normaliser(sys.stdin.buffer.read().decode("utf-8")).encode(), salt=b"al-fourqane/sauvegarde/v1",
                            n=2 ** 17, r=8, p=1, maxmem=2 ** 28, dklen=32)
    print(bech32("age-secret-key-", graine).upper())
