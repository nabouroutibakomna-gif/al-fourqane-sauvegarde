import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHash } from 'node:crypto';
import { creerScript } from './simulateur.mjs';

const { s } = creerScript();
// Les tableaux viennent du bac à sable du script : on compare leur contenu.
const egal = (a, b) => assert.equal(JSON.stringify(a), JSON.stringify(b));
const jour = (n) => new Date(Date.UTC(2027, 0, 1) + n * 864e5).toISOString();
const copie = (n, etat = 'valide', taille = 1000, lignes = 5000) => ({ nom: 'c' + n, date: jour(n), etat, taille, lignes });
// Comptages proches de la vraie base : notifications et versets font plus de la moitié des lignes.
const TABLES = {
  'auth.users': 51, 'public.users': 51, 'public.students': 49, 'public.teacher_students': 47,
  'public.daily_verses': 1631, 'public.memorization_progress': 1827, 'public.self_tests': 2093,
  'public.messages': 375, 'public.notifications': 9987, 'public.quran_verses': 6236,
};
const total = (t) => Object.values(t).reduce((a, b) => a + b, 0);
const avec = (changements) => ({ ...TABLES, ...changements });
const nouvelle = (tables, taille = 1000) => ({ taille, lignes: total(tables), tables });

test('une copie vide est suspecte', () => {
  assert.equal(s.evaluerCopie({ taille: 0, lignes: 10, tables: TABLES }, [], null).etat, 'suspecte');
  assert.equal(s.evaluerCopie({ taille: 10, lignes: 0, tables: TABLES }, [], null).etat, 'suspecte');
});

test('la première copie normale est valide', () => {
  assert.equal(s.evaluerCopie(nouvelle(TABLES), [], null).etat, 'valide');
});

test('une copie de moins de la moitié des précédentes est suspecte', () => {
  const prec = [copie(1, 'valide', 1000, total(TABLES)), copie(2, 'valide', 1000, total(TABLES))];
  assert.equal(s.evaluerCopie(nouvelle(TABLES, 499), prec, TABLES).etat, 'suspecte');
  assert.equal(s.evaluerCopie(nouvelle(TABLES, 600), prec, TABLES).etat, 'valide');
});

test('point 1 : la perte de toutes les leçons est détectée, même si le total reste élevé', () => {
  const prec = [copie(1, 'valide', 1000, total(TABLES))];
  const sansLecons = avec({ 'public.daily_verses': 0 });
  assert.ok(total(sansLecons) > 0.9 * total(TABLES), 'le total seul ne verrait rien');
  const r = s.evaluerCopie(nouvelle(sansLecons), prec, TABLES);
  assert.equal(r.etat, 'suspecte');
  assert.match(r.raison, /daily_verses/);
});

test('point 1 : chaque table surveillée vidée ou perdant plus de 20 % rend la copie suspecte', () => {
  const surveillees = ['auth.users', 'public.users', 'public.students', 'public.teacher_students',
    'public.daily_verses', 'public.memorization_progress', 'public.self_tests', 'public.messages'];
  for (const t of surveillees) {
    assert.equal(s.evaluerCopie(nouvelle(avec({ [t]: 0 })), [], TABLES).etat, 'suspecte', t + ' vide');
    assert.equal(s.evaluerCopie(nouvelle(avec({ [t]: Math.floor(TABLES[t] * 0.79) })), [], TABLES).etat, 'suspecte', t + ' -21 %');
    assert.equal(s.evaluerCopie(nouvelle(avec({ [t]: Math.ceil(TABLES[t] * 0.81) })), [], TABLES).etat, 'valide', t + ' -19 %');
    const sans = { ...TABLES };
    delete sans[t];
    assert.equal(s.evaluerCopie(nouvelle(sans), [], TABLES).etat, 'suspecte', t + ' absente');
  }
});

test('point 1 : une table non surveillée (notifications) peut baisser sans alerte', () => {
  assert.equal(s.evaluerCopie(nouvelle(avec({ 'public.notifications': 7000 })), [], TABLES).etat, 'valide');
});

test('moins de 7 copies valides : rien n’est effacé, même très anciennes', () => {
  const c = [0, 100, 200, 300, 400, 500].map((n) => copie(n));
  egal(s.choisirASupprimer(c, Date.parse(jour(600))), []);
});

