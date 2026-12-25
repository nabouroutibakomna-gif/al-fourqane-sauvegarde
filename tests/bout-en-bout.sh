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
create table storage.buckets (id text primary key, name text);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text,
  owner uuid, owner_id text, version text, metadata jsonb, created_at timestamptz default now(), unique (bucket_id, name));
create table storage.migrations (id int primary key, name text);
-- Tables internes récentes de Supabase, sur lesquelles le rôle postgres n'a ni TRUNCATE ni INSERT.
create table storage.buckets_vectors (id text primary key);
create table storage.vector_indexes (id text primary key, bucket_id text);
create table auth.schema_migrations (version text primary key);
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
insert into storage.buckets values ('avatars', 'avatars'), ('recitations', 'recitations'), ('reading-audio', 'reading-audio');
insert into storage.migrations values (1, 'init');
insert into auth.schema_migrations values ('20240101');
insert into storage.objects (bucket_id, name, owner, owner_id, version, metadata, created_at)
select b, n, (select id from auth.users order by email limit 1), 'proprietaire', 'v-origine', jsonb_build_object('mimetype', m), '2026-03-01'
from (values ('avatars', 'u1/photo.jpg', 'image/jpeg'), ('recitations', 'u2/تلاوة 1.webm', 'audio/webm'),
             ('reading-audio', 'lecon/une page.mp3', 'audio/mpeg'), ('avatars', 'u3/fantome.jpg', 'image/jpeg')) v(b, n, m);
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
export CONTROLE_ADRESSE=non # les tests utilisent une fausse base locale
export BACKUP_PASSPHRASE="mangue velo etoile pont sable essai" RUNNER_TEMP=$T MORCEAU_MO=1

echo "0. La base temporaire refuse de démarrer si un secret est présent"
if BACKUP_PASSPHRASE=x bash "$DEPOT/scripts/base-temporaire.sh" demarrer > "$T/sortie" 2>&1; then ko "démarrage accepté avec un secret"; fi
grep -q "Refus : un secret" "$T/sortie" || ko "message de refus"
ok "refus si un secret est présent"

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
"$PG_BIN/psql" "$PROD" -qX -c "begin; create table public.sauve as select * from public.messages; create table public.sauve_versets as select * from public.quran_verses; delete from public.messages; delete from public.quran_verses; commit;" > /dev/null
mv "$T/stockage/recitations/u2/تلاوة 1.webm" "$T/recitation-de-cote"
set +e; bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie"; code=$?; set -e
[ "$code" -ne 0 ] || ko "la copie anormale aurait dû être signalée en échec"
etat | grep -q '"etat":"suspecte"' || ko "copie suspecte non marquée"
etat | grep -q 'sauvegarde suspecte' || ko "e-mail d'alerte non envoyé"
[ "$(etat | grep -o '"etat":"valide"' | wc -l)" -eq 1 ] || ko "l'ancienne copie valide doit rester"
ok "copie marquée suspecte, e-mail envoyé, ancienne copie valide intacte"
"$PG_BIN/psql" "$PROD" -qX -c "insert into public.messages select * from public.sauve; insert into public.quran_verses select * from public.sauve_versets; drop table public.sauve; drop table public.sauve_versets;" > /dev/null
mv "$T/recitation-de-cote" "$T/stockage/recitations/u2/تلاوة 1.webm"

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

echo "7. La première réponse de Google à « fin » se perd : le nouvel essai reçoit l'état, la copie reste valide"
"$PG_BIN/psql" "$PROD" -qX -c "create database neuve" > /dev/null
export CIBLE_BASE_TEST="postgresql://postgres@127.0.0.1:55432/neuve" CIBLE_STOCKAGE_TEST="$T/stockage-neuf" PSQL_TEST="$PG_BIN/psql"
PERDRE_FIN=1 demarrer_simulateur
bash "$DEPOT/scripts/sauvegarde.sh" > "$T/sortie" || { cat "$T/sortie"; ko "la sauvegarde a été déclarée en échec"; }
grep -q 'jugée valide' "$T/sortie" || ko "copie non validée après la réponse perdue"
etat | grep -q '"finPerdue":true' || ko "la réponse n'a pas été perdue : essai sans effet"
ok "réponse perdue : sauvegarde réussie et valide"

