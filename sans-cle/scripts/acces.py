#!/usr/bin/env python3
"""Demande à Supabase l'accès temporaire, avec la preuve d'identité que GitHub donne à cette exécution.

Rien de secret n'est affiché : le mot de passe d'une nuit va dans un fichier privé, supprimé à la fin.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def lire(req, delai=60):
    with urllib.request.urlopen(req, timeout=delai) as r:
        return json.load(r)


def preuve():
    url = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"]
    url += ("&" if "?" in url else "?") + "audience=" + urllib.parse.quote("sauvegarde-al-fourqane")
    return lire(urllib.request.Request(url, headers={"Authorization": "Bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]}))["value"]


def demander(corps):
    for essai in range(3):
        req = urllib.request.Request(os.environ["ACCES_URL"], data=json.dumps(corps).encode(), method="POST",
                                     headers={"Authorization": "Bearer " + preuve(), "Content-Type": "application/json"})
        try:
            return lire(req, 120)
        except urllib.error.HTTPError as e:
            if e.code == 401:
                raise SystemExit("Échec : Supabase a refusé l'identité de ce programme.")
            erreur = e.code
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            erreur = type(e).__name__
        time.sleep(5 * (essai + 1))
    raise SystemExit(f"Échec : la porte d'entrée ne répond pas ({erreur}).")


if __name__ == "__main__":
    if sys.argv[1] == "ouvrir":
        a = demander({"action": "ouvrir"})
        with os.fdopen(os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            f.write(a["motDePasse"])
        print("  accès en lecture ouvert pour 30 minutes au plus")
    elif sys.argv[1] == "fermer":
        demander({"action": "fermer"})
        print("  accès refermé")
    else:
        raise SystemExit("commande inconnue")
