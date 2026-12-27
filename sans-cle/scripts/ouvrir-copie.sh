#!/usr/bin/env bash
# Secours : ouvre une copie téléchargée depuis GitHub, avec la phrase secrète.
#   bash scripts/ouvrir-copie.sh copie-….tar.age ~/copie-al-fourqane
# Puis : scripts/restaurer.sh ~/copie-al-fourqane --base-neuve-confirmee (vers un projet Supabase NEUF)
set -euo pipefail
umask 077
ICI=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 2 ] && [ -f "$1" ] || { echo "Usage : ouvrir-copie.sh <copie.tar.age> <dossier vide>"; exit 1; }
mkdir -p "$2"; chmod 700 "$2"
[ -z "$(ls -A "$2")" ] || { echo "Refus : le dossier n'est pas vide."; exit 1; }
if [ -t 0 ]; then read -rsp "Phrase secrète : " P; echo; else IFS= read -r P || [ -n "$P" ]; fi
age -d -i <(printf '%s' "$P" | python3 -I "$ICI/phrase.py") "$1" | tar -C "$2" -xf - || { echo "La phrase ne correspond pas, ou la copie est abîmée."; rm -rf "${2:?}"/*; exit 1; }
[ -f "$2/base.dump" ] && echo "Copie ouverte. Ce dossier contient les données en clair : supprimez-le après usage."