echo "8. Secours : récupérer la copie, puis restauration complète dans une base NEUVE"
R="$T/recuperee"
bash "$DEPOT/scripts/recuperer.sh" "$R" > "$T/sortie" || { cat "$T/sortie"; ko "récupération"; }
[ -f "$R/base.dump" ] && [ -f "$R/fichiers.tsv" ] && [ -f "$R/NOM-DE-LA-COPIE.txt" ] || ko "copie récupérée incomplète"
[ "$(stat -c %a "$R")" = 700 ] || ko "le dossier récupéré doit être privé"
if bash "$DEPOT/scripts/recuperer.sh" "$R" > /dev/null 2>&1; then ko "un dossier non vide doit être refusé"; fi
ok "copie relue, contrôlée, déchiffrée et laissée dans un dossier privé ; dossier non vide refusé"
# Refus de sécurité
if CIBLE_DB_URL="$PROD" bash "$DEPOT/scripts/restaurer.sh" "$R" > "$T/sortie" 2>&1; then ko "sans confirmation, rien ne doit se faire"; fi
grep -q "Rien n'a été fait" "$T/sortie" || ko "message sans confirmation"
if CIBLE_DB_URL="postgresql://postgres:x@db.jqxutboljomrrgmgwhke.supabase.co:5432/postgres" bash "$DEPOT/scripts/restaurer.sh" "$R" --base-neuve-confirmee > "$T/sortie" 2>&1; then ko "projet actuel accepté"; fi
grep -q "base ACTUELLE" "$T/sortie" || ko "message projet actuel"
if CIBLE_DB_URL="$PROD" bash "$DEPOT/scripts/restaurer.sh" "$R" --base-neuve-confirmee > "$T/sortie" 2>&1; then ko "une base avec des comptes a été acceptée"; fi
grep -q "pas neuve" "$T/sortie" || ko "message base non neuve"
[ "$("$PG_BIN/psql" "$PROD" -qAtX -c 'select count(*) from public.messages')" = 980 ] || ko "la base actuelle a été touchée"
if CIBLE_DB_URL="$CIBLE_BASE_TEST" bash "$DEPOT/scripts/restaurer.sh" "$R" --base-neuve-confirmee > "$T/sortie" 2>&1; then ko "base sans tables acceptée"; fi
grep -q "pas une base Supabase prête" "$T/sortie" || ko "message base pas prête"
ok "refus : sans confirmation, projet actuel, base non neuve (base actuelle intacte), base qui n'est pas prête"
# Base neuve : schéma seul (comme après les migrations) + quelques lignes posées par les migrations.
"$PG_BIN/pg_dump" -s "$PROD" -n public -n private -n auth -n storage -n supabase_migrations | "$PG_BIN/psql" -qX "$CIBLE_BASE_TEST" > /dev/null 2>&1
"$PG_BIN/psql" -qX "$CIBLE_BASE_TEST" -c "insert into public.quran_verses values (1, 'seed'), (2, 'seed');
  insert into storage.buckets values ('avatars', 'avatars'); insert into supabase_migrations.schema_migrations values ('1', array['x']);
  insert into storage.migrations values (1, 'init'); insert into auth.schema_migrations values ('20240101');" > /dev/null
# Rôle comme « postgres » sur un vrai projet : tous les droits sauf TRUNCATE et INSERT sur les 2 tables internes.
droits_limites() {
  "$PG_BIN/psql" -qX "$1" -v ON_ERROR_STOP=1 > /dev/null <<'SQL'
do $$ begin if not exists (select from pg_roles where rolname = 'restaurateur') then create role restaurateur login; end if; end $$;
grant set on parameter session_replication_role to restaurateur;
do $$ begin execute format('grant create on database %I to restaurateur', current_database()); end $$;
grant usage, create on schema public, private, auth, storage, supabase_migrations to restaurateur;
grant all on all tables in schema public, private, auth, storage, supabase_migrations to restaurateur;
grant all on all sequences in schema public, private, auth, storage, supabase_migrations to restaurateur;
revoke truncate, insert on storage.buckets_vectors, storage.vector_indexes from restaurateur;
SQL
}
droits_limites "$CIBLE_BASE_TEST"
CIBLE_LIMITEE="postgresql://restaurateur@127.0.0.1:55432/neuve"
[ "$("$PG_BIN/psql" -qAtX "$CIBLE_LIMITEE" -c "select has_table_privilege('storage.vector_indexes', 'INSERT')")" = f ] || ko "le rôle de test a trop de droits"
CIBLE_DB_URL="$CIBLE_LIMITEE" CIBLE_SUPABASE_URL=http://127.0.0.1:58080 CIBLE_SERVICE_ROLE_KEY=cle-cible-test   bash "$DEPOT/scripts/restaurer.sh" "$R" --base-neuve-confirmee > "$T/sortie" 2>&1 || { cat "$T/sortie"; ko "restauration"; }
# Comparaison complète avec la base d'origine (sauf tables internes laissées aux migrations).
compter() { "$PG_BIN/psql" "$1" -qAtX -f "$DEPOT/scripts/compter.sql" | grep -vE '^(supabase_migrations\.|auth\.schema_migrations|storage\.migrations|storage\.objects)'; }
diff <(compter "$PROD") <(compter "$CIBLE_BASE_TEST") > /dev/null || { diff <(compter "$PROD") <(compter "$CIBLE_BASE_TEST"); ko "lignes différentes"; }
contenu() { "$PG_BIN/psql" "$1" -qAtX -c "select md5(string_agg(t::text, ',' order by t::text)) from (
  select p.full_name || m.body as t from public.messages m join public.profiles p on p.id = m.sender
  union all select verses from public.daily_verses union all select text_uthmani from public.quran_verses) x"; }