const aHeure = (n, h) => ({ nom: `c${n}-${h}`, date: new Date(Date.UTC(2027, 0, 1) + n * 864e5 + h * 36e5).toISOString(), etat: 'valide', taille: 1000, lignes: 5000 });

test('point 2 : plusieurs lancements le même jour ne chassent jamais les jours précédents', () => {
  // 40 jours avec une copie, puis 25 lancements le dernier jour.
  const c = Array.from({ length: 40 }, (_, n) => aHeure(n, 3));
  for (let h = 4; h < 24; h++) c.push(aHeure(39, h));
  for (let m = 0; m < 5; m++) c.push({ ...aHeure(39, 23), nom: 'c39-23-' + m, date: aHeure(39, 23).date.replace(':00:00', `:1${m}:00`) });
  const effacees = new Set(s.choisirASupprimer(c, Date.parse(jour(40))));
  const gardees = c.filter((x) => !effacees.has(x.nom));
  const jours = new Set(gardees.map((x) => x.date.slice(0, 10)));
  for (let n = 10; n < 40; n++) assert.ok(jours.has(jour(n).slice(0, 10)), 'jour ' + n + ' gardé');
  assert.equal(jours.size, 30 + 1, '30 derniers jours + la copie du mois de janvier'); // le 1er janvier est la copie mensuelle
});

test('point 2 : une seule copie comptée par jour, la plus récente', () => {
  const c = [];
  for (let n = 0; n < 35; n++) { c.push(aHeure(n, 3)); c.push(aHeure(n, 15)); }
  const effacees = new Set(s.choisirASupprimer(c, Date.parse(jour(35))));
  for (let n = 5; n < 35; n++) {
    assert.ok(!effacees.has(`c${n}-15`), `copie de 15 h du jour ${n} gardée`);
    if (n < 31) assert.ok(effacees.has(`c${n}-3`), `copie de 3 h du jour ${n} en double, effacée`);
  }
  // Les 7 copies les plus récentes restent toujours, même en double le même jour.
  ['c34-15', 'c34-3', 'c33-15', 'c33-3', 'c32-15', 'c32-3', 'c31-15'].forEach((nom) => assert.ok(!effacees.has(nom), nom));
});

test('garde 30 quotidiennes + 1 par mois sur 12 mois, efface le reste', () => {
  const c = Array.from({ length: 400 }, (_, n) => copie(n));
  const effacees = new Set(s.choisirASupprimer(c, Date.parse(jour(400))));
  const gardees = c.filter((x) => !effacees.has(x.nom));
  for (let n = 370; n < 400; n++) assert.ok(!effacees.has('c' + n), 'les 30 dernières restent');
  const mois = new Set(gardees.map((x) => x.date.slice(0, 7)));
  assert.ok(gardees.length <= 42 && gardees.length >= 38, `gardées : ${gardees.length}`);
  assert.ok(mois.size >= 12);
});

test('les copies suspectes ou incomplètes ne comptent pas comme valides', () => {
  // 6 valides anciennes + 40 suspectes récentes : rien n'est effacé.
  const c = [...[0, 1, 2, 3, 4, 5].map((n) => copie(n)), ...Array.from({ length: 40 }, (_, n) => copie(10 + n, 'suspecte'))];
  egal(s.choisirASupprimer(c, Date.parse(jour(60))), []);
});

test('les envois interrompus sont nettoyés seulement après 3 jours et 7 copies valides plus récentes', () => {
  const c = [copie(0, 'en-cours'), ...[1, 2, 3, 4, 5, 6].map((n) => copie(n))];
  egal(s.choisirASupprimer(c, Date.parse(jour(10))), []);
  c.push(copie(7));
  egal(s.choisirASupprimer(c, Date.parse(jour(10))), ['c0']);
  egal(s.choisirASupprimer(c, Date.parse(jour(2))), []);
});

