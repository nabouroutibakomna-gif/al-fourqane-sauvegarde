#!/usr/bin/env bash
# SECOURS, étape 1 : récupère une copie depuis Google Drive, contrôle son empreinte,
# la déchiffre et la LAISSE dans le dossier choisi. N'écrit dans aucune base.
#
#   DRIVE_URL=… DRIVE_JETON_LECTURE=… BACKUP_PASSPHRASE=… \
#     bash scripts/recuperer.sh <dossier-vide> [nom-de-la-copie]
#
# Sans nom, la copie valide la plus récente est prise.
# ATTENTION : le dossier contient ensuite les données personnelles EN CLAIR.
# À garder sur un ordinateur privé et à supprimer après la restauration.
set -euo pipefail
umask 077

ICI=$(cd "$(dirname "$0")" && pwd)
DEST=${1:-}
VOULUE=${2:-}

[ -n "$DEST" ] || { echo "Usage : recuperer.sh <dossier-vide> [nom-de-la-copie]"; exit 1; }
for v in DRIVE_URL DRIVE_JETON_LECTURE BACKUP_PASSPHRASE; do
  [ -n "${!v:-}" ] || { echo "Réglage manquant : $v"; exit 1; }
done
if [ -e "$DEST" ] && [ -n "$(ls -A "$DEST" 2> /dev/null)" ]; then
  echo "Refus : le dossier $DEST n'est pas vide."
  exit 1
fi
mkdir -p "$DEST"
chmod 700 "$DEST"

T=$(mktemp -d)
reussi=non
nettoyer() {
  rm -rf "$T"
  if [ "$reussi" != oui ]; then
    find "$DEST" -mindepth 1 -delete 2> /dev/null || true
    echo "Échec : rien n'a été gardé dans $DEST."
  fi
}
trap nettoyer EXIT

echo "1/2 Relecture depuis Google Drive (empreinte SHA-256 de chaque morceau et du tout)…"
python3 -I "$ICI/drive.py" telecharger "$T/copie.gpg" "$T/nom" "$VOULUE"

echo "2/2 Déchiffrement…"
gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt "$T/copie.gpg" \
  3< <(printf '%s' "$BACKUP_PASSPHRASE") | tar -C "$DEST" -xf -
for f in base.dump lignes.tsv fichiers.tsv objets.lst; do
  [ -f "$DEST/$f" ] || { echo "Copie incomplète : $f manque."; exit 1; }
done
cp "$T/nom" "$DEST/NOM-DE-LA-COPIE.txt"
reussi=oui

echo
echo "Copie $(cat "$DEST/NOM-DE-LA-COPIE.txt") récupérée dans : $DEST"
echo "  base.dump      la base (comptes, élèves, leçons, messages…)"
echo "  fichiers/      $(find "$DEST/fichiers" -type f 2> /dev/null | wc -l | tr -d ' ') fichiers (audios, photos, pièces jointes)"
echo "  fichiers.tsv   à quel nom correspond chaque fichier"
echo "  lignes.tsv     nombre de lignes de chaque table au moment de la copie"
echo
echo "Étape suivante : scripts/restaurer.sh (voir README, « Restaurer après un sinistre »)."
echo "Ces données sont EN CLAIR : supprimez ce dossier quand la restauration est finie."
