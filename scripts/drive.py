#!/usr/bin/env python3
"""Échanges avec le script Google qui garde les copies chiffrées.

Le journal de GitHub est public : ce programme n'affiche jamais de donnée,
seulement des étapes et des tailles d'essai.
"""
import base64
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request


class Echec(Exception):
    pass


def appel(demande, jeton_env, essais=4):
    demande = dict(demande, jeton=os.environ[jeton_env])
    corps = json.dumps(demande).encode()
    erreur = "inconnue"
    for n in range(essais):
        try:
            req = urllib.request.Request(
                os.environ["DRIVE_URL"], data=corps,
                headers={"Content-Type": "application/json"}, method="POST")
            # Google répond par une redirection : urllib la suit en GET, comme il faut.
            with urllib.request.urlopen(req, timeout=330) as r:
                rep = json.loads(r.read().decode())
            if rep.get("ok"):
                return rep
            erreur = str(rep.get("erreur", "refus"))
            if erreur in ("accès refusé", "cette copie existe déjà", "copie introuvable"):
                break
        except (urllib.error.URLError, TimeoutError, ConnectionError, json.JSONDecodeError, OSError) as e:
            erreur = type(e).__name__
        time.sleep(5 * (n + 1))
    raise Echec(erreur)


def sha(octets):
    return hashlib.sha256(octets).hexdigest()


def morceaux(chemin, taille):
    with open(chemin, "rb") as f:
        while True:
            bloc = f.read(taille)
            if not bloc:
                return
            yield bloc


def taille_morceau():
    mo = float(os.environ.get("MORCEAU_MO", "8"))
    return max(1, int(mo * 1024 * 1024))


def lire_comptages(chemin):
    """lignes.tsv : « schema.table|nombre » par ligne. Noms de tables et nombres seulement."""
    tables = {}
    with open(chemin) as f:
        for ligne in f:
            ligne = ligne.strip()
            if ligne:
                nom, n = ligne.rsplit("|", 1)
                tables[nom] = int(n)
    return tables


def envoyer(chemin, nom, comptages, fichiers):
    tables = lire_comptages(comptages)
    t = taille_morceau()
    empreintes = [sha(b) for b in morceaux(chemin, t)]
    h = hashlib.sha256()
    for b in morceaux(chemin, t):
        h.update(b)
    appel({"action": "debut", "nom": nom, "taille": os.path.getsize(chemin), "sha256": h.hexdigest(),
           "morceaux": len(empreintes), "empreintes": empreintes,
           "lignes": sum(tables.values()), "tables": tables, "fichiers": int(fichiers)}, "DRIVE_JETON_ECRITURE")
    for i, b in enumerate(morceaux(chemin, t)):
        appel({"action": "morceau", "nom": nom, "index": i,
               "donnees": base64.b64encode(b).decode()}, "DRIVE_JETON_ECRITURE")
        print(f"  morceau {i + 1}/{len(empreintes)} déposé et contrôlé")
    rep = appel({"action": "fin", "nom": nom}, "DRIVE_JETON_ECRITURE")
    sortie = os.environ.get("GITHUB_OUTPUT")
    if sortie:  # première vraie copie : la vérification est lancée tout de suite après
        with open(sortie, "a") as f:
            f.write(f"verifier={'false' if rep.get('dejaVerifiee') else 'true'}\n")
    if rep.get("etat") != "valide":
        print("Copie déposée mais jugée anormale : elle est gardée, rien n'a été effacé.")
        sys.exit(2)
    print("Copie déposée, contrôlée dans Drive et jugée valide.")


def telecharger(sortie, fichier_nom, voulue=""):
    liste = appel({"action": "liste"}, "DRIVE_JETON_LECTURE")["copies"]
    if not liste:
        raise Echec("aucune copie valide dans Drive")
    nom = liste[0]["nom"]
    if voulue:
        if voulue not in [c["nom"] for c in liste]:
            raise Echec("cette copie n'existe pas ou n'est pas valide")
        nom = voulue
    m = appel({"action": "manifeste", "nom": nom}, "DRIVE_JETON_LECTURE")["manifeste"]
    h = hashlib.sha256()
    with open(sortie, "wb") as f:
        for i in range(m["morceaux"]):
            b = base64.b64decode(appel({"action": "lire", "nom": nom, "index": i}, "DRIVE_JETON_LECTURE")["donnees"])
            if sha(b) != m["empreintes"][i]:
                raise Echec("morceau relu différent")
            f.write(b)
            h.update(b)
    if h.hexdigest() != m["sha256"] or os.path.getsize(sortie) != m["taille"]:
        raise Echec("copie relue différente")
    with open(fichier_nom, "w") as f:
        f.write(nom)
    print(f"Copie {nom} relue depuis Drive : empreinte SHA-256 identique.")


def test_taille():
    tailles = [int(x) for x in os.environ.get("TAILLES_MO", "1 2 4 8 12 16 24 32").split()]
    meilleur = 0
    try:
        for mo in tailles:
            b = os.urandom(mo * 1024 * 1024)  # données au hasard, aucune donnée réelle
            nom = f"test-{mo}"
            debut = time.time()
            try:
                appel({"action": "test", "nom": nom, "sha256": sha(b),
                       "donnees": base64.b64encode(b).decode()}, "DRIVE_JETON_ECRITURE", essais=2)
                relu = base64.b64decode(appel({"action": "lire", "test": True, "nom": nom},
                                              "DRIVE_JETON_LECTURE", essais=2)["donnees"])
            except Echec as e:
                print(f"{mo} Mo : refusé ({e})")
                break
            if sha(relu) != sha(b):
                print(f"{mo} Mo : relu différent")
                break
            meilleur = mo
            print(f"{mo} Mo : accepté et relu identique en {time.time() - debut:.0f} s")
    finally:
        try:
            appel({"action": "test-fin"}, "DRIVE_JETON_ECRITURE", essais=2)
        except Echec:
            pass
    print(f"Plus grand morceau accepté : {meilleur} Mo")
    if meilleur == 0:
        sys.exit(1)


def signaler(action, jeton_env, etape, chemin_detail, nom="", resultat="echec"):
    detail = ""
    if chemin_detail and os.path.exists(chemin_detail):
        with open(chemin_detail, errors="replace") as f:
            detail = f.read()[-3000:]
    appel({"action": action, "etape": etape, "detail": detail, "nom": nom, "resultat": resultat}, jeton_env, essais=2)


def main(args):
    commande = args[0]
    if commande == "envoyer":
        envoyer(*args[1:5])
    elif commande == "telecharger":
        telecharger(args[1], args[2], args[3] if len(args) > 3 else "")
    elif commande == "test-taille":
        test_taille()
    elif commande == "signaler-echec":
        jeton = "DRIVE_JETON_ECRITURE" if os.environ.get("DRIVE_JETON_ECRITURE") else "DRIVE_JETON_LECTURE"
        signaler("echec", jeton, args[1], args[2] if len(args) > 2 else "")
    elif commande == "verification-ok":
        signaler("verification", "DRIVE_JETON_LECTURE", "", "", args[1], "ok")
    elif commande == "verification-echec":
        signaler("verification", "DRIVE_JETON_LECTURE", args[1], args[2] if len(args) > 2 else "")
    else:
        raise SystemExit("commande inconnue")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Echec as e:
        print(f"Échec de l'échange avec Google Drive : {e}")
        sys.exit(1)