test('surveillance : retard, vérification ancienne, espace faible', () => {
  const maintenant = Date.parse(jour(10));
  egal(s.alertesSurveillance({ derniereValide: jour(9.5), premiereValide: jour(1), derniereVerification: jour(5), libre: 3 * 2 ** 30 }, maintenant), []);
  egal(s.alertesSurveillance({ derniereValide: jour(8), premiereValide: jour(1), derniereVerification: jour(1), libre: 1 * 2 ** 30 }, maintenant),
    ['retard', 'verification', 'espace']);
  egal(s.alertesSurveillance({ derniereValide: null, premiereValide: null, derniereVerification: null, libre: Infinity }, maintenant),
    ['retard']);
});

test('point 5 : pas de fausse alerte « aucune vérification » juste après la première copie', () => {
  const maintenant = Date.parse(jour(10));
  egal(s.alertesSurveillance({ derniereValide: jour(9.8), premiereValide: jour(9.8), derniereVerification: null, libre: Infinity }, maintenant), []);
  // Mais si la vérification immédiate n'a jamais réussi, l'alerte arrive dès le lendemain.
  egal(s.alertesSurveillance({ derniereValide: jour(9.8), premiereValide: jour(8), derniereVerification: null, libre: Infinity }, maintenant), ['verification']);
});

test('point 3 : les codes ne partent par aucun e-mail, ils s’affichent un par un dans le journal du script', () => {
  const sc = creerScript();
  assert.equal(sc.mails.length, 0);
  sc.s.afficherCodeEcriture();
  sc.s.afficherCodeLecture();
  assert.equal(sc.journal[sc.journal.length - 2], sc.props.get('JETON_ECRITURE'));
  assert.equal(sc.journal[sc.journal.length - 1], sc.props.get('JETON_LECTURE'));
  assert.ok(!sc.journal[0].includes(sc.props.get('JETON_ECRITURE')));
});

const empreinte = (b) => createHash('sha256').update(b).digest('hex');
function deposerCopie(sc, nom, octets, tables = TABLES) {
  const e = sc.props.get('JETON_ECRITURE');
  const r1 = sc.appel({ jeton: e, action: 'debut', nom, taille: octets.length, sha256: empreinte(octets), morceaux: 1,
    empreintes: [empreinte(octets)], lignes: total(tables), fichiers: 0, tables });
  if (!r1.ok) return r1;
  // Date de la copie = son nom (les copies du test se suivent dans le temps).
  [...sc.fichiers.values()].filter((f) => f.name === nom && !f.trashed)
    .forEach((f) => { f.appProperties.date = nom.replace(/T(\d\d)-(\d\d)$/, 'T$1:$2:00.000Z'); });
  sc.appel({ jeton: e, action: 'morceau', nom, index: 0, donnees: octets.toString('base64') });
  return sc.appel({ jeton: e, action: 'fin', nom });
}
const etatDe = (sc, nom) => [...sc.fichiers.values()].find((f) => f.name === nom && !f.trashed).appProperties.etat;

test('point 4 : la corbeille compte dans l’espace utilisé, et seule notre corbeille est vidée en cas de besoin', () => {
  const Mo = 2 ** 20;
  const sc = creerScript({ limite: 2.6 * 2 ** 30, utilise: 0 });
  sc.quota.usageFixe = sc.quota.limit - 1350 * Mo; // il reste 1,35 Go libres
  // 8 copies valides de 100 Mo, sur 8 jours différents ; la plus ancienne part à la corbeille ensuite.
  for (let n = 0; n < 8; n++) {
    const r = deposerCopie(sc, `2026-01-0${n + 1}T03-07`, Buffer.alloc(100 * Mo, n + 1));
    assert.equal(r.ok, true, r.erreur);
  }
  assert.ok(sc.mails.some((m) => /presque plein/.test(m.sujet) && /corbeille/.test(m.texte)), 'alerte avec la part de la corbeille');
  // On jette 3 copies à la main : la place n'est PAS libérée tant qu'elles sont dans la corbeille.
  const copiesValides = () => [...sc.fichiers.values()].filter((f) => /^2026-01/.test(f.name) && !f.trashed);
  copiesValides().slice(0, 3).forEach((f) => { f.trashed = true; });
  const r = deposerCopie(sc, '2026-01-09T03-07', Buffer.alloc(100 * Mo, 9));
  assert.equal(r.ok, true, r.erreur);
  assert.equal(copiesValides().length, 5 + 1, 'les copies gardées ne sont jamais effacées pour faire de la place');
  const encoreEnCorbeille = [...sc.fichiers.values()].filter((f) => /^2026-01/.test(f.name) && f.trashed).length;
  assert.equal(encoreEnCorbeille, 2, 'seule la plus ancienne copie jetée a été effacée pour de bon, juste ce qu’il fallait');
  // Plus aucune place même corbeille vidée : la copie est refusée, sans rien toucher d'autre.
  sc.quota.usageFixe = sc.quota.limit;
  const refus = deposerCopie(sc, '2026-01-10T03-07', Buffer.alloc(Mo, 1));
  assert.equal(refus.erreur, 'espace Google Drive insuffisant');
  assert.equal(copiesValides().length, 6);
});

