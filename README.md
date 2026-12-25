# Sauvegarde d'Al-Fourqane

Ce dépôt contient **seulement** le programme de sauvegarde. Il ne contient ni le code de
l'application, ni aucune donnée, ni aucun secret, ni aucune copie (même chiffrée).

## Ce qui se passe

| Quand | Programme | Ce qu'il fait |
|---|---|---|
| Chaque nuit, 3 h 07 | `sauvegarde.yml` (+ vérification immédiate après la toute première copie) | Photo cohérente de la base (comptes, élèves, messages…) et de tous les fichiers, chiffrée (AES-256, votre phrase secrète), envoyée par morceaux dans votre Google Drive. Chaque morceau est contrôlé (SHA-256) à l'arrivée. |
| Chaque dimanche, 5 h 07 | `verification.yml` | Démarre une base vide et temporaire (étape sans secret), relit depuis Drive la dernière copie **réellement stockée**, contrôle son empreinte, la déchiffre, la restaure dans une base vide et temporaire, compare chaque table et chaque fichier. La vraie base n'est jamais touchée. |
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
- Aucune action GitHub de tiers et aucun paquet npm : le code est récupéré avec `git`.
  Ce qui vient de l'extérieur, et rien d'autre :
  - les outils PostgreSQL 17 (dépôt officiel apt.postgresql.org), installés AVANT que les
    secrets n'arrivent ;
  - pour la vérification, l'image Docker officielle `supabase/postgres` (même version que la
    base réelle), démarrée et supprimée dans des étapes **sans aucun secret** ; elle tourne
    isolée dans son conteneur.
- Aucun artefact, aucun cache.
- Le journal est public : il n'affiche que les étapes. Les détails d'erreur partent par e-mail privé.
- Le script Google n'a que le droit `drive.file` : il ne voit que le dossier qu'il a créé.
- Deux codes distincts : écriture (dépôt) et lecture (vérification). Ils ne sont envoyés
  nulle part : on les affiche un par un dans le journal du script Google pour les copier.
- Rien ne se lance tant que la variable `SAUVEGARDE_ACTIVE` ne vaut pas `oui`.
- L'action « fin » est répétable : si la réponse de Google se perd, le nouvel essai reçoit l'état déjà décidé.

## Secrets GitHub (Settings → Secrets and variables → Actions)

| Secret | Où le trouver |
|---|---|
| `DRIVE_URL` | adresse de l'application web du script Google (Déployer → Gérer les déploiements) |
| `DRIVE_JETON_ECRITURE` | script Google → lancer `afficherCodeEcriture` → copier depuis le journal |
| `DRIVE_JETON_LECTURE` | script Google → lancer `afficherCodeLecture` → copier depuis le journal |
| `BACKUP_PASSPHRASE` | votre phrase secrète écrite sur papier |
| `BACKUP_DB_URL` | Supabase → **Connect** → **Session pooler** (port **5432**), avec le mot de passe de la base |
| `BACKUP_SERVICE_ROLE_KEY` | Supabase → Project Settings → API Keys → clé secrète (service_role) |

**`BACKUP_DB_URL` doit être l'adresse « Session pooler »** : elle ressemble à
`postgresql://postgres.<projet>:<mot de passe>@aws-…​.pooler.supabase.com:5432/postgres`.
- PAS « Direct connection » (`db.<projet>.supabase.co`) : elle n'existe qu'en IPv6, et les
  serveurs de GitHub n'ont pas d'IPv6.
- PAS « Transaction pooler » (port 6543) : il ne permet pas une copie cohérente.
- Si le mot de passe contient des signes comme `@ # / ?`, choisissez-en un nouveau fait
  seulement de lettres et de chiffres.

Le programme vérifie l'adresse avant de commencer et dit clairement ce qui ne va pas
(sans jamais afficher l'adresse).

Variables : `SAUVEGARDE_ACTIVE` (`oui` pour démarrer) et, facultative, `MORCEAU_MO`
(taille des morceaux, 8 par défaut).

## Ce qui n'est pas dans la copie

Les secrets rangés dans le coffre de Supabase (`vault`) et les tâches planifiées (`cron`) :
ils sont décrits dans les migrations de l'application et doivent être ressaisis après un sinistre.

## Restaurer après un sinistre

À faire sur un ordinateur (Linux, ou Windows avec WSL) qui a `git`, `python3`, `gpg` et les
outils PostgreSQL 17. Rien n'écrit dans la base actuelle par défaut.

1. **Récupérer la copie** (n'écrit dans aucune base) :
   ```
   DRIVE_URL=… DRIVE_JETON_LECTURE=… BACKUP_PASSPHRASE=… \
     bash scripts/recuperer.sh ~/copie-al-fourqane [nom-de-la-copie]
   ```
   La copie est relue depuis Drive, chaque empreinte est contrôlée, puis elle est déchiffrée
   dans le dossier choisi (dossier vide, privé). Sans nom, la plus récente copie valide.
   **Ce dossier contient les données en clair : à supprimer après la restauration.**
2. **Créer un projet Supabase neuf** (région eu-west-1) et y appliquer toutes les migrations
   de l'application (dépôt de l'application, `supabase/migrations`).
3. **Remettre les données et les fichiers** dans ce projet neuf :
   ```
   CIBLE_DB_URL=<Session pooler du NOUVEAU projet> \
   CIBLE_SUPABASE_URL=https://<nouveau projet>.supabase.co CIBLE_SERVICE_ROLE_KEY=… \
     bash scripts/restaurer.sh ~/copie-al-fourqane --base-neuve-confirmee
   ```
   Refus automatiques : sans `--base-neuve-confirmee` ; si la base contient déjà un compte ou
   un fichier ; si l'adresse est celle du projet actuel ; s'il manque une table (migrations).
   Sur un vrai projet, le rôle `postgres` n'a pas le droit d'écrire dans quelques tables
   internes (`storage.buckets_vectors`, `storage.vector_indexes`) : si elles sont vides dans la
   copie, elles sont laissées de côté ; sinon la restauration s'arrête AVANT d'écrire quoi que
   ce soit, avec un avertissement qui nomme ces tables.
   Le script vide les tables que les migrations ont pu remplir, remet toutes les lignes, compare
   chaque table avec la copie, renvoie chaque fichier vers le stockage, puis leur remet leurs
   propriétaires et dates d'origine. Si le renvoi des fichiers échoue, relancez avec
   `--fichiers-seulement`.
4. Ressaisir les secrets du coffre (`vault`), vérifier les tâches planifiées (`cron`), puis
   brancher Vercel sur le nouveau projet.
5. Supprimer le dossier de l'étape 1.

## Tests

`node --test tests/regles.test.mjs` et `sudo bash tests/bout-en-bout.sh` (données inventées).
