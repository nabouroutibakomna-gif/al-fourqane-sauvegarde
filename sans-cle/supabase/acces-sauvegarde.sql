-- Accès de lecture temporaire pour la sauvegarde de nuit. N'ajoute que des éléments nouveaux :
-- aucune table, ligne ou règle existante n'est modifiée.
--   * rôle sauvegarde_nuit : lecture seule, fermé tout le temps (aucun mot de passe, date dépassée) ;
--   * il s'ouvre quelques minutes, avec un mot de passe au hasard différent chaque nuit.
-- Pour tout retirer : acces-sauvegarde-retirer.sql.

do $$ begin
  if not exists (select from pg_catalog.pg_roles where rolname = 'sauvegarde_nuit') then create role sauvegarde_nuit; end if;
end $$;
alter role sauvegarde_nuit with login password null valid until '-infinity'
  connection limit 6 nocreatedb nocreaterole bypassrls;
alter role sauvegarde_nuit set default_transaction_read_only = on;
alter role sauvegarde_nuit set statement_timeout = '30min';
grant pg_read_all_data to sauvegarde_nuit;

-- Chaque preuve d'identité de GitHub ne sert qu'une fois ; c'est aussi le carnet des ouvertures.
create table private.sauvegarde_jetons (
  jti text primary key,
  action text not null,
  execution text not null,
  cree_le timestamptz not null default now()
);
alter table private.sauvegarde_jetons enable row level security;
revoke all on private.sauvegarde_jetons from public, anon, authenticated, service_role;

create function private.sauvegarde_noter(p_jti text, p_action text, p_execution text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_jti is null or length(p_jti) not between 8 and 200 then raise exception 'jeton invalide'; end if;
  delete from private.sauvegarde_jetons where cree_le < now() - interval '90 days';
  insert into private.sauvegarde_jetons (jti, action, execution) values (p_jti, p_action, p_execution);
end $$;

-- p_verificateur : empreinte SCRAM. Le mot de passe en clair n'arrive jamais dans la base ni dans ses journaux.
create function private.sauvegarde_ouvrir(p_jti text, p_execution text, p_verificateur text) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare fin timestamptz := now() + interval '30 minutes';
begin
  if p_verificateur !~ '^SCRAM-SHA-256\$4096:[A-Za-z0-9+/]+=*\$[A-Za-z0-9+/]+=*:[A-Za-z0-9+/]+=*$' then
    raise exception 'empreinte invalide';
  end if;
  perform private.sauvegarde_noter(p_jti, 'ouvrir', p_execution);
  if (select count(*) from private.sauvegarde_jetons where action = 'ouvrir' and cree_le > now() - interval '24 hours') > 10 then
    raise exception 'trop d''ouvertures en 24 heures';
  end if;
  execute format('alter role sauvegarde_nuit password %L valid until %L', p_verificateur, fin);
  return fin;
end $$;

create function private.sauvegarde_fermer(p_jti text, p_execution text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.sauvegarde_noter(p_jti, 'fermer', p_execution);
  alter role sauvegarde_nuit password null valid until '-infinity';
  perform pg_catalog.pg_terminate_backend(pid) from pg_catalog.pg_stat_activity where usename = 'sauvegarde_nuit';
end $$;

-- Les liens vers les fichiers ne sont donnés que pendant que l'accès est ouvert.
create function private.sauvegarde_ouverte() returns boolean
language sql security definer set search_path = '' as $$
  select coalesce((select rolvaliduntil > now() from pg_catalog.pg_roles where rolname = 'sauvegarde_nuit'), false)
$$;

revoke all on function private.sauvegarde_noter(text, text, text), private.sauvegarde_ouvrir(text, text, text),
  private.sauvegarde_fermer(text, text), private.sauvegarde_ouverte() from public, anon, authenticated, service_role;