[ "$(contenu "$PROD")" = "$(contenu "$CIBLE_BASE_TEST")" ] || ko "contenu des tables différent"
for f in "avatars/u1/photo.jpg" "recitations/u2/تلاوة 1.webm" "reading-audio/lecon/une page.mp3"; do
  cmp -s "$T/stockage/$f" "$T/stockage-neuf/$f" || ko "fichier différent : $f"
done
proprios() { "$PG_BIN/psql" "$1" -qAtX -c "select string_agg(bucket_id || name || coalesce(owner::text, '-') || owner_id || created_at::date, ',' order by name) from storage.objects where name <> 'u3/fantome.jpg'"; }
[ "$(proprios "$PROD")" = "$(proprios "$CIBLE_BASE_TEST")" ] || ko "propriétaires des fichiers non remis"
cp "$T/sortie" "$T/sortie.restauration"
grep -q '1 fichier(s) déjà absent(s)' "$T/sortie" || ko "fichier absent non signalé"
ok "base neuve identique (lignes et contenu), 3 fichiers identiques, propriétaires et dates remis ; le fichier déjà absent est signalé"
# Une deuxième restauration dans la même base est refusée : elle n'est plus neuve.
if CIBLE_DB_URL="$CIBLE_BASE_TEST" bash "$DEPOT/scripts/restaurer.sh" "$R" --base-neuve-confirmee > /dev/null 2>&1; then ko "deuxième restauration acceptée"; fi
ok "deuxième restauration refusée"
grep -q 'storage.vector_indexes : pas de droit' "$T/sortie.restauration" || ko "table sans droit non signalée"
grep -q 'storage.buckets_vectors : pas de droit' "$T/sortie.restauration" || ko "table sans droit non signalée"
ok "rôle sans droits sur buckets_vectors et vector_indexes : tables vides laissées de côté, restauration réussie"

echo "9. Une table sans droits mais NON vide dans la copie : arrêt avant toute écriture"
sleep 61
"$PG_BIN/psql" "$PROD" -qX -c "insert into storage.vector_indexes values ('index-1', 'avatars')" > /dev/null
bash "$DEPOT/scripts/sauvegarde.sh" > /dev/null || ko "sauvegarde"
R2="$T/recuperee-2"
bash "$DEPOT/scripts/recuperer.sh" "$R2" > /dev/null || ko "récupération"
"$PG_BIN/psql" "$PROD" -qX -c "create database neuve2" > /dev/null
N2="postgresql://postgres@127.0.0.1:55432/neuve2"
"$PG_BIN/pg_dump" -s "$PROD" -n public -n private -n auth -n storage -n supabase_migrations | "$PG_BIN/psql" -qX "$N2" > /dev/null 2>&1
"$PG_BIN/psql" -qX "$N2" -c "insert into public.quran_verses values (1, 'seed')" > /dev/null
droits_limites "$N2"
if CIBLE_DB_URL="postgresql://restaurateur@127.0.0.1:55432/neuve2" bash "$DEPOT/scripts/restaurer.sh" "$R2" --base-neuve-confirmee > "$T/sortie" 2>&1; then
  ko "la restauration aurait dû s'arrêter"
fi
grep -q "RIEN n'a été écrit" "$T/sortie" || { cat "$T/sortie"; ko "avertissement absent"; }
grep -q "storage.vector_indexes (1 lignes dans la copie)" "$T/sortie" || ko "table non nommée dans l'avertissement"
[ "$("$PG_BIN/psql" -qAtX "$N2" -c "select string_agg(text_uthmani, ',') from public.quran_verses")" = seed ] || ko "la base cible a été modifiée"
ok "avertissement clair, table nommée, base cible intacte"

echo "Tous les essais de bout en bout sont réussis."
