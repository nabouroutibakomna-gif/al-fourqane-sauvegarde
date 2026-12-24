import assert from 'node:assert/strict';
import { test } from 'node:test';
import { creerScript } from './simulateur.mjs';

const { s } = creerScript();
// Les tableaux viennent du bac à sable du script : on compare leur contenu.
const egal = (a, b) => assert.equal(JSON.stringify(a), JSON.stringify(b));
const jour = (n) => new Date(Date.UTC(2027, 0, 1) + n * 864e5).toISOString();
const copie = (n, etat = 'valide', taille = 1000, lignes = 5000) => ({ nom: 'c' + n, date: jour(n), etat, taille, lignes });

test('une copie vide est suspecte', () => {
  assert.equal(s.evaluerCopie({ taille: 0, lignes: 10 }, []).etat, 'suspecte');
  assert.equal(s.evaluerCopie({ taille: 10, lignes: 0 }, []).etat, 'suspecte');
});

test('la première copie normale est valide', () => {
  assert.equal(s.evaluerCopie({ taille: 10, lignes: 10 }, []).etat, 'valide');
});

test('une copie de moins de la moitié des précédentes est suspecte', () => {
  const prec = [copie(1), copie(2), copie(3)];
  assert.equal(s.evaluerCopie({ taille: 499, lignes: 5000 }, prec).etat, 'suspecte');
  assert.equal(s.evaluerCopie({ taille: 1000, lignes: 2400 }, prec).etat, 'suspecte');
  assert.equal(s.evaluerCopie({ taille: 600, lignes: 4000 }, prec).etat, 'valide');
});

test('moins de 7 copies valides : rien n’est effacé, même très anciennes', () => {
  const c = [0, 100, 200, 300, 400, 500].map((n) => copie(n));
  egal(s.choisirASupprimer(c, Date.parse(jour(600))), []);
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
  egal(s.alertesSurveillance({ derniereValide: jour(9.5), derniereVerification: jour(5), libre: 3 * 2 ** 30 }, maintenant), []);
  egal(s.alertesSurveillance({ derniereValide: jour(8), derniereVerification: jour(1), libre: 1 * 2 ** 30 }, maintenant),
    ['retard', 'verification', 'espace']);
  egal(s.alertesSurveillance({ derniereValide: null, derniereVerification: null, libre: Infinity }, maintenant),
    ['retard', 'verification']);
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
