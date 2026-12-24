// Lance le simulateur pour les tests de bout en bout. Écrit les codes dans le fichier donné.
import { writeFileSync } from 'node:fs';
import { creerScript, demarrerServeur } from './simulateur.mjs';

const [, , port, sortie, dossierStockage] = process.argv;
const script = creerScript({ abimerDepot: process.env.ABIMER_DEPOT === '1', perdrePremiereFin: process.env.PERDRE_FIN === '1' });
const serveur = await demarrerServeur(script, {
  port: Number(port),
  limiteRequeteMo: Number(process.env.LIMITE_REQUETE_MO || 50),
  stockage: { dossier: dossierStockage, cle: 'cle-service-test' },
  cible: process.env.CIBLE_BASE_TEST
    ? { dossier: process.env.CIBLE_STOCKAGE_TEST, base: process.env.CIBLE_BASE_TEST, psql: process.env.PSQL_TEST, cle: 'cle-cible-test' }
    : undefined,
});
serveur.on('request', (req, res) => {
  if (req.url === '/etat') {
    const copies = [...script.fichiers.values()].filter((f) => !f.trashed && /^\d{4}-/.test(f.name))
      .map((f) => ({ nom: f.name, etat: f.appProperties.etat }));
    res.writeHead(200);
    res.end(JSON.stringify({ copies, mails: script.mails.map((m) => m.sujet), finPerdue: !!script.finPerdue }));
  }
});
writeFileSync(sortie, JSON.stringify({
  ecriture: script.props.get('JETON_ECRITURE'),
  lecture: script.props.get('JETON_LECTURE'),
}));