test('codes secrets : comparaison stricte', () => {
  assert.equal(s.jetonValide('abc', 'abc'), true);
  assert.equal(s.jetonValide('abd', 'abc'), false);
  assert.equal(s.jetonValide('', 'abc'), false);
  assert.equal(s.jetonValide(undefined, 'abc'), false);
});

test('un code de lecture ne peut pas déposer, un inconnu ne peut rien', () => {
  const sc = creerScript();
  const appel = (d) => JSON.parse(sc.s.doPost({ postData: { contents: JSON.stringify(d) } }).texte);
  const lecture = sc.props.get('JETON_LECTURE');
  assert.equal(appel({ jeton: lecture, action: 'test', nom: 'test-1', sha256: '0'.repeat(64), donnees: '' }).erreur, 'accès refusé');
  assert.equal(appel({ jeton: 'faux', action: 'liste' }).erreur, 'accès refusé');
  assert.equal(appel({ action: 'liste' }).erreur, 'accès refusé');
  assert.equal(appel({ jeton: lecture, action: 'liste' }).ok, true);
});

test('effacement définitif : seulement des copies déjà dans la corbeille, jamais une copie gardée', () => {
  const Mo = 2 ** 20;
  const sc = creerScript({ limite: 2 ** 30 });
  sc.quota.usageFixe = sc.quota.limit - 1500 * Mo;
  for (let n = 1; n <= 9; n++) assert.equal(deposerCopie(sc, `2026-02-0${n}T03-07`, Buffer.alloc(100 * Mo, n)).ok, true);
  const dossiers = () => [...sc.fichiers.values()].filter((f) => /^2026-02/.test(f.name));
  const gardees = dossiers().filter((f) => !f.trashed).map((f) => f.id);
  dossiers().filter((f) => !f.trashed).slice(0, 2).forEach((f) => { f.trashed = true; }); // 2 jetées
  const jetees = dossiers().filter((f) => f.trashed).map((f) => f.id);
  // Il faut beaucoup de place : tout ce qui est dans la corbeille peut partir, rien d'autre.
  sc.quota.usageFixe = sc.quota.limit - 900 * Mo;
  const r = deposerCopie(sc, '2026-02-10T03-07', Buffer.alloc(300 * Mo, 7));
  assert.ok(sc.suppressions.length > 0, 'au moins une copie de la corbeille effacée');
  for (const d of sc.suppressions) {
    assert.equal(d.dansLaCorbeille, true, d.nom + ' était dans la corbeille');
    assert.ok(jetees.includes(d.id), d.nom + ' faisait partie des copies jetées');
  }
  for (const id of gardees.filter((x) => !jetees.includes(x))) assert.ok(sc.fichiers.has(id), 'copie gardée intacte');
  // Même quand la corbeille est vide et la place manque : aucune copie gardée n'est effacée.
  sc.quota.usageFixe = sc.quota.limit;
  const avant = sc.suppressions.length;
  assert.equal(deposerCopie(sc, '2026-02-11T03-07', Buffer.alloc(Mo, 1)).erreur, 'espace Google Drive insuffisant');
  assert.equal(sc.suppressions.length, avant);
  assert.ok(r.ok || r.erreur === 'espace Google Drive insuffisant');
});

