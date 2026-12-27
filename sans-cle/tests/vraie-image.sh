#!/usr/bin/env bash
# Avec la vraie image PostgreSQL de Supabase (vide) : le rôle s'installe et peut copier les schémas réels, sans rien écrire.
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd); B=/usr/lib/postgresql/17/bin
bash "$D/scripts/base-temporaire.sh" demarrer; trap 'bash "$D/scripts/base-temporaire.sh" arreter' EXIT
A=postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres; P=postgresql://postgres:postgres@127.0.0.1:54322/postgres
q() { "$B/psql" "$1" -qAtX -v ON_ERROR_STOP=1 "${@:2}"; }
[ "$(q "$P" -c "select rolsuper from pg_roles where rolname='postgres'")" = f ]
q "$P" -c "create schema private; create schema if not exists supabase_migrations; create table public.essai as select g i from generate_series(1,100) g; alter table public.essai enable row level security"
q "$P" -f "$D/supabase/acces-sauvegarde.sql"; echo "  ✔ accès installé par le vrai rôle « postgres »"
V=$(python3 -c 'import base64,hashlib,hmac,os;s=os.urandom(16);k=hashlib.pbkdf2_hmac("sha256",b"nuit",s,4096);b=lambda x:base64.b64encode(x).decode();h=lambda t:hmac.new(k,t,"sha256").digest();print(f"SCRAM-SHA-256$4096:{b(s)}${b(hashlib.sha256(h(b"Client Key")).digest())}:{b(h(b"Server Key"))}")')
q "$P" -v v="$V" <<< "select private.sauvegarde_ouvrir('essai-0001', '1/1', :'v')" > /dev/null
S=postgresql://sauvegarde_nuit:nuit@127.0.0.1:54322/postgres
[ "$(q "$S" -c 'select count(*) from public.essai')" = 100 ]
"$B/pg_dump" "$S" -Fc -n public -n private -n auth -n storage -n supabase_migrations -f /tmp/reel.dump
q "$S" -f "$D/scripts/compter.sql" | wc -l | xargs echo "  ✔ copie complète avec le rôle de lecture ; tables comptées :"
for w in "begin read write; delete from public.essai" "begin read write; insert into public.essai values (1)" "begin read write; create table public.z(i int)" "begin read write; delete from auth.users" "alter role postgres password 'x'"; do
  if q "$S" -c "$w" > /dev/null 2>&1; then echo "écriture possible : $w"; exit 1; fi; done; echo "  ✔ 5 essais d'écriture refusés"
if q "$S" -c "select decrypted_secret from vault.decrypted_secrets" > /dev/null 2>&1; then echo "  ℹ coffre vault lisible"; else echo "  ✔ coffre vault illisible"; fi
q "$P" -c "select private.sauvegarde_fermer('essai-0002', '1/1')" > /dev/null
if q "$S" -c 'select 1' > /dev/null 2>&1; then echo "encore ouvert"; exit 1; fi; echo "  ✔ accès refermé"
q "$P" -f "$D/supabase/acces-sauvegarde-retirer.sql"; echo "  ✔ tout retiré"
