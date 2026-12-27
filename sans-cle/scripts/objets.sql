-- Liste des fichiers du stockage (nom en hexadécimal : aucun caractère ne peut casser la liste).
select bucket_id || ' ' || encode(convert_to(name, 'UTF8'), 'hex')
from storage.objects
order by bucket_id, name;
