#!/usr/bin/env python3
"""Copie et vérification des fichiers du stockage Supabase (audios, photos, pièces jointes).

Les fichiers sont rangés sous des numéros (fichiers/000001, …) ; la correspondance
avec leur vrai nom est dans fichiers.tsv, à l'intérieur de l'archive chiffrée.
Rien n'est affiché à part des totaux.
"""
import hashlib
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def lire_liste(chemin):
    objets = []
    with open(chemin) as f:
        for ligne in f:
            ligne = ligne.rstrip("\n")
            if ligne:
                bucket, nom_hex = ligne.split(" ", 1)
                objets.append((bucket, nom_hex))
    return objets


def copier(liste, dossier, sortie):
    """Télécharge chaque fichier avec un lien temporaire donné par Supabase (aucune clé ici)."""
    from acces import demander

    os.makedirs(dossier, exist_ok=True)
    absents = 0
    objets = lire_liste(liste)
    with open(sortie, "w") as out:
        for debut in range(0, len(objets), 200):
            lot = objets[debut:debut + 200]
            liens = demander({"action": "signer", "objets": [{"b": b, "n": bytes.fromhex(h).decode("utf-8")} for b, h in lot]})["liens"]
            if len(liens) != len(lot):
                raise SystemExit("Échec : liste de liens incomplète")
            for i, ((bucket, nom_hex), lien) in enumerate(zip(lot, liens), debut + 1):
                contenu = None
                for essai in range(4):
                    if lien is None:  # le fichier n'existe plus dans le stockage
                        break
                    try:
                        with urllib.request.urlopen(lien, timeout=300) as r:
                            contenu = r.read()
                        break
                    except urllib.error.HTTPError as e:
                        if e.code == 404:
                            break
                        time.sleep(3 * (essai + 1))
                    except (urllib.error.URLError, TimeoutError, ConnectionError, OSError):
                        time.sleep(3 * (essai + 1))
                else:
                    raise SystemExit("Échec : un fichier n'a pas pu être téléchargé")
                if contenu is None:
                    absents += 1
                    out.write(f"{bucket}\t{nom_hex}\tabsent\t-\t0\n")
                    continue
                numero = f"{i:06d}"
                with open(os.path.join(dossier, numero), "wb") as f:
                    f.write(contenu)
                out.write(f"{bucket}\t{nom_hex}\t{numero}\t{hashlib.sha256(contenu).hexdigest()}\t{len(contenu)}\n")
    print(f"  fichiers copiés : {len(objets) - absents} ; déjà absents du stockage : {absents}")
    if objets and absents > max(5, len(objets) // 5):
        raise SystemExit("Échec : trop de fichiers introuvables dans le stockage")


def verifier(tsv, dossier, liste_restauree):
    attendus = []
    with open(tsv) as f:
        for ligne in f:
            bucket, nom_hex, numero, empreinte, _ = ligne.rstrip("\n").split("\t")
            attendus.append((bucket, nom_hex))
            if numero == "absent":
                continue
            with open(os.path.join(dossier, numero), "rb") as g:
                if hashlib.sha256(g.read()).hexdigest() != empreinte:
                    raise SystemExit("Échec : un fichier restauré est différent")
    if sorted(attendus) != sorted(lire_liste(liste_restauree)):
        raise SystemExit("Échec : la liste des fichiers restaurés ne correspond pas")
    print(f"Fichiers vérifiés un par un : {len(attendus)}")


def renvoyer(tsv, dossier, types_lst):
    """Renvoie chaque fichier vers le stockage de la NOUVELLE base (secours)."""
    base = os.environ["CIBLE_SUPABASE_URL"].rstrip("/")
    cle = os.environ["CIBLE_SERVICE_ROLE_KEY"]
    types = {}
    with open(types_lst) as f:
        for ligne in f:
            morceaux = ligne.rstrip("\n").split(" ", 2)
            if len(morceaux) == 3:
                types[(morceaux[0], morceaux[1])] = morceaux[2]
    envoyes = 0
    with open(tsv) as f:
        for ligne in f:
            bucket, nom_hex, numero, _, _ = ligne.rstrip("\n").split("\t")
            if numero == "absent":
                continue
            nom = bytes.fromhex(nom_hex).decode("utf-8")
            with open(os.path.join(dossier, numero), "rb") as g:
                contenu = g.read()
            url = f"{base}/storage/v1/object/{urllib.parse.quote(bucket)}/{urllib.parse.quote(nom, safe='/')}"
            entetes = {"Authorization": "Bearer " + cle, "apikey": cle, "x-upsert": "true",
                       "Content-Type": types.get((bucket, nom_hex), "application/octet-stream")}
            for essai in range(4):
                try:
                    req = urllib.request.Request(url, data=contenu, headers=entetes, method="POST")
                    with urllib.request.urlopen(req, timeout=300):
                        pass
                    envoyes += 1
                    break
                except (urllib.error.URLError, TimeoutError, ConnectionError, OSError):
                    time.sleep(3 * (essai + 1))
            else:
                raise SystemExit("Échec : un fichier n'a pas pu être renvoyé (vérifiez que les compartiments existent).")
    print(f"  fichiers renvoyés : {envoyes}")


if __name__ == "__main__":
    if sys.argv[1] == "copier":
        copier(*sys.argv[2:5])
    elif sys.argv[1] == "renvoyer":
        renvoyer(*sys.argv[2:5])
    elif sys.argv[1] == "verifier":
        verifier(*sys.argv[2:5])
    else:
        raise SystemExit("commande inconnue")
