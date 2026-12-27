#!/usr/bin/env bash
# SECOURS, étape 2 : remet une copie récupérée (scripts/recuperer.sh) dans une base NEUVE.
#
#   CIBLE_DB_URL=…                      adresse de la NOUVELLE base (projet Supabase neuf,
#                                       migrations de l'application déjà appliquées)
#   CIBLE_SUPABASE_URL=… CIBLE_SERVICE_ROLE_KEY=…   (facultatif) pour renvoyer les fichiers
#   bash scripts/restaurer.sh <dossier-récupéré> --base-neuve-confirmee
#
# Protections :
#   - sans --base-neuve-confirmee, rien n'est fait ;
#   - refus si la base contient déjà un compte (auth.users) ou un fichier (storage.objects) ;
#   - refus si l'adresse est celle du projet actuel (jqxutboljomrrgmgwhke), sauf si vous ajoutez
#     --accepter-projet-actuel (seulement s'il a été vidé, et avec l'accord du porteur de projet) ;
#   - refus s'il manque une table : appliquez d'abord les migrations de l'application.
#
#   bash scripts/restaurer.sh <dossier> --fichiers-seulement   renvoie seulement les fichiers
#   (si la base a déjà été remise et que le renvoi des fichiers avait échoué).
set -euo pipefail
umask 077

ICI=$(cd "$(dirname "$0")" && pwd)
PG_BIN=${PG_BIN:-/usr/lib/postgresql/17/bin}
PROJET_ACTUEL=jqxutboljomrrgmgwhke
SRC=${1:-}
shift || true
CONFIRME=non
PROJET_OK=non
FICHIERS_SEULS=non
for a in "$@"; do
  case "$a" in
    --base-neuve-confirmee) CONFIRME=oui ;;
    --accepter-projet-actuel) PROJET_OK=oui ;;
    --fichiers-seulement) FICHIERS_SEULS=oui ;;
    *) echo "Option inconnue : $a"; exit 1 ;;
  esac
done

[ -n "$SRC" ] && [ -f "$SRC/base.dump" ] || { echo "Usage : restaurer.sh <dossier-récupéré> --base-neuve-confirmee"; exit 1; }
[ -n "${CIBLE_DB_URL:-}" ] || { echo "Réglage manquant : CIBLE_DB_URL (adresse de la NOUVELLE base)"; exit 1; }
if [ "$CONFIRME" != oui ] && [ "$FICHIERS_SEULS" != oui ]; then
  echo "Rien n'a été fait. Ajoutez --base-neuve-confirmee si CIBLE_DB_URL est bien une base NEUVE."
  exit 1
fi
if [[ "$CIBLE_DB_URL" == *"$PROJET_ACTUEL"* ]] && [ "$PROJET_OK" != oui ]; then
  echo "Refus : cette adresse est celle de la base ACTUELLE d'Al-Fourqane. Restaurez dans un projet neuf."
  exit 1
fi

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
psql_cible() { "$PG_BIN/psql" "$CIBLE_DB_URL" -qAtX -v ON_ERROR_STOP=1 "$@"; }

# --- Liste de ce qui sera remis (les tables internes de Supabase sont laissées aux migrations) ---
"$PG_BIN/pg_restore" -l "$SRC/base.dump" > "$T/tout.lst"
awk '
  $4 == "TABLE" && $5 == "DATA" {
    t = $6 "." $7
    if ($6 == "supabase_migrations" || t == "auth.schema_migrations" || t == "storage.migrations" || t == "storage.objects") next
    print; next
  }
  $4 == "SEQUENCE" && $5 == "SET" { print; next }
' "$T/tout.lst" > "$T/a-remettre.lst"
awk '$4 == "TABLE" && $5 == "DATA" { print $6 "." $7 }' "$T/a-remettre.lst" | sort -u > "$T/tables.txt"

if [ "$FICHIERS_SEULS" != oui ]; then
  echo "1/4 Contrôles de la base cible…"
  vide=$(psql_cible -c "select (select count(*) from auth.users) + (select count(*) from storage.objects)") || {
    echo "Refus : la base cible n'est pas une base Supabase prête (auth.users ou storage.objects introuvable)."
    exit 1
  }
  if [ "$vide" != "0" ]; then
    echo "Refus : la base cible contient déjà des comptes ou des fichiers. Elle n'est pas neuve."
    exit 1
  fi
  python3 -I - "$T/tables.txt" > "$T/existe.sql" << 'PY'