test('baisse normale de plus de 20 % : suspecte jusqu’à ce que VOUS acceptiez une nouvelle référence', () => {
  const sc = creerScript();
  const ko = 1024;
  const moinsDeleves = avec({ 'public.students': 30, 'auth.users': 32, 'public.users': 32, 'public.teacher_students': 29,
    'public.daily_verses': 1000, 'public.memorization_progress': 1100, 'public.self_tests': 1250, 'public.messages': 220 });
  for (let n = 1; n <= 3; n++) assert.equal(deposerCopie(sc, `2026-03-0${n}T03-07`, Buffer.alloc(100 * ko, n)).etat, 'valide');
  // Départ de 19 élèves : les copies suivantes restent suspectes tant que rien n'est accepté.
  assert.equal(deposerCopie(sc, '2026-03-04T03-07', Buffer.alloc(60 * ko, 4), moinsDeleves).etat, 'suspecte');
  assert.equal(deposerCopie(sc, '2026-03-05T03-07', Buffer.alloc(60 * ko, 5), moinsDeleves).etat, 'suspecte');
  // Rien ne l'accepte tout seul : ni une demande venue d'Internet, ni la surveillance quotidienne.
  const e = sc.props.get('JETON_ECRITURE');
  const l = sc.props.get('JETON_LECTURE');
  for (const jeton of [e, l]) {
    for (const action of ['accepterCopie', 'accepter', 'accepterDerniereCopieSuspecte']) {
      assert.equal(sc.appel({ jeton, action, nom: '2026-03-05T03-07' }).erreur, 'accès refusé');
    }
  }
  sc.s.surveiller();
  assert.equal(etatDe(sc, '2026-03-05T03-07'), 'suspecte');
  // Vous acceptez la plus récente : elle devient la référence, les suivantes sont valides.
  sc.s.accepterDerniereCopieSuspecte();
  assert.equal(etatDe(sc, '2026-03-05T03-07'), 'valide');
  assert.equal(etatDe(sc, '2026-03-04T03-07'), 'suspecte', 'une seule copie acceptée, celle qui est nommée');
  assert.match(sc.journal.join(' '), /2026-03-05T03-07 acceptée/);
  assert.equal(deposerCopie(sc, '2026-03-06T03-07', Buffer.alloc(61 * ko, 6), moinsDeleves).etat, 'valide');
  // Une vraie perte après la nouvelle référence est toujours détectée.
  assert.equal(deposerCopie(sc, '2026-03-07T03-07', Buffer.alloc(61 * ko, 7), avec({ ...moinsDeleves, 'public.daily_verses': 0 })).etat, 'suspecte');
  // On ne peut accepter qu'une copie suspecte existante, nommée précisément.
  assert.throws(() => sc.s.accepterCopie('2026-03-06T03-07'), /n’est pas suspecte/);
  assert.throws(() => sc.s.accepterCopie(''), /invalide/);
});

test('« fin » est répétable : un nouvel essai reçoit l’état déjà décidé, sans rien refaire', () => {
  const sc = creerScript();
  const e = sc.props.get('JETON_ECRITURE');
  for (let n = 1; n <= 8; n++) assert.equal(deposerCopie(sc, `2026-04-0${n}T03-07`, Buffer.alloc(1000, n)).etat, 'valide');
  const avant = JSON.stringify([...sc.fichiers.values()].map((f) => [f.id, f.trashed, f.appProperties]));
  const r = sc.appel({ jeton: e, action: 'fin', nom: '2026-04-08T03-07' });
  assert.equal(r.ok, true);
  assert.equal(r.etat, 'valide');
  assert.equal(r.repetee, true);
  assert.equal(r.effacees, 0);
  assert.equal(JSON.stringify([...sc.fichiers.values()].map((f) => [f.id, f.trashed, f.appProperties])), avant, 'rien n’a changé');
  // Une copie suspecte reste suspecte au nouvel essai.
  assert.equal(deposerCopie(sc, '2026-04-09T03-07', Buffer.alloc(100, 9)).etat, 'suspecte');
  const mailsAvant = sc.mails.length;
  assert.equal(sc.appel({ jeton: e, action: 'fin', nom: '2026-04-09T03-07' }).etat, 'suspecte');
  assert.equal(sc.mails.length, mailsAvant, 'pas de deuxième e-mail');
  // Seul le code d'écriture peut l'appeler.
  assert.equal(sc.appel({ jeton: sc.props.get('JETON_LECTURE'), action: 'fin', nom: '2026-04-08T03-07' }).erreur, 'accès refusé');
});
