#!/usr/bin/env bash
# Sauvegarde de nuit SANS clé enregistrée : accès temporaire, copie, restauration d'essai dans une base vide,
# chiffrement avec le code public du propriétaire, dépôt dans GitHub (dépôt privé), accès refermé.
# Le journal ne montre que des étapes et des totaux.
set -euo pipefail
umask 077
ICI=$(cd "$(dirname "$0")" && pwd)
PG_BIN=${PG_BIN:-/usr/lib/postgresql/17/bin}
T=$(mktemp -d "${RUNNER_TEMP:-/tmp}/sauvegarde.XXXXXX")
W="$T/copie"; mkdir "$W"
ETAPE="démarrage"; OUVERT=non
terminer() {
  local code=$?
  set +e
  exec 1>&6
  [ "$OUVERT" = oui ] && { python3 -I "$ICI/acces.py" fermer || { echo "Accès non refermé à la main : il expire seul en 30 minutes."; code=1; }; }
  if [ "$code" -ne 0 ]; then
    echo "Échec à l'étape : $ETAPE"
    grep -aE '^(Échec|Refus|ATTENTION|psql: error|pg_dump: error)' "$T/erreurs" | sed -E 's/[0-9a-f]{64}/***/g' | tail -5
  fi
  rm -rf "$T"
  exit "$code"
}
exec 6>&1
trap terminer EXIT
trap '' PIPE
exec 2>> "$T/erreurs"
etape() { ETAPE=$1; echo "Étape : $1"; }

etape "contrôle des réglages"
[[ "${CODE_DE_FERMETURE:-}" =~ ^age1[02-9ac-hj-np-z]{58}$ ]] || { echo "Refus : le code de fermeture manque ou n'est pas bon." >&2; exit 1; }
case "$BASE_ESSAI" in *@127.0.0.1:*) ;; *) echo "Refus : l'essai se fait seulement dans une base locale." >&2; exit 1 ;; esac

etape "ouverture de l'accès temporaire"
OUVERT=oui
python3 -I "$ICI/acces.py" ouvrir "$T/mdp"
export PGPASSWORD; PGPASSWORD=$(cat "$T/mdp"); rm -f "$T/mdp"
export PGSSLMODE=${PGSSLMODE:-require} PGCONNECT_TIMEOUT=20

etape "connexion en lecture seule"
BASE=""
for essai in 1 2 3 4; do # le relais de Supabase peut mettre un instant à connaître le mot de passe de la nuit
  for hote in $BASE_HOTES; do
    a="host=$hote port=$BASE_PORT user=$BASE_ROLE dbname=postgres"
    if "$PG_BIN/psql" "$a" -qAtX -c 'select 1' > /dev/null; then BASE=$a; break 2; fi
  done
  sleep "${ATTENTE:-10}"
done
[ -n "$BASE" ] || { echo "Échec : connexion impossible." >&2; exit 1; }

etape "photo cohérente et comptage"
coproc PSQL { "$PG_BIN/psql" "$BASE" -qAtX -v ON_ERROR_STOP=1; }
PROC=$PSQL_PID
exec 4>&"${PSQL[1]}" 5<&"${PSQL[0]}"
eval "exec ${PSQL[1]}>&- ${PSQL[0]}<&-"
lire() { local l; while IFS= read -r -t 600 l <&5; do [ "$l" = "__fin__" ] && return 0; printf '%s\n' "$l"; done; return 1; }
printf '%s\n' "begin isolation level repeatable read read only;" "select pg_export_snapshot();" "select '__fin__';" >&4
PHOTO=$(lire); [ -n "$PHOTO" ]
{ cat "$ICI/compter.sql"; echo "select '__fin__';"; } >&4; lire > "$W/lignes.tsv"; [ -s "$W/lignes.tsv" ]
{ cat "$ICI/objets.sql"; echo "select '__fin__';"; } >&4; lire > "$W/objets.lst"

etape "copie de la base"
"$PG_BIN/pg_dump" "$BASE" --snapshot="$PHOTO" --format=custom --compress=6 \
  -n public -n private -n auth -n storage -n supabase_migrations -f "$W/base.dump"
echo "commit;" >&4; exec 4>&-; wait "$PROC"

etape "copie des fichiers"
python3 -I "$ICI/fichiers.py" copier "$W/objets.lst" "$W/fichiers" "$W/fichiers.tsv"

etape "fermeture de l'accès"
python3 -I "$ICI/acces.py" fermer; OUVERT=non
unset PGPASSWORD PGSSLMODE

etape "restauration d'essai dans une base vide et temporaire"
"$PG_BIN/psql" "$BASE_ESSAI/postgres" -qAtX -v ON_ERROR_STOP=1 -c "drop database if exists essai" -c "create database essai"
E="$BASE_ESSAI/essai"
"$PG_BIN/psql" "$E" -qAtX -c "create schema if not exists extensions" -c 'create extension if not exists pgcrypto with schema extensions' \
  -c 'create extension if not exists "uuid-ossp" with schema extensions' > /dev/null || true
"$PG_BIN/pg_restore" -d "$E" --no-owner "$W/base.dump" || true # jugée par la comparaison qui suit
"$PG_BIN/psql" "$E" -qAtX -v ON_ERROR_STOP=1 -f "$ICI/compter.sql" > "$T/recompte"
if ! cmp -s "$W/lignes.tsv" "$T/recompte"; then
  echo "Échec : tables différentes après restauration : $(diff "$W/lignes.tsv" "$T/recompte" | grep '^[<>]' | cut -d'|' -f1 | cut -c3- | sort -u | head -5 | tr '\n' ' ')" >&2; exit 1
fi
echo "  $(wc -l < "$T/recompte" | tr -d ' ') tables restaurées, mêmes nombres de lignes"
"$PG_BIN/psql" "$E" -qAtX -v ON_ERROR_STOP=1 -f "$ICI/objets.sql" > "$T/objets-restaures"
python3 -I "$ICI/fichiers.py" verifier "$W/fichiers.tsv" "$W/fichiers" "$T/objets-restaures"
"$PG_BIN/psql" "$BASE_ESSAI/postgres" -qAtX -c "drop database essai"

etape "chiffrement"
tar -C "$W" -cf - . | age -r "$CODE_DE_FERMETURE" -o "$T/copie.age"
cp "$W/lignes.tsv" "$T/lignes.tsv"; N=$(wc -l < "$W/objets.lst" | tr -d ' ')
rm -rf "$W"

etape "dépôt dans GitHub"
python3 -I "$ICI/depot.py" deposer "$T/copie.age" "$T/lignes.tsv" "$N" ${ACCEPTER_BAISSE:+accepter}
echo "Sauvegarde terminée."
