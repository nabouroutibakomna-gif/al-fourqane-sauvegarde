#!/usr/bin/env python3
"""Vérifie que BACKUP_DB_URL est l'adresse « Session pooler » de Supabase (port 5432).
N'affiche jamais l'adresse : seulement ce qui ne va pas."""
import os
import sys
import urllib.parse


def probleme(url):
    if "[YOUR-PASSWORD]" in url or "%5BYOUR-PASSWORD%5D" in url:
        return "remplacez [YOUR-PASSWORD] par le vrai mot de passe de la base."
    try:
        u = urllib.parse.urlsplit(url)
        hote, port, utilisateur = u.hostname or "", u.port, u.username or ""
    except ValueError:
        return "l'adresse est mal écrite (pas d'espace ; si le mot de passe contient des signes comme @ # / ?, choisissez-en un fait seulement de lettres et de chiffres)."
    if u.scheme not in ("postgresql", "postgres"):
        return "l'adresse doit commencer par postgresql://"
    if hote.startswith("db.") and hote.endswith(".supabase.co"):
        return ("c'est l'adresse « Direct connection », qui ne marche qu'en IPv6 : les serveurs de GitHub "
                "ne peuvent pas l'utiliser. Prenez l'adresse « Session pooler » (port 5432).")
    if not hote.endswith(".pooler.supabase.com"):
        return "ce n'est pas une adresse Supabase « Session pooler » (elle doit finir par .pooler.supabase.com)."
    if port == 6543:
        return ("c'est l'adresse « Transaction pooler » (port 6543), qui ne permet pas une copie complète. "
                "Prenez l'adresse « Session pooler » (port 5432).")
    if port != 5432:
        return "le port doit être 5432 (adresse « Session pooler »)."
    if "." not in utilisateur:
        return "le nom d'utilisateur doit être de la forme postgres.<identifiant du projet>."
    return ""


if __name__ == "__main__":
    p = probleme(os.environ.get("SUPABASE_DB_URL", ""))
    if p:
        print("Adresse de la base (secret BACKUP_DB_URL) incorrecte : " + p)
        sys.exit(1)
    print("  adresse « Session pooler » (port 5432) : correcte")
