#!/usr/bin/env python3
"""Range les copies chiffrées dans le dépôt GitHub PRIVÉ (rubrique « Releases », étiquette « sauvegardes »).

  depot.py deposer <copie.age> <lignes.tsv> <nombre de fichiers> [accepter]
Chaque copie = 2 fichiers : copie-DATE.valide.tar.age (ou .suspecte) et copie-DATE.json, déposé en dernier.
"""
import datetime
import hashlib
import json
import os
import re
import statistics
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

QUOTIDIENNES, MENSUELLES, MINIMUM = 30, 12, 7
TABLES = ["auth.users", "public.users", "public.students", "public.teacher_students", "public.daily_verses",
          "public.memorization_progress", "public.self_tests", "public.messages"]
NOM = re.compile(r"^copie-(\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d)\.(valide|suspecte)\.tar\.age$")
ETIQUETTE = "sauvegardes"


class SansJeton(urllib.request.HTTPRedirectHandler):
    """GitHub renvoie vers son stockage : le jeton ne doit pas suivre."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        n = super().redirect_request(req, fp, code, msg, headers, newurl)
        if n and urllib.parse.urlsplit(newurl).netloc != urllib.parse.urlsplit(req.full_url).netloc:
            n.headers.pop("Authorization", None)
            n.unredirected_hdrs.pop("Authorization", None)
        return n


OUVRIR = urllib.request.build_opener(SansJeton)


def api(methode, chemin, corps=None, brut=False, type_="application/json", essais=4):
    url = chemin if chemin.startswith("http") else os.environ.get("GITHUB_API_URL", "https://api.github.com") + chemin
    donnees = corps if isinstance(corps, bytes) or corps is None else json.dumps(corps).encode()
    for essai in range(essais):
        req = urllib.request.Request(url, data=donnees, method=methode, headers={
            "Authorization": "Bearer " + os.environ["GH_TOKEN"], "Content-Type": type_, "X-GitHub-Api-Version": "2022-11-28",
            "Accept": "application/octet-stream" if brut else "application/vnd.github+json"})
        try:
            with OUVRIR.open(req, timeout=600) as r:
                contenu = r.read()
            return contenu if brut else (json.loads(contenu) if contenu else None)
        except urllib.error.HTTPError as e:
            if e.code in (404, 422):
                raise
            erreur = e
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            erreur = e
        time.sleep(4 * (essai + 1))
    raise erreur


def evaluer(nouvelle, precedentes):
    """Mêmes règles que la version Google : une perte anormale rend la copie « suspecte »."""
    if not nouvelle["taille"] or not nouvelle["lignes"]:
        return "copie vide"
    avant = precedentes[0]["tables"] if precedentes else {}
    for t in TABLES:
        if t not in nouvelle["tables"]:
            return f"table {t} absente"
        a, n = avant.get(t, 0), nouvelle["tables"][t]
        if a and n == 0:
            return f"table {t} vide"
        if a and n < 0.8 * a:
            return f"table {t} : plus de 20 % de lignes en moins"
    if precedentes:
        for quoi in ("taille", "lignes"):
            if nouvelle[quoi] < 0.5 * statistics.median(p[quoi] for p in precedentes):
                return f"{quoi} deux fois plus petite que d'habitude"
    return ""


def a_supprimer(copies, maintenant):
    """copies : [(date 'AAAA-MM-JJTHH-MM-SS', etat)]. 30 jours + 12 mois, jamais moins de 7 valides."""
    valides = sorted((d for d, e in copies if e == "valide"), reverse=True)
    if len(valides) < MINIMUM:
        return []
    par_jour = {}
    for d in valides:
        par_jour.setdefault(d[:10], d)
    jours = sorted(par_jour, reverse=True)
    garder = set(valides[:MINIMUM]) | {par_jour[j] for j in jours[:QUOTIDIENNES]}
    mois = {}
    for j in jours:
        mois[j[:7]] = par_jour[j]  # le plus ancien jour du mois
    garder |= {mois[m] for m in sorted(mois, reverse=True)[:MENSUELLES]}
    retirer = [d for d in valides if d not in garder]
    for d, e in copies:
        age = (maintenant - datetime.datetime.strptime(d, "%Y-%m-%dT%H-%M-%S")).days
        if e != "valide" and age > (3 if e == "incomplete" else 30) and sum(v > d for v in valides) >= MINIMUM:
            retirer.append(d)
    return sorted(set(retirer))


def deposer(chemin, lignes, nfichiers, accepter=False):
    depot = "/repos/" + os.environ["GITHUB_REPOSITORY"]
    if api("GET", depot).get("private") is not True:
        raise SystemExit("Refus : le dépôt n'est pas privé, rien n'est déposé.")
    try:
        sortie = api("GET", f"{depot}/releases/tags/{ETIQUETTE}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        sortie = api("POST", f"{depot}/releases", {
            "tag_name": ETIQUETTE, "name": "Sauvegardes chiffrées (ne pas supprimer)", "make_latest": "false", "prerelease": True,
            "body": "Copies de nuit d'Al-Fourqane. Elles ne s'ouvrent qu'avec la phrase secrète du propriétaire."})

    def pieces():
        tout, page = [], 1
        while True:
            lot = api("GET", f"{depot}/releases/{sortie['id']}/assets?per_page=100&page={page}")
            tout += lot
            if len(lot) < 100:
                return {a["name"]: a for a in tout}
            page += 1

    presentes = pieces()
    copies = {}
    for nom, a in presentes.items():
        m = NOM.match(nom)
        if m:
            complete = a["state"] == "uploaded" and f"copie-{m[1]}.json" in presentes
            copies[m[1]] = m[2] if complete else "incomplete"
    recentes = sorted((d for d, e in copies.items() if e == "valide"), reverse=True)[:MINIMUM]
    precedentes = [json.loads(api("GET", presentes[f"copie-{d}.json"]["url"], brut=True)) for d in recentes]

    with open(chemin, "rb") as f:
        contenu = f.read()
    with open(lignes) as f:
        tables = {t: int(n) for t, n in (x.rstrip("\n").split("|") for x in f)}
    maintenant = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    date = maintenant.strftime("%Y-%m-%dT%H-%M-%S")
    fiche = {"date": date, "taille": len(contenu), "sha256": hashlib.sha256(contenu).hexdigest(),
             "lignes": sum(tables.values()), "fichiers": int(nfichiers), "tables": tables}
    raison = evaluer(fiche, precedentes)
    etat = "suspecte" if raison and not (accepter and precedentes) else "valide"
    fiche.update(etat=etat, raison=raison)

    envoi = sortie["upload_url"].split("{")[0] + "?name="
    nom = f"copie-{date}.{etat}.tar.age"
    piece = api("POST", envoi + nom, contenu, type_="application/octet-stream", essais=1)
    if hashlib.sha256(api("GET", piece["url"], brut=True)).hexdigest() != fiche["sha256"]:
        api("DELETE", piece["url"])
        raise SystemExit("Échec : la copie relue depuis GitHub est différente.")
    api("POST", envoi + f"copie-{date}.json", json.dumps(fiche).encode(), essais=1)
    print(f"  copie déposée, relue et identique ({len(contenu) / 1e6:.1f} Mo)")
    if etat == "suspecte":
        raise SystemExit(f"ATTENTION : copie suspecte ({raison}). Elle est gardée, aucune ancienne copie n'est effacée.")
    copies[date] = "valide"
    retirer = a_supprimer(list(copies.items()), maintenant)
    for d in retirer:
        for nom, a in presentes.items():
            if nom.startswith(f"copie-{d}."):
                api("DELETE", a["url"])
    print(f"  copies valides gardées : {sum(e == 'valide' for d, e in copies.items() if d not in retirer)}")


if __name__ == "__main__":
    if sys.argv[1] == "deposer":
        deposer(*sys.argv[2:5], accepter=sys.argv[5:] == ["accepter"])
    else:
        raise SystemExit("commande inconnue")
