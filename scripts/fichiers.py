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


def lire_liste(chemin):
    objets = []
    with open(chemin) as f:
        for ligne in f:
            ligne = ligne.rstrip("\n")
            if ligne:
                bucket, nom_hex = ligne.split(" ", 1)
                objets.append((bucket, nom_hex))
    return objets


def telecharger(url, cle):
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + cle, "apikey": cle})
    with urllib.request.urlopen(req, timeout=300) as r:
        return r.read()


def copier(liste, dossier, sortie):
    base = os.environ["SUPABASE_URL"].rstrip("/")
    cle = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
    os.makedirs(dossier, exist_ok=True)
    absents = 0
    objets = lire_liste(liste)
    with open(sortie, "w") as out:
        for i, (bucket, nom_hex) in enumerate(objets, 1):
            nom = bytes.fromhex(nom_hex).decode("utf-8")
            url = f"{base}/storage/v1/object/{urllib.parse.quote(bucket)}/{urllib.parse.quote(nom, safe='/')}"
            contenu = None
            for essai in range(4):
                try:
                    contenu = telecharger(url, cle)
                    break
                except urllib.error.HTTPError as e:
                    if e.code in (400, 404):  # le fichier n'existe plus dans le stockage
                        break
                    time.sleep(3 * (essai + 1))
                except (urllib.error.URLError, TimeoutError, ConnectionError, OSError):
                    time.sleep(3 * (essai + 1))
            else:
                raise SystemExit("Échec : un fichier n'a pas pu être téléchargé")
            numero = f"{i:06d}"
            if contenu is None:
                absents += 1
                out.write(f"{bucket}\t{nom_hex}\tabsent\t-\t0\n")
                continue
            with open(os.path.join(dossier, numero), "wb") as f:
                f.write(contenu)
            out.write(f"{bucket}\t{nom_hex}\t{numero}\t{hashlib.sha256(contenu).hexdigest()}\t{len(contenu)}\n")
    print(f"Fichiers copiés : {len(objets) - absents} ; déjà absents du stockage : {absents}")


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


if __name__ == "__main__":
    if sys.argv[1] == "copier":
        copier(*sys.argv[2:5])
    elif sys.argv[1] == "verifier":
        verifier(*sys.argv[2:5])
    else:
        raise SystemExit("commande inconnue")
