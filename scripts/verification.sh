#!/usr/bin/env bash
# Vérification hebdomadaire : relit depuis Google Drive la dernière copie RÉELLEMENT stockée,
# contrôle son empreinte, la déchiffre, la restaure dans une base vide et temporaire,
# puis compare chaque table et chaque fichier. La vraie base n'est jamais touchée :
# ce script ne reçoit même pas son adresse.
set -euo pipefail
umask 077

ICI=$(cd "$(dirname "$0")" && pwd)
PG_BIN=${PG_BIN:-/usr/lib/postgresql/17/bin}
SUPABASE_CLI=${SUPABASE_CLI:-supabase@2.119.0}

T=$(mktemp -d "${RUNNER_TEMP:-/tmp}/verification.XXXXXX")
W="$T/copie"
mkdir -p "$W"
ETAPE="démarrage"
NOM=""

terminer() {
  local code=$?
  set +e
  if [ "$code" -eq 0 ]; then
    python3 -I "$ICI/drive.py" verification-ok "$NOM" > /dev/null 2>&1 || code=1
  fi
  if [ "$code" -ne 0 ]; then
    echo "Échec à l'étape : $ETAPE"
    tail -c 3000 "$T/erreurs" > "$T/detail" 2>/dev/null
    python3 -I "$ICI/drive.py" verification-echec "$ETAPE" "$T/detail" > /dev/null 2>&1
  fi
  if [ -z "${VERIF_DB:-}" ] && [ -d "$T/projet/supabase" ]; then
    (cd "$T/projet" && npx --yes "$SUPABASE_CLI" stop --no-backup > /dev/null 2>&1)
  fi
  rm -rf "$T"
  exit "$code"
}
trap terminer EXIT
exec 2>> "$T/erreurs"

etape() {
  ETAPE=$1
  echo "Étape : $1"
}

for v in DRIVE_URL DRIVE_JETON_LECTURE BACKUP_PASSPHRASE; do
  [ -n "${!v:-}" ] || { echo "Réglage manquant : $v"; exit 1; }
done

etape "relecture depuis Google Drive et contrôle SHA-256"
python3 -I "$ICI/drive.py" telecharger "$T/copie.gpg" "$T/nom"
NOM=$(cat "$T/nom")

etape "déchiffrement"
gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt "$T/copie.gpg" \
  3< <(printf '%s' "$BACKUP_PASSPHRASE") | tar -C "$W" -xf -
rm -f "$T/copie.gpg"

etape "démarrage d'une base vide et temporaire"
if [ -n "${VERIF_DB:-}" ]; then
  SERVEUR=$VERIF_DB # utilisé seulement par les tests automatiques
else
  mkdir -p "$T/projet"
  (cd "$T/projet" && npx --yes "$SUPABASE_CLI" init --force > /dev/null &&
    sed -i 's/^major_version = .*/major_version = 17/' supabase/config.toml &&
    npx --yes "$SUPABASE_CLI" db start > /dev/null)
  SERVEUR="postgresql://supabase_admin:postgres@127.0.0.1:54322"
fi
"$PG_BIN/psql" "$SERVEUR/postgres" -qAtX -v ON_ERROR_STOP=1 -c "drop database if exists verification" -c "create database verification"
BASE="$SERVEUR/verification"
"$PG_BIN/psql" "$BASE" -qAtX -c "create schema if not exists extensions" \
  -c 'create extension if not exists pgcrypto with schema extensions' \
  -c 'create extension if not exists "uuid-ossp" with schema extensions' > /dev/null || true

etape "restauration"
set +e
"$PG_BIN/pg_restore" -d "$BASE" --no-owner "$W/base.dump" 2> "$T/restauration"
set -e
cat "$T/restauration" >> "$T/erreurs"
AVERTISSEMENTS=$(grep -c '^pg_restore: error:' "$T/restauration" || true)
echo "  objets non recréés (sans effet sur les données si les comptages concordent) : $AVERTISSEMENTS"

etape "comparaison des lignes, table par table"
"$PG_BIN/psql" "$BASE" -qAtX -v ON_ERROR_STOP=1 -f "$ICI/compter.sql" > "$T/recompte"
if ! diff -q "$W/lignes.tsv" "$T/recompte" > /dev/null; then
  diff "$W/lignes.tsv" "$T/recompte" | cut -d'|' -f1 | head -50 >> "$T/erreurs"
  exit 1
fi
echo "  $(wc -l < "$T/recompte" | tr -d ' ') tables identiques"

etape "comparaison des fichiers, un par un"
"$PG_BIN/psql" "$BASE" -qAtX -v ON_ERROR_STOP=1 -f "$ICI/objets.sql" > "$T/objets-restaures"
python3 -I "$ICI/fichiers.py" verifier "$W/fichiers.tsv" "$W/fichiers" "$T/objets-restaures"

ETAPE="fin"
echo "Vérification réussie : la copie $NOM est complète et restaurable."
