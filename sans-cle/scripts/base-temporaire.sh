#!/usr/bin/env bash
# Base PostgreSQL vide et temporaire (image officielle de Supabase), pour la vérification.
# Ce script ne reçoit AUCUN secret : il est lancé dans une étape séparée, avant et après
# la relecture de la copie. Aucun programme npm n'est exécuté : seulement une image Docker,
# isolée du reste de la machine.
#   bash scripts/base-temporaire.sh demarrer
#   bash scripts/base-temporaire.sh arreter
set -euo pipefail

IMAGE=${IMAGE_POSTGRES:-supabase/postgres:17.11.0.018} # même version que la base réelle (17.11)
NOM=al-fourqane-verification

case "${1:-}" in
  demarrer)
    if env | grep -qE '^(BACKUP_|DRIVE_|SUPABASE_SERVICE)'; then
      echo "Refus : un secret est présent dans l'environnement de cette étape."
      exit 1
    fi
    docker rm -f "$NOM" > /dev/null 2>&1 || true
    docker pull -q "$IMAGE" > /dev/null
    docker run -d --name "$NOM" -p 127.0.0.1:54322:5432 -e POSTGRES_PASSWORD=postgres "$IMAGE" > /dev/null
    for _ in $(seq 120); do
      if docker exec "$NOM" pg_isready -U postgres -h 127.0.0.1 > /dev/null 2>&1 &&
        PGPASSWORD=postgres psql -h 127.0.0.1 -p 54322 -U supabase_admin -d postgres -qAtX -c 'select 1' > /dev/null 2>&1; then
        echo "Base temporaire prête."
        exit 0
      fi
      sleep 2
    done
    echo "La base temporaire n'a pas démarré."
    exit 1
    ;;
  arreter)
    docker rm -f "$NOM" > /dev/null 2>&1 || true
    echo "Base temporaire supprimée."
    ;;
  *)
    echo "Usage : base-temporaire.sh demarrer|arreter"
    exit 1
    ;;
esac