import sys
noms = [l.strip() for l in open(sys.argv[1]) if l.strip()]
print("select string_agg(n, ' ') from (values " + ", ".join(
    "('" + n.replace("'", "''") + "')" for n in noms) + ") v(n) where to_regclass(quote_ident(split_part(n, '.', 1)) || '.' || quote_ident(split_part(n, '.', 2))) is null;")
PY
  manquantes=$(psql_cible -f "$T/existe.sql")
  if [ -n "$manquantes" ]; then
    echo "Refus : tables absentes de la base cible ($(echo "$manquantes" | wc -w | tr -d ' ')). Appliquez d'abord toutes les migrations de l'application."
    exit 1
  fi

  # Sur un vrai projet Supabase, le rôle postgres n'a pas tous les droits sur certaines tables
  # internes (par exemple storage.buckets_vectors et storage.vector_indexes). Une telle table est
  # laissée de côté si elle est VIDE dans la copie ; sinon on s'arrête AVANT de rien écrire.
  python3 -I - "$T/tables.txt" > "$T/droits.sql" << 'PY'
import sys
noms = [l.strip() for l in open(sys.argv[1]) if l.strip()]
print("select n from (values " + ", ".join("('" + n.replace("'", "''") + "')" for n in noms) + ") v(n) "
      "where not (has_table_privilege(quote_ident(split_part(n, '.', 1)) || '.' || quote_ident(split_part(n, '.', 2)), 'TRUNCATE') "
      "and has_table_privilege(quote_ident(split_part(n, '.', 1)) || '.' || quote_ident(split_part(n, '.', 2)), 'INSERT')) order by n;")
PY
  psql_cible -f "$T/droits.sql" > "$T/sans-droits.txt"
  if [ -s "$T/sans-droits.txt" ]; then
    : > "$T/bloquantes.txt"
    while IFS= read -r t; do
      n=$(awk -F'|' -v t="$t" '$1 == t { print $2 }' "$SRC/lignes.tsv")
      if [ "${n:-0}" = 0 ]; then
        echo "  $t : pas de droit d'écriture pour ce rôle, mais vide dans la copie → laissée de côté."
      else
        echo "$t ($n lignes dans la copie)" >> "$T/bloquantes.txt"
      fi
    done < "$T/sans-droits.txt"
    if [ -s "$T/bloquantes.txt" ]; then
      echo "ATTENTION — restauration arrêtée, RIEN n'a été écrit dans la base cible."
      echo "Ces tables contiennent des données dans la copie, mais ce rôle n'a pas le droit de les remplir :"
      sed 's/^/  - /' "$T/bloquantes.txt"
      echo "Demandez au support Supabase de vous donner ces droits, ou de remettre ces tables vous-même."
      exit 1
    fi
    # Retire ces tables vides de la liste à remettre.
    awk 'NR == FNR { sans[$0]; next } !($4 == "TABLE" && $5 == "DATA" && (($6 "." $7) in sans))' \
      "$T/sans-droits.txt" "$T/a-remettre.lst" > "$T/a-remettre.2" && mv "$T/a-remettre.2" "$T/a-remettre.lst"
    grep -vxF -f "$T/sans-droits.txt" "$T/tables.txt" > "$T/tables.2" || true
    mv "$T/tables.2" "$T/tables.txt"
  fi

  echo "2/4 Remise des données ($(wc -l < "$T/tables.txt" | tr -d ' ') tables)…"
  # Les migrations ont pu remplir certaines tables (versets, compartiments…) : on les vide d'abord
  # pour remettre exactement le contenu de la copie. La base est vérifiée neuve juste au-dessus.
  python3 -I - "$T/tables.txt" > "$T/vider.sql" << 'PY'
