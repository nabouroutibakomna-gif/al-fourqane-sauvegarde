-- Retire entièrement l'accès de la sauvegarde. Aucune donnée de l'application n'est concernée.
alter role sauvegarde_nuit password null valid until '-infinity';
drop function private.sauvegarde_ouvrir(text, text, text);
drop function private.sauvegarde_fermer(text, text);
drop function private.sauvegarde_noter(text, text, text);
drop function private.sauvegarde_ouverte();
drop table private.sauvegarde_jetons;
revoke pg_read_all_data from sauvegarde_nuit;
drop role sauvegarde_nuit;
