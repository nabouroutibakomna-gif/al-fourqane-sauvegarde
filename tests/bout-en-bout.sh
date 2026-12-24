#!/usr/bin/env bash
# Test de bout en bout, entièrement local : fausse base PostgreSQL (données inventées),
# faux stockage, faux Google Drive (le vrai Code.gs dans un simulateur).
# Usage : sudo bash tests/bout-en-bout.sh   (crée un serveur PostgreSQL temporaire)
set -euo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
DEPOT=$(cd "$ICI/.." && pwd)
NODE=${NODE:-node}
PG_BIN=${PG_BIN:-$(dirname "$(readlink -f "$(command -v pg_dump)")")}
[ -x "$PG_BIN/initdb" ] || PG_BIN=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
export PG_BIN

T=$(mktemp -d /tmp/e2e.XXXXXX)
chmod 755 "$T"
ok() { echo "  ✔ $1"; }
ko() { echo "  ✘ $1"; exit 1; }
arreter() {
  [ -n "${SIM:-}" ] && kill "$SIM" 2> /dev/null || true
  runuser -u postgres -- "$PG_BIN/pg_ctl" -D "$T/pg" -m immediate stop > /dev/null 2>&1 || true
  rm -rf "$T"
}
trap arreter EXIT

echo "Préparation d'une fausse base (données inventées)"
mkdir "$T/pg" && chown postgres "$T/pg"
runuser -u postgres -- "$PG_BIN/initdb" -D "$T/pg" -A trust -U postgres > /dev/null
runuser -u postgres -- "$PG_BIN/pg_ctl" -D "$T/pg" -o "-p 55432 -k $T/pg" -l "$T/pg/journal.log" start > /dev/null
PROD="postgresql://postgres@127.0.0.1:55432/postgres"
"$PG_BIN/psql" "$PROD" -qX -v ON_ERROR_STOP=1 <<'SQL'
create schema auth; create schema storage; create schema private; create schema supabase_migrations;
create table auth.users (id uuid primary key default gen_random_uuid(), email text);
create table storage.objects (id serial primary key, bucket_id text, name text);
create table supabase_migrations.schema_migrations (version text primary key, statements text[]);
create table public.profiles (id uuid primary key references auth.users(id), full_name text);
create table public.messages (id bigserial primary key, sender uuid references auth.users(id), body text);
create table public.quran_verses (id int primary key, text_uthmani text);
create table private.reglages (k text primary key, v text);
create table public.users (id uuid primary key references auth.users(id));
create table public.students (id uuid primary key references auth.users(id));
create table public.teacher_students (id serial primary key, student uuid);
create table public.daily_verses (id serial primary key, student uuid, verses text);
create table public.memorization_progress (id serial primary key, student uuid);
create table public.self_tests (id serial primary key, student uuid);
create table public.notifications (id serial primary key, body text);
insert into auth.users (email) select 'eleve' || g || '@exemple.test' from generate_series(1, 49) g;
insert into public.profiles select id, 'Élève ' || email from auth.users;
insert into public.messages (sender, body) select id, 'السلام عليكم ' || email from auth.users, generate_series(1, 20);
insert into public.quran_verses select g, 'آية ' || g from generate_series(1, 6236) g;
insert into private.reglages values ('a', 'b');
insert into public.users select id from auth.users;
insert into public.students select id from auth.users;
insert into public.teacher_students (student) select id from auth.users;
insert into public.daily_verses (student, verses) select id, '114:1-3' from auth.users, generate_series(1, 30);
insert into public.memorization_progress (student) select id from auth.users, generate_series(1, 35);
insert into public.self_tests (student) select id from auth.users, generate_series(1, 40);
insert into public.notifications (body) select 'notif' from generate_series(1, 9987);
insert into supabase_migrations.schema_migrations values ('1', array['select 1']);
insert into storage.objects (bucket_id, name) values
  ('avatars', 'u1/photo.jpg'), ('recitations', 'u2/تلاوة 1.webm'), ('reading-audio', 'lecon/une page.mp3'),
  ('avatars', 'u3/fantome.jpg');
