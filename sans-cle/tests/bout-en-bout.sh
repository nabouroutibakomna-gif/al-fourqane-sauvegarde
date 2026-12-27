#!/usr/bin/env bash
# Essai complet, local, avec des données inventées. Usage (root) : DENO=… bash tests/bout-en-bout.sh
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd); DENO=${DENO:-deno}
export PG_BIN=${PG_BIN:-$(ls -d /usr/lib/postgresql/*/bin | tail -1)}
T=$(mktemp -d /tmp/essai.XXXXXX); chmod 755 "$T"; P=55440
ok() { echo "  ✔ $1"; }; ko() { echo "  ✘ $1"; [ -f "$T/s" ] && cat "$T/s"; exit 1; }
fin() { kill ${A:-} ${B:-} 2>/dev/null || true; runuser -u postgres -- "$PG_BIN/pg_ctl" -D "$T/pg" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$T"; }
trap fin EXIT
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
mkdir "$T/pg"; chown postgres "$T/pg"
runuser -u postgres -- "$PG_BIN/initdb" -D "$T/pg" -A trust -U supabase_admin >/dev/null
printf 'local all all trust\nhost all sauvegarde_nuit 127.0.0.1/32 scram-sha-256\nhost all all 127.0.0.1/32 trust\n' > "$T/pg/pg_hba.conf"
runuser -u postgres -- "$PG_BIN/pg_ctl" -D "$T/pg" -o "-p $P -k $T/pg -c log_statement=all" -l "$T/pg/journal" start >/dev/null
AD="postgresql://supabase_admin@127.0.0.1:$P/postgres"; PO="postgresql://postgres@127.0.0.1:$P/postgres"
sql() { "$PG_BIN/psql" "$1" -qAtX -v ON_ERROR_STOP=1 "${@:2}"; }
sql "$AD" <<'SQL'
-- « postgres » a les mêmes droits que sur le vrai projet (lus le 27/12/2026) : pas superutilisateur.
create role postgres login createrole bypassrls createdb; create role anon; create role authenticated; create role service_role bypassrls;
grant pg_read_all_data, pg_signal_backend to postgres with admin option;
grant create on database postgres to postgres;
create schema auth; create schema storage; create schema supabase_migrations; create schema private authorization postgres;
create table auth.users (id uuid primary key default gen_random_uuid(), email text);
create table storage.buckets (id text primary key); create table storage.objects (id serial primary key, bucket_id text, name text);
create table supabase_migrations.schema_migrations (version text primary key);
create table public.users (id uuid primary key); create table public.students (id uuid primary key);
create table public.teacher_students (id serial primary key, s uuid); create table public.daily_verses (id serial primary key, s uuid);
create table public.memorization_progress (id serial primary key, s uuid); create table public.self_tests (id serial primary key, s uuid);
create table public.messages (id serial primary key, s uuid, body text); alter table public.messages enable row level security;
alter table public.messages force row level security;
insert into auth.users (email) select 'eleve'||g||'@exemple.test' from generate_series(1,49) g;
insert into public.users select id from auth.users; insert into public.students select id from auth.users;
insert into public.teacher_students (s) select id from auth.users; insert into public.daily_verses (s) select id from auth.users, generate_series(1,30);
insert into public.memorization_progress (s) select id from auth.users, generate_series(1,9); insert into public.self_tests (s) select id from auth.users, generate_series(1,9);
insert into public.messages (s, body) select id, 'السلام عليكم '||email from auth.users, generate_series(1,20);
insert into storage.buckets values ('avatars'),('recitations');
insert into storage.objects (bucket_id,name) values ('avatars','u1/photo.jpg'),('recitations','u2/تلاوة 1.webm'),('avatars','u3/fantome.jpg');
SQL
mkdir -p "$T/st/avatars/u1" "$T/st/recitations/u2"; head -c 300000 /dev/urandom > "$T/st/avatars/u1/photo.jpg"; head -c 2500000 /dev/urandom > "$T/st/recitations/u2/تلاوة 1.webm"
sql "$PO" -f "$D/supabase/acces-sauvegarde.sql"
ok "accès installé par un rôle aux mêmes droits que « postgres » chez Supabase (pas superutilisateur)"
F=http://127.0.0.1:58090
python3 "$D/tests/faux-services.py" 58090 "$T/st" & A=$!
FAUX=$F BASE=$PO "$DENO" run -q --allow-net --allow-env --config "$D/supabase/functions/sauvegarde-acces/deno.json" "$D/tests/porte.ts" > "$T/porte.log" 2>&1 & B=$!
for _ in $(seq 100); do curl -s "$F/etat" >/dev/null && curl -s http://127.0.0.1:58091 >/dev/null && break; sleep 0.2; done
porte() { curl -s -o "$T/r" -w '%{http_code}' -H "Authorization: Bearer $1" -d "$2" http://127.0.0.1:58091; }
jeton() { curl -sG "$F/faux-jeton" --data-urlencode "c=${1:-{\}}" -d "${2:-x=1}" | python3 -c 'import json,sys;print(json.load(sys.stdin)["value"])'; }
echo "1. La porte refuse tout ce qui n'est pas exactement ce programme"
sql "$AD" -c "select 1" >/dev/null
if PGPASSWORD=x "$PG_BIN/psql" "postgresql://sauvegarde_nuit@127.0.0.1:$P/postgres" -c 'select 1' >/dev/null 2>&1; then ko "accès ouvert au repos"; fi
[ "$(porte abc '{"action":"ouvrir"}')" = 401 ] || { cat "$T/porte.log"; ko "n'importe quoi accepté"; }
t=$(date +%s)
for c in '{"repository_id":"1"}' '{"ref":"refs/heads/autre"}' '{"event_name":"pull_request"}' '{"repository_visibility":"public"}' \
  '{"workflow_ref":"nabouroutibakomna-gif/al-fourqane-/.github/workflows/ci.yml@refs/heads/main"}' '{"iss":"https://autre"}' '{"aud":"autre"}' '{"runner_environment":"self-hosted"}' "{\"exp\":$((t-1))}"; do
  [ "$(porte "$(jeton "$c")" '{"action":"ouvrir"}')" = 401 ] || ko "accepté : $c"; done
[ "$(porte "$(jeton '{}' pirate=1)" '{"action":"ouvrir"}')" = 401 ] || ko "fausse signature acceptée"
[ "$(porte "$(jeton)" '{"action":"signer","objets":[{"b":"avatars","n":"u1/photo.jpg"}]}')" = 401 ] || ko "liens donnés accès fermé"
[ "$(sql "$AD" -c "select count(*) from private.sauvegarde_jetons")" = 0 ] || ko "une ouverture a eu lieu"
ok "12 fausses identités refusées ; accès fermé au repos"
J=$(jeton); [ "$(porte "$J" '{"action":"ouvrir"}')" = 200 ] || ko "ouverture"; M=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["motDePasse"])' "$T/r")
[ "$(porte "$J" '{"action":"ouvrir"}')" = 401 ] || ko "preuve réutilisée"
S="postgresql://sauvegarde_nuit:$M@127.0.0.1:$P/postgres"
[ "$(sql "$S" -c 'select count(*) from public.messages')" = 980 ] || ko "lecture"
for q in "delete from public.messages" "set transaction read write; insert into public.users values (gen_random_uuid())" "begin; set transaction read write; update public.messages set body='x'" "begin read write; drop table public.users" "begin read write; create table public.z(i int)" "select private.sauvegarde_ouvrir('aaaaaaaaa','x','x')"; do
  if sql "$S" -c "$q" >/dev/null 2>&1; then ko "écriture possible : $q"; fi; done
grep -q "$M" "$T/pg/journal" && ko "mot de passe dans le journal de la base"
[ "$(porte "$(jeton)" '{"action":"fermer"}')" = 200 ] || ko "fermeture"
if sql "$S" -c 'select 1' >/dev/null 2>&1; then ko "accès encore ouvert"; fi
ok "une preuve ne sert qu'une fois ; accès en lecture seule (6 essais d'écriture refusés) ; mot de passe absent des journaux ; bien refermé"
echo "2. Sauvegarde complète"
PH="Mangue vélo  étoile pont sable essai"
export CODE_DE_FERMETURE; printf '%s' "$PH" | python3 -I "$D/scripts/phrase.py" > "$T/id"; CODE_DE_FERMETURE=$(age-keygen -y "$T/id")
export ACTIONS_ID_TOKEN_REQUEST_URL="$F/oidc?v=1" ACTIONS_ID_TOKEN_REQUEST_TOKEN=demande ACCES_URL=http://127.0.0.1:58091 GITHUB_API_URL=$F GITHUB_REPOSITORY=x/y GH_TOKEN=jeton-github
export BASE_HOTES="127.0.0.9 127.0.0.1" BASE_PORT=$P BASE_ROLE=sauvegarde_nuit PGSSLMODE=disable ATTENTE=0 RUNNER_TEMP=$T BASE_ESSAI="postgresql://supabase_admin@127.0.0.1:$P"
sauver() { bash "$D/scripts/sauvegarder.sh" > "$T/s" 2>&1; }
noms() { curl -s "$F/etat" | python3 -c 'import json,sys;print("\n".join(json.load(sys.stdin)["noms"]))'; }
sauver || ko "sauvegarde"
[ "$(noms | grep -c valide.tar.age)" = 1 ] || ko "copie absente"
grep -Eiq 'eleve|exemple\.test|السلام|photo\.jpg' "$T/s" && ko "donnée dans le journal"
[ "$(sql "$AD" -c "select rolvaliduntil < now() and (select rolpassword is null from pg_authid a where a.rolname=r.rolname) from pg_roles r where rolname='sauvegarde_nuit'")" = t ] || ko "accès resté ouvert"
ok "copie restaurée dans une base vide, comparée, chiffrée, déposée, relue ; accès refermé ; journal sans donnée"
echo "3. Ouvrir la copie avec la phrase"
N=$(noms | grep valide.tar.age); curl -s "$F/contenu/$N" > "$T/c.age"
grep -aq "exemple.test" "$T/c.age" && ko "copie lisible sans phrase"
if printf 'autre phrase' | bash "$D/scripts/ouvrir-copie.sh" "$T/c.age" "$T/non" >/dev/null 2>&1; then ko "mauvaise phrase acceptée"; fi
printf 'mangue VELO etoile pont sable essai' | bash "$D/scripts/ouvrir-copie.sh" "$T/c.age" "$T/o" >/dev/null || ko "ouverture"
cmp -s "$T/o/fichiers/000001" "$T/st/avatars/u1/photo.jpg" || ko "fichier différent"
sql "$AD" -c "create database neuve"; NE="postgresql://supabase_admin@127.0.0.1:$P/neuve"; "$PG_BIN/pg_restore" -d "$NE" --no-owner "$T/o/base.dump" 2>/dev/null || true
Q="select md5(string_agg(body,',' order by id)) from public.messages"; [ "$(sql "$AD" -c "$Q")" = "$(sql "$NE" -c "$Q")" ] || ko "contenu différent"
ok "mauvaise phrase refusée ; bonne phrase : messages et fichiers identiques à l'original"
echo "4. Pannes"
sleep 1; sql "$AD" -c "create table public.cote as select * from public.daily_verses; delete from public.daily_verses"
if sauver; then ko "perte des leçons non signalée"; fi; grep -q "table public.daily_verses vide" "$T/s" || ko "raison"
[ "$(noms | grep -c suspecte)" = 1 ] && [ "$(noms | grep -c valide)" = 1 ] || ko "copies"
sql "$AD" -c "insert into public.daily_verses select * from public.cote; drop table public.cote"; ok "leçons effacées par erreur : échec signalé, ancienne copie gardée"
curl -sG "$F/regler" --data-urlencode 'e={"abimer":true}' >/dev/null; if sauver; then ko "copie abîmée acceptée"; fi; curl -sG "$F/regler" --data-urlencode 'e={"abimer":false,"prive":false}' >/dev/null
n=$(noms | wc -l); if sauver; then ko "dépôt public accepté"; fi; grep -q "n'est pas privé" "$T/s" || ko "raison"; [ "$(noms | wc -l)" = "$n" ] || ko "déposé dans un dépôt public"
curl -sG "$F/regler" --data-urlencode 'e={"prive":true}' >/dev/null
if CODE_DE_FERMETURE=A_REMPLIR sauver; then ko "sans code accepté"; fi
if BASE_HOTES=127.0.0.9 sauver; then ko "sans connexion accepté"; fi
[ "$(sql "$AD" -c "select rolvaliduntil < now() from pg_roles where rolname='sauvegarde_nuit'")" = t ] || ko "accès resté ouvert après une panne"
sauver || ko "sauvegarde après les pannes"
ok "copie abîmée, dépôt public, code absent, base injoignable : tout s'arrête, l'accès est refermé, puis la nuit suivante marche"
echo "5. Retrait"
sql "$PO" -f "$D/supabase/acces-sauvegarde-retirer.sql" >/dev/null; [ "$(sql "$AD" -c "select count(*) from pg_roles where rolname='sauvegarde_nuit'")" = 0 ] || ko "retrait"
ok "tout se retire proprement"
echo "Tous les essais sont réussis."