import sys
q = lambda s: '"' + s.replace('"', '""') + '"'
noms = [l.strip().split(".", 1) for l in open(sys.argv[1]) if l.strip()]
print("set session_replication_role = replica;")
print("truncate table " + ", ".join(q(s) + "." + q(t) for s, t in noms) + " cascade;")
PY
  psql_cible -f "$T/vider.sql"
  PGOPTIONS="-c session_replication_role=replica" "$PG_BIN/pg_restore" -d "$CIBLE_DB_URL" --data-only --no-owner \
    --exit-on-error --single-transaction -L "$T/a-remettre.lst" "$SRC/base.dump"

  echo "3/4 Contrôle : nombre de lignes, table par table…"
  "$PG_BIN/psql" "$CIBLE_DB_URL" -qAtX -v ON_ERROR_STOP=1 -f "$ICI/compter.sql" > "$T/recompte"
  garder() { awk -F'|' 'NR == FNR { k[$1]; next } ($1 in k)' "$T/tables.txt" "$1" | sort; }
  garder "$SRC/lignes.tsv" > "$T/attendu"
  garder "$T/recompte" > "$T/obtenu"
  if ! diff -q "$T/attendu" "$T/obtenu" > /dev/null; then
    echo "ATTENTION : des tables diffèrent de la copie :"
    diff "$T/attendu" "$T/obtenu" | grep '^[<>]' | cut -d'|' -f1 | sort -u | head -20
    exit 1
  fi
  echo "  $(wc -l < "$T/obtenu" | tr -d ' ') tables identiques à la copie."
fi

echo "4/4 Fichiers (audios, photos, pièces jointes)…"
if [ -z "${CIBLE_SUPABASE_URL:-}" ] || [ -z "${CIBLE_SERVICE_ROLE_KEY:-}" ]; then
  echo "  NON renvoyés : CIBLE_SUPABASE_URL et CIBLE_SERVICE_ROLE_KEY ne sont pas donnés."
  echo "  Relancez plus tard avec ces deux réglages et --fichiers-seulement."
  exit 0
fi
if [[ "$CIBLE_SUPABASE_URL" == *"$PROJET_ACTUEL"* ]] && [ "$PROJET_OK" != oui ]; then
  echo "Refus : CIBLE_SUPABASE_URL est le projet ACTUEL."
  exit 1
fi
# Les lignes d'origine de storage.objects vont dans une table de travail : le stockage recrée
# les siennes à l'envoi, puis on lui remet les propriétaires et les dates d'origine.
psql_cible -c "drop schema if exists restauration cascade" -c "create schema restauration" \
  -c "create table restauration.objets (like storage.objects)"
"$PG_BIN/pg_restore" --data-only -n storage -t objects -f - "$SRC/base.dump" |
  sed 's/^COPY storage\.objects /COPY restauration.objets /' > "$T/objets.sql"
psql_cible -f "$T/objets.sql" > /dev/null
psql_cible -c "select bucket_id || ' ' || encode(convert_to(name, 'UTF8'), 'hex') || ' ' ||
  coalesce(metadata->>'mimetype', 'application/octet-stream') from restauration.objets" > "$T/types.lst"
python3 -I "$ICI/fichiers.py" renvoyer "$SRC/fichiers.tsv" "$SRC/fichiers" "$T/types.lst"
psql_cible << 'SQL'
do $$
declare
  cols text;
begin
  select string_agg(format('%1$I = r.%1$I', c), ', ') into cols
  from unnest(array['owner', 'owner_id', 'created_at', 'updated_at', 'last_accessed_at', 'user_metadata']) c
  where exists (select 1 from information_schema.columns
                where table_schema = 'storage' and table_name = 'objects' and column_name = c);
  if cols is not null then
    execute 'update storage.objects o set ' || cols ||
            ' from restauration.objets r where r.bucket_id = o.bucket_id and r.name = o.name';
  end if;
end $$;
drop schema restauration cascade;
SQL
attendus=$(awk -F'\t' '$3 != "absent"' "$SRC/fichiers.tsv" | wc -l | tr -d ' ')
absents=$(awk -F'\t' '$3 == "absent"' "$SRC/fichiers.tsv" | wc -l | tr -d ' ')
[ "$absents" = 0 ] || echo "  $absents fichier(s) déjà absent(s) du stockage au moment de la copie : non recréé(s)."
presents=$(psql_cible -c "select count(*) from storage.objects")
echo "  fichiers dans le stockage : $presents / $attendus attendus"
[ "$presents" = "$attendus" ] || { echo "ATTENTION : il manque des fichiers."; exit 1; }
echo "Restauration terminée. Pensez ensuite : secrets du coffre (vault), tâches planifiées (cron), Vercel."
