# Sauvegarde sans clé enregistrée (en essai, pas installée)

1. Chaque nuit, GitHub présente à Supabase une preuve d'identité signée, valable quelques minutes et une seule fois.
2. La porte d'entrée (`supabase/functions/sauvegarde-acces`) vérifie dépôt, branche et programme exacts, puis ouvre le rôle
   `sauvegarde_nuit` : lecture seule, mot de passe au hasard, 30 minutes au plus.
3. Copie, restauration d'essai dans une base vide, comparaison, chiffrement, dépôt dans le dépôt privé, accès refermé.
4. Seule la phrase secrète du propriétaire ouvre les copies (`scripts/ouvrir-copie.sh`). Phrase perdue = copies perdues.

Conservation : 30 jours + 12 mois, jamais moins de 7 copies valides. Une perte anormale marque la copie « suspecte ».
Pas dans la copie : les secrets du coffre `vault` et les tâches `cron`.
Limite connue : si le quota de minutes GitHub du dépôt privé est épuisé, la copie ne part pas, et GitHub ne prévient pas toujours.

Installation, seulement avec l'accord du propriétaire : `supabase/acces-sauvegarde.sql`, la fonction, `sauvegarde-nuit.yml`
et `scripts/` (dans `sauvegarde/scripts/`) dans `al-fourqane-`. Retrait : `supabase/acces-sauvegarde-retirer.sql`.
Essais : `tests/` (données inventées).
