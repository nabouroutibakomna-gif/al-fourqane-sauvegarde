# Sauvegarde d'Al-Fourqane

Ce dépôt contient **seulement** le programme de sauvegarde. Il ne contient ni le code de
l'application, ni aucune donnée, ni aucun secret, ni aucune copie (même chiffrée).

## Ce qui se passe

| Quand | Programme | Ce qu'il fait |
|---|---|---|
| Chaque nuit, 3 h 07 | `sauvegarde.yml` (+ vérification immédiate après la toute première copie) | Photo cohérente de la base (comptes, élèves, messages…) et de tous les fichiers, chiffrée (AES-256, votre phrase secrète), envoyée par morceaux dans votre Google Drive. Chaque morceau est contrôlé (SHA-256) à l'arrivée. |
| Chaque dimanche, 5 h 07 | `verification.yml` | Relit depuis Drive la dernière copie **réellement stockée**, contrôle son empreinte, la déchiffre, la restaure dans une base vide et temporaire, compare chaque table et chaque fichier. La vraie base n'est jamais touchée. |
| Le 1er et le 15 du mois | `maintien.yml` | Écrit la date dans `etat/dernier-passage.txt` et réactive les programmes, pour que GitHub ne les arrête pas après 60 jours. |
| Chaque matin, 10 h | script Google | Vous écrit si aucune copie n'est arrivée depuis 30 h, si aucune vérification n'a réussi depuis 8 jours, ou s'il reste moins de 2 Go dans Drive. |

## Conservation (script Google)

- Une copie par jour pendant 30 jours (la plus récente du jour ; plusieurs lancements le même
  jour ne chassent jamais les jours précédents) et 1 copie par mois pendant 12 mois.
- Jamais moins de 7 copies valides.
- Copie **suspecte** (gardée, signalée par e-mail, **aucun effacement**) si elle est vide,
  incomplète, deux fois plus petite que les précédentes, ou si l'une de ces tables est vidée ou
  perd plus de 20 % par rapport à la dernière copie valide : `auth.users`, `users`, `students`,
  `teacher_students`, `daily_verses`, `memorization_progress`, `self_tests`, `messages`.
- Baisse normale (départ d'élèves…) : les copies restent suspectes tant que vous n'avez pas,
  vous-même, dans l'éditeur du script Google, lancé `voirCopiesSuspectes` puis
  `accepterDerniereCopieSuspecte` (ou `accepterCopie("nom")`). La copie acceptée devient la
  nouvelle référence. Ces fonctions ne sont jamais lancées toutes seules.
- Les copies effacées passent par la corbeille de Drive (récupérables 30 jours). La corbeille
  compte dans l'espace utilisé : le calcul de l'espace libre l'inclut. Si la place manque pour
  une nouvelle copie, seules les copies déjà mises à la corbeille par ces règles sont effacées
  pour de bon, les plus anciennes d'abord, juste ce qu'il faut. Sinon la copie est refusée.

## Sécurité

- Lancement uniquement par l'horaire ou à la main par le propriétaire. Aucun déclenchement
  par une demande de modification (pull request).
- Aucun outil extérieur : le code est récupéré avec `git`. Aucun artefact, aucun cache.
- Le journal est public : il n'affiche que les étapes. Les détails d'erreur partent par e-mail privé.
- Le script Google n'a que le droit `drive.file` : il ne voit que le dossier qu'il a créé.
- Deux codes distincts : écriture (dépôt) et lecture (vérification). Ils ne sont envoyés
  nulle part : on les affiche un par un dans le journal du script Google pour les copier.
- Rien ne se lance tant que la variable `SAUVEGARDE_ACTIVE` ne vaut pas `oui`.

## Secrets GitHub (Settings → Secrets and variables → Actions)

`DRIVE_URL`, `DRIVE_JETON_ECRITURE`, `DRIVE_JETON_LECTURE`, `BACKUP_PASSPHRASE`,
`BACKUP_DB_URL`, `BACKUP_SERVICE_ROLE_KEY`.
Variables : `SAUVEGARDE_ACTIVE` (`oui` pour démarrer) et, facultative, `MORCEAU_MO` (taille des morceaux, 8 par défaut).

## Ce qui n'est pas dans la copie

Les secrets rangés dans le coffre de Supabase (`vault`) et les tâches planifiées (`cron`) :
ils sont décrits dans les migrations de l'application et doivent être ressaisis après un sinistre.

## Restaurer après un sinistre

1. Créer un nouveau projet Supabase (région eu-west-1) et y appliquer les migrations de l'application.
2. Lancer `scripts/verification.sh` sur un ordinateur pour récupérer et déchiffrer la copie
   (ou télécharger les morceaux du dossier Drive, les mettre bout à bout dans l'ordre, puis
   `gpg --decrypt copie.gpg | tar -xf -`).
3. `pg_restore --data-only --disable-triggers` du fichier `base.dump`, puis renvoyer les fichiers
   listés dans `fichiers.tsv` vers le stockage.
4. Ressaisir les secrets du coffre et vérifier les tâches planifiées.

## Tests

`node --test tests/regles.test.mjs` et `sudo bash tests/bout-en-bout.sh` (données inventées).
