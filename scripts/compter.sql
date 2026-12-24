-- Nombre exact de lignes de chaque table copiée (comparé après restauration).
select n.nspname || '.' || c.relname || '|' ||
       (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from only %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r'
  and n.nspname in ('public', 'private', 'auth', 'storage', 'supabase_migrations')
order by 1;