SQL
mkdir -p "$T/stockage/avatars/u1" "$T/stockage/recitations/u2" "$T/stockage/reading-audio/lecon"
head -c 300000 /dev/urandom > "$T/stockage/avatars/u1/photo.jpg"
head -c 2500000 /dev/urandom > "$T/stockage/recitations/u2/تلاوة 1.webm"
head -c 1200 /dev/urandom > "$T/stockage/reading-audio/lecon/une page.mp3"
ok "fausse base : 49 comptes, 980 messages, 6236 versets, 4 fichiers dont 1 déjà absent du stockage"

demarrer_simulateur() {
  [ -n "${SIM:-}" ] && kill "$SIM" 2> /dev/null && wait "$SIM" 2> /dev/null || true
  "$NODE" "$ICI/serveur.mjs" 58080 "$T/codes.json" "$T/stockage" > "$T/sim.log" 2>&1 &
  SIM=$!
  for _ in $(seq 50); do [ -s "$T/codes.json" ] && break; sleep 0.1; done
  export DRIVE_JETON_ECRITURE DRIVE_JETON_LECTURE
  DRIVE_JETON_ECRITURE=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["ecriture"])' "$T/codes.json")
  DRIVE_JETON_LECTURE=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["lecture"])' "$T/codes.json")
  rm -f "$T/codes.json"
}
etat() { curl -s http://127.0.0.1:58080/etat; }

export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
export DRIVE_URL=http://127.0.0.1:58080/exec
export SUPABASE_DB_URL=$PROD SUPABASE_URL=http://127.0.0.1:58080 SUPABASE_SERVICE_ROLE_KEY=cle-service-test
export GITHUB_OUTPUT="$T/sortie-github"
export BACKUP_PASSPHRASE="mangue velo etoile pont sable essai" RUNNER_TEMP=$T MORCEAU_MO=1

echo "1. Essai des tailles (Google simulé refusant plus de 11 Mo par envoi)"
LIMITE_REQUETE_MO=11 demarrer_simulateur
bash "$DEPOT/scripts/sauvegarde.sh" test-taille > "$T/sortie"
grep -q 'Plus grand morceau accepté : 8 Mo' "$T/sortie" || { cat "$T/sortie"; ko "essai des tailles"; }
ok "8 Mo accepté, 12 Mo refusé (le texte base64 grossit d'un tiers)"

echo "2. Sauvegarde complète, envoyée en morceaux de 1 Mo"
demarrer_simulateur
bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie" || { cat "$T/sortie"; ko "sauvegarde"; }
grep -q 'jugée valide' "$T/sortie" || ko "copie non validée"
[ "$(grep -c 'morceau .* déposé et contrôlé' "$T/sortie")" -ge 2 ] || ko "pas d'envoi en plusieurs morceaux"
etat | grep -q '"etat":"valide"' || ko "copie absente du Drive simulé"
grep -qx 'verifier=true' "$GITHUB_OUTPUT" || ko "la première copie doit demander une vérification immédiate"
ok "première copie : vérification immédiate demandée"
ok "copie chiffrée déposée en $(grep -c 'déposé et contrôlé' "$T/sortie") morceaux, empreintes contrôlées à l'arrivée"
if grep -Eiq 'eleve|exemple\.test|السلام|photo\.jpg' "$T/sortie"; then ko "une donnée apparaît dans le journal"; fi
ok "le journal ne contient aucune donnée"

echo "3. Vérification : relecture depuis le Drive simulé et restauration dans une base vide"
export VERIF_DB="postgresql://postgres@127.0.0.1:55432"
bash "$DEPOT/scripts/verification.sh" > "$T/sortie" || { cat "$T/sortie"; ko "vérification"; }
grep -q 'Vérification réussie' "$T/sortie" || ko "vérification"
ok "$(grep 'tables identiques' "$T/sortie" | xargs) ; $(grep 'Fichiers vérifiés' "$T/sortie" | xargs)"
sleep 61
: > "$GITHUB_OUTPUT"
bash "$DEPOT/scripts/sauvegarde.sh" > /dev/null
grep -qx 'verifier=false' "$GITHUB_OUTPUT" || ko "après une vérification réussie, pas de vérification en plus"
ok "copies suivantes : pas de vérification en plus (celle du dimanche suffit)"

echo "3 bis. Toutes les leçons perdues, total des lignes presque inchangé : copie suspecte"
sleep 61
"$PG_BIN/psql" "$PROD" -qX -c "begin; create table public.sauve_lecons as select * from public.daily_verses; delete from public.daily_verses; commit;" > /dev/null
set +e; bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie"; code=$?; set -e
[ "$code" -ne 0 ] || ko "la perte des leçons aurait dû être signalée"
etat | grep -q '"etat":"suspecte"' || ko "copie non marquée suspecte"
etat | grep -q 'sauvegarde suspecte' || ko "e-mail d'alerte non envoyé"
[ "$(etat | grep -o '"etat":"valide"' | wc -l)" -eq 2 ] || ko "les copies valides doivent rester"
"$PG_BIN/psql" "$PROD" -qX -c "insert into public.daily_verses select * from public.sauve_lecons; drop table public.sauve_lecons;" > /dev/null
ok "leçons vidées : copie suspecte, e-mail envoyé, aucun effacement"

echo "4. Copie anormalement petite : gardée, signalée, aucun effacement"
demarrer_simulateur
bash "$DEPOT/scripts/sauvegarde.sh" > /dev/null
sleep 61
"$PG_BIN/psql" "$PROD" -qX -c "begin; create table public.sauve as select * from public.messages; delete from public.messages; delete from public.quran_verses; commit;" > /dev/null
rm -f "$T/stockage/recitations/u2/"*
set +e; bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie"; code=$?; set -e
[ "$code" -ne 0 ] || ko "la copie anormale aurait dû être signalée en échec"
etat | grep -q '"etat":"suspecte"' || ko "copie suspecte non marquée"
etat | grep -q 'sauvegarde suspecte' || ko "e-mail d'alerte non envoyé"
[ "$(etat | grep -o '"etat":"valide"' | wc -l)" -eq 1 ] || ko "l'ancienne copie valide doit rester"
ok "copie marquée suspecte, e-mail envoyé, ancienne copie valide intacte"
"$PG_BIN/psql" "$PROD" -qX -c "insert into public.messages select * from public.sauve; drop table public.sauve;" > /dev/null

echo "5. Un morceau abîmé dans Drive est refusé"
ABIMER_DEPOT=1 demarrer_simulateur
set +e; bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie"; code=$?; set -e
[ "$code" -ne 0 ] || ko "un morceau abîmé aurait dû être refusé"
grep -q "Échec à l'étape : envoi" "$T/sortie" || ko "étape d'échec non indiquée"
etat | grep -q 'la sauvegarde a échoué' || ko "e-mail d'échec non envoyé"
etat | grep -q '"etat":"valide"' && ko "une copie abîmée a été validée"
ok "morceau abîmé refusé, copie non validée, e-mail d'échec envoyé"

echo "6. Mauvaise phrase secrète : la vérification échoue et prévient"
demarrer_simulateur
bash "$DEPOT/scripts/sauvegarde.sh" > /dev/null
set +e; BACKUP_PASSPHRASE=fausse bash "$DEPOT/scripts/verification.sh" > "$T/sortie"; code=$?; set -e
[ "$code" -ne 0 ] || ko "la vérification aurait dû échouer"
etat | grep -q 'vérification de la sauvegarde a échoué' || ko "e-mail de vérification non envoyé"
ok "échec détecté et e-mail envoyé"

echo "Tous les essais de bout en bout sont réussis."
