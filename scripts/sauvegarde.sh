#!/usr/bin/env bash
# Copie complète et chiffrée d'Al-Fourqane (base + comptes + fichiers), déposée dans Google Drive.
# Le journal GitHub est PUBLIC : ce script n'affiche que des étapes, jamais de donnée.
# Les messages d'erreur détaillés partent seulement par e-mail privé au propriétaire.
set -euo pipefail
umask 077

ICI=$(cd "$(dirname "$0")" && pwd)
PG_BIN=${PG_BIN:-/usr/lib/postgresql/17/bin}
MODE=${1:-sauvegarde}

T=$(mktemp -d "${RUNNER_TEMP:-/tmp}/sauvegarde.XXXXXX")
W="$T/copie"
mkdir -p "$W"
ETAPE="démarrage"

terminer() {
  local code=$?
  set +e
  exec 1>&6 # le journal, même si l'erreur arrive pendant un envoi vers la base
  if [ "$code" -ne 0 ]; then
    echo "Échec à l'étape : $ETAPE"
    tail -c 3000 "$T/erreurs" > "$T/detail" 2>/dev/null
    python3 -I "$ICI/drive.py" signaler-echec "$ETAPE" "$T/detail" > /dev/null 2>&1
  fi
  rm -rf "$T"
  exit "$code"
}
exec 6>&1
trap terminer EXIT
trap '' PIPE
exec 2>> "$T/erreurs"

etape() {
  ETAPE=$1
  echo "Étape : $1"
}

exiger() {
  for v in "$@"; do
    [ -n "${!v:-}" ] || { echo "Réglage manquant : $v"; exit 1; }
  done
}

exiger DRIVE_URL DRIVE_JETON_ECRITURE DRIVE_JETON_LECTURE

if [ "$MODE" = "test-taille" ]; then
  etape "essai des tailles acceptées par Google (données au hasard)"
  python3 -I "$ICI/drive.py" test-taille
  exit 0
fi

exiger SUPABASE_DB_URL SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY BACKUP_PASSPHRASE

# Les serveurs de GitHub n'ont pas d'IPv6 : seule l'adresse « Session pooler » (port 5432) marche.
# Le message ne montre jamais l'adresse elle-même (elle contient le mot de passe).
etape "contrôle de l'adresse de la base"
if [ "${CONTROLE_ADRESSE:-oui}" != "non" ]; then # « non » seulement dans les tests automatiques
  python3 -I "$ICI/adresse.py" || exit 1
fi

# Une seule photo de la base : comptages, liste des fichiers et copie sont pris au même instant.
etape "ouverture d'une photo cohérente de la base"
coproc PSQL { "$PG_BIN/psql" "$SUPABASE_DB_URL" -qAtX -v ON_ERROR_STOP=1; }
PSQL_PROC=$PSQL_PID
exec 4>&"${PSQL[1]}" 5<&"${PSQL[0]}"
eval "exec ${PSQL[1]}>&- ${PSQL[0]}<&-" # seules les copies 4 et 5 restent ouvertes

lire_jusqua_fin() {
  local ligne
  while IFS= read -r -t 600 ligne <&5; do
    [ "$ligne" = "__fin__" ] && return 0
    printf '%s\n' "$ligne"
  done
  return 1
}

printf '%s\n' "begin isolation level repeatable read read only;" "select pg_export_snapshot();" "select '__fin__';" >&4
PHOTO=$(lire_jusqua_fin)
[ -n "$PHOTO" ]

etape "comptage des lignes"
{ cat "$ICI/compter.sql"; echo "select '__fin__';"; } >&4
lire_jusqua_fin > "$W/lignes.tsv"
[ -s "$W/lignes.tsv" ]

etape "liste des fichiers"
{ cat "$ICI/objets.sql"; echo "select '__fin__';"; } >&4
lire_jusqua_fin > "$W/objets.lst"

etape "copie de la base"
"$PG_BIN/pg_dump" "$SUPABASE_DB_URL" --snapshot="$PHOTO" --format=custom --compress=6 \
  -n public -n private -n auth -n storage -n supabase_migrations -f "$W/base.dump"
echo "commit;" >&4
exec 4>&-
wait "$PSQL_PROC"

etape "copie des fichiers"
python3 -I "$ICI/fichiers.py" copier "$W/objets.lst" "$W/fichiers" "$W/fichiers.tsv"

NFICHIERS=$(wc -l < "$W/objets.lst" | tr -d ' ')

etape "chiffrement"
cp "$W/lignes.tsv" "$T/lignes.tsv" # noms de tables et nombres seulement, pour les contrôles du script Google
tar -C "$W" -cf - . |
  gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 3 \
    --symmetric --cipher-algo AES256 --s2k-digest-algo SHA512 --s2k-count 65011712 \
    --compress-algo none -o "$T/copie.gpg" 3< <(printf '%s' "$BACKUP_PASSPHRASE")
rm -rf "$W"

etape "contrôle du déchiffrement avant envoi"
gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt "$T/copie.gpg" \
  3< <(printf '%s' "$BACKUP_PASSPHRASE") | tar -tf - > "$T/contenu"
grep -qx './base.dump' "$T/contenu"
grep -qx './lignes.tsv' "$T/contenu"
grep -qx './fichiers.tsv' "$T/contenu"

etape "envoi dans Google Drive, morceau par morceau"
NOM=$(date -u +%Y-%m-%dT%H-%M)
python3 -I "$ICI/drive.py" envoyer "$T/copie.gpg" "$NOM" "$T/lignes.tsv" "$NFICHIERS"
echo "Sauvegarde terminée."
