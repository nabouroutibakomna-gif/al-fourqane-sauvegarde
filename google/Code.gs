/**
 * Al-Fourqane — dépôt des sauvegardes chiffrées dans Google Drive.
 *
 * Ce script tourne dans votre propre compte Google. Il a seulement le droit « drive.file » :
 * il ne voit QUE les fichiers et dossiers qu'il a créés lui-même (le dossier des sauvegardes),
 * jamais le reste de votre Drive.
 *
 * Deux codes secrets :
 *  - le code d'ÉCRITURE (programme de sauvegarde) : déposer une copie, signaler un échec ;
 *  - le code de LECTURE (vérification du dimanche) : relire une copie, donner le résultat.
 * Les copies sont chiffrées avant d'arriver ici : ce script ne peut pas les ouvrir.
 *
 * Règles de conservation : 1 copie par jour pendant 30 jours + 1 copie par mois pendant 12 mois,
 * jamais moins de 7 copies valides, et RIEN n'est effacé si la nouvelle copie est vide,
 * incomplète, anormalement petite, ou si une table importante est vidée ou perd plus de 20 %.
 */

const NOM_DOSSIER = 'Al-Fourqane – sauvegardes';
const DRIVE = 'https://www.googleapis.com/drive/v3';
const ENVOI = 'https://www.googleapis.com/upload/drive/v3/files';
const DOSSIER_MIME = 'application/vnd.google-apps.folder';
const GO = 1024 * 1024 * 1024;
const REGLES = {
  quotidiennes: 30,
  mensuelles: 12,
  minimum: 7,
  seuil: 0.5, // en dessous de la moitié des copies précédentes : copie « suspecte »
  perteTable: 0.2, // une table importante qui perd plus de 20 % : copie « suspecte »
  margeEnvoi: 500 * 1024 * 1024,
  alerteOctets: 2 * GO,
  retardHeures: 30,
  retardVerifJours: 8,
  enCoursJours: 3,
  suspecteJours: 30,
  maxMorceaux: 2000,
};
// Tables dont la perte serait grave (leçons, progrès, comptes, messages).
const TABLES_SURVEILLEES = [
  'auth.users', 'public.users', 'public.students', 'public.teacher_students',
  'public.daily_verses', 'public.memorization_progress', 'public.self_tests', 'public.messages',
];
const NOM_TABLE = /^[a-z_]+\.[A-Za-z0-9_]+$/;
const NOM_COPIE = /^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}$/;
const NOM_TEST = /^test-\d{1,4}$/;
const EMPREINTE = /^[0-9a-f]{64}$/;

// ---------------------------------------------------------------------------
// Règles pures (sans Drive) — vérifiées par les tests automatiques du dépôt.
// ---------------------------------------------------------------------------

function mediane(valeurs) {
  const v = valeurs.slice().sort((a, b) => a - b);
  if (!v.length) return 0;
  const m = Math.floor(v.length / 2);
  return v.length % 2 ? v[m] : (v[m - 1] + v[m]) / 2;
}

/**
 * Valide, ou suspecte (gardée, signalée, ne déclenche aucun effacement).
 * precedentes : copies valides, les plus récentes d'abord.
 * tablesAvant : nombre de lignes par table dans la dernière copie valide (ou null).
 */
function evaluerCopie(nouvelle, precedentes, tablesAvant) {
  if (!(nouvelle.taille > 0) || !(nouvelle.lignes > 0)) {
    return { etat: 'suspecte', raison: 'copie vide' };
  }
  const tables = nouvelle.tables || {};
  for (const t of TABLES_SURVEILLEES) {
    if (!(t in tables)) return { etat: 'suspecte', raison: 'table ' + t + ' absente de la copie' };
    const avant = tablesAvant && t in tablesAvant ? tablesAvant[t] : 0;
    if (avant > 0 && tables[t] === 0) return { etat: 'suspecte', raison: 'table ' + t + ' devenue vide' };
    if (avant > 0 && tables[t] < (1 - REGLES.perteTable) * avant) {
      return { etat: 'suspecte', raison: 'table ' + t + ' : ' + avant + ' lignes avant, ' + tables[t] + ' maintenant' };
    }
  }
  const ref = precedentes.slice(0, REGLES.minimum);
  if (ref.length) {
    if (nouvelle.taille < REGLES.seuil * mediane(ref.map((c) => c.taille))) {
      return { etat: 'suspecte', raison: 'copie beaucoup plus petite que les précédentes' };
    }
    if (nouvelle.lignes < REGLES.seuil * mediane(ref.map((c) => c.lignes))) {
      return { etat: 'suspecte', raison: 'beaucoup moins de lignes que dans les copies précédentes' };
    }
  }
  return { etat: 'valide', raison: '' };
}

/**
 * Noms des copies à mettre à la corbeille. Appelé seulement après une nouvelle copie valide.
 * On compte par JOUR : la plus récente copie valide de chacun des 30 derniers jours qui en ont une.
 * Plusieurs lancements le même jour ne chassent donc jamais les jours précédents.
 */
function choisirASupprimer(copies, maintenant) {
  const recentesDabord = (a, b) => (a.date < b.date ? 1 : a.date > b.date ? -1 : 0);
  const valides = copies.filter((c) => c.etat === 'valide').sort(recentesDabord);
  if (valides.length < REGLES.minimum) return [];

  const parJour = new Map(); // jour -> copie valide la plus récente de ce jour
  for (const c of valides) if (!parJour.has(c.date.slice(0, 10))) parJour.set(c.date.slice(0, 10), c);
  const jours = Array.from(parJour.keys()).sort().reverse();

  const garder = new Set(valides.slice(0, REGLES.minimum).map((c) => c.nom));
  jours.slice(0, REGLES.quotidiennes).forEach((j) => garder.add(parJour.get(j).nom));
  const premierJourDuMois = new Map();
  for (const j of jours) premierJourDuMois.set(j.slice(0, 7), j); // le dernier écrit est le plus ancien jour du mois
  Array.from(premierJourDuMois.keys()).sort().reverse().slice(0, REGLES.mensuelles)
    .forEach((mois) => garder.add(parJour.get(premierJourDuMois.get(mois)).nom));

  const ageJours = (d) => (maintenant - Date.parse(d)) / 864e5;
  const validesPlusRecentes = (d) => valides.filter((v) => v.date > d).length;
  const aSupprimer = [];
  for (const c of copies) {
    if (c.etat === 'valide') {
      if (!garder.has(c.nom)) aSupprimer.push(c.nom);
    } else {
      const delai = c.etat === 'en-cours' ? REGLES.enCoursJours : REGLES.suspecteJours;
      if (ageJours(c.date) > delai && validesPlusRecentes(c.date) >= REGLES.minimum) aSupprimer.push(c.nom);
    }
  }
  return aSupprimer;
}

/** Alertes à envoyer par la surveillance quotidienne. */
function alertesSurveillance(etat, maintenant) {
  const alertes = [];
  const heures = (d) => (d ? (maintenant - Date.parse(d)) / 36e5 : Infinity);
  if (heures(etat.derniereValide) > REGLES.retardHeures) alertes.push('retard');
  if (etat.derniereVerification) {
    if (heures(etat.derniereVerification) > REGLES.retardVerifJours * 24) alertes.push('verification');
  } else if (etat.premiereValide && heures(etat.premiereValide) > REGLES.retardHeures) {
    // Une vérification est lancée juste après la première copie : sans elle, il y a un problème.
    alertes.push('verification');
  }
  if (etat.libre < REGLES.alerteOctets) alertes.push('espace');
  return alertes;
}

/**
 * Copies valides servant de comparaison : on s'arrête à la dernière copie que le propriétaire
 * a acceptée lui-même comme nouvelle référence (après une baisse normale, par exemple des départs d'élèves).
 * precedentes : copies valides, les plus récentes d'abord.
 */
function depuisDerniereReference(precedentes) {
  const i = precedentes.findIndex((c) => c.reference);
  return i < 0 ? precedentes : precedentes.slice(0, i + 1);
}

function jetonValide(donne, attendu) {
  if (typeof donne !== 'string' || !attendu || donne.length !== attendu.length) return false;
  let x = 0;
  for (let i = 0; i < donne.length; i++) x |= donne.charCodeAt(i) ^ attendu.charCodeAt(i);
  return x === 0;
}

function hex(octets) {
  return octets.map((b) => ((b + 256) % 256).toString(16).padStart(2, '0')).join('');
}

// ---------------------------------------------------------------------------
// Accès à Drive (seulement les fichiers créés par ce script).
// ---------------------------------------------------------------------------

function api(methode, url, corps, octets) {
  const options = {
    method: methode,
    headers: { Authorization: 'Bearer ' + ScriptApp.getOAuthToken() },
    muteHttpExceptions: true,
  };
  if (octets !== undefined) {
    options.payload = octets;
    options.contentType = 'application/octet-stream';
  } else if (corps !== undefined) {
    options.payload = JSON.stringify(corps);
    options.contentType = 'application/json';
  }
  const r = UrlFetchApp.fetch(url, options);
  if (r.getResponseCode() >= 300) throw new Error('Drive a répondu ' + r.getResponseCode());
  return r;
}

function lireJson(r) {
  const t = r.getContentText();
  return t ? JSON.parse(t) : {};
}

function creerDossier(nom, parent, proprietes) {
  const corps = { name: nom, mimeType: DOSSIER_MIME, appProperties: proprietes || {} };
  if (parent) corps.parents = [parent];
  return lireJson(api('post', DRIVE + '/files?fields=id', corps)).id;
}

function deposer(nom, parent, octets) {
  const r = api('post', ENVOI + '?uploadType=resumable', { name: nom, parents: [parent] });
  const entetes = r.getHeaders();
  const lieu = entetes.Location || entetes.location;
  if (!lieu) throw new Error('Drive n’a pas donné d’adresse d’envoi');
  return lireJson(api('put', lieu, undefined, octets)).id;
}

function lister(parent, champs, dansCorbeille) {
  const q = encodeURIComponent("'" + parent + "' in parents and trashed = " + (dansCorbeille ? 'true' : 'false'));
  let page = '';
  let tout = [];
  do {
    const url = DRIVE + '/files?pageSize=1000&q=' + q + '&fields=nextPageToken,files(' + champs + ')' +
      (page ? '&pageToken=' + encodeURIComponent(page) : '');
    const r = lireJson(api('get', url));
    tout = tout.concat(r.files || []);
    page = r.nextPageToken || '';
  } while (page);
  return tout;
}

function lireOctets(id) {
  return api('get', DRIVE + '/files/' + id + '?alt=media').getContent();
}

function modifier(id, corps) {
  api('patch', DRIVE + '/files/' + id, corps);
}

function mettreALaCorbeille(id) {
  modifier(id, { trashed: true });
}

/**
 * Espace libre réel. Pour Google, « usage » compte AUSSI la corbeille : une copie mise à la
 * corbeille occupe encore de la place pendant 30 jours. On le calcule donc corbeille comprise.
 */
function espace() {
  const q = lireJson(api('get', DRIVE + '/about?fields=storageQuota')).storageQuota || {};
  return {
    libre: q.limit ? Number(q.limit) - Number(q.usage) : Infinity,
    corbeille: Number(q.usageInDriveTrash || 0),
  };
}

function espaceLibre() {
  return espace().libre;
}

/**
 * Si la place manque pour une nouvelle copie, efface pour de bon les anciennes copies que
 * les règles ont DÉJÀ mises à la corbeille (les plus anciennes d'abord). Jamais une copie gardée.
 */
function faireDeLaPlace(besoin) {
  if (espaceLibre() >= besoin) return;
  const jetees = lister(racine(), 'id,name,mimeType', true)
    .filter((f) => f.mimeType === DOSSIER_MIME && NOM_COPIE.test(f.name))
    .sort((a, b) => (a.name < b.name ? -1 : 1));
  for (const f of jetees) {
    api('delete', DRIVE + '/files/' + f.id);
    if (espaceLibre() >= besoin) return;
  }
  throw new Error('espace Google Drive insuffisant');
}

function alerteEspace() {
  const e = espace();
  if (e.libre < REGLES.alerteOctets) {
    prevenir('espace', 'espace Google Drive presque plein',
      'Il reste ' + (e.libre / GO).toFixed(1) + ' Go libres dans votre Google Drive (moins de 2 Go).\n' +
      'Dont ' + (e.corbeille / GO).toFixed(1) + ' Go occupés par la corbeille, qui se vide seule après 30 jours.\n' +
      'Libérez de la place pour que les sauvegardes continuent.');
  }
}

function proprietes() {
  return PropertiesService.getScriptProperties();
}

function racine() {
  const id = proprietes().getProperty('DOSSIER_ID');
  if (!id) throw new Error('script pas encore installé');
  return id;
}

function copies() {
  return lister(racine(), 'id,name,mimeType,appProperties')
    .filter((f) => f.mimeType === DOSSIER_MIME && NOM_COPIE.test(f.name))
    .map((f) => {
      const p = f.appProperties || {};
      return {
        id: f.id,
        nom: f.name,
        etat: p.etat || 'en-cours',
        date: p.date || '1970-01-01T00:00:00.000Z',
        taille: Number(p.taille || 0),
        lignes: Number(p.lignes || 0),
        reference: p.reference === 'oui',
        raison: p.raison || '',
      };
    });
}

function trouverCopie(nom) {
  const c = copies().filter((x) => x.nom === nom);
  if (c.length !== 1) throw new Error('copie introuvable');
  return c[0];
}

function lireManifeste(dossier) {
  const m = lister(dossier, 'id,name').filter((f) => f.name === 'manifeste.json');
  if (m.length !== 1) throw new Error('manifeste introuvable');
  return JSON.parse(Utilities.newBlob(lireOctets(m[0].id)).getDataAsString());
}

function nomMorceau(i) {
  return 'morceau-' + String(i).padStart(4, '0');
}

function dossierTest() {
  const p = proprietes();
  let id = p.getProperty('DOSSIER_TEST');
  if (!id) {
    id = creerDossier('essais', racine(), {});
    p.setProperty('DOSSIER_TEST', id);
  }
  return id;
}

function emailProprietaire() {
  return Session.getEffectiveUser().getEmail();
}

/** Envoie un e-mail au propriétaire ; une même alerte au plus une fois par 20 heures. */
function prevenir(cle, sujet, texte) {
  const p = proprietes();
  const k = 'ALERTE_' + cle;
  if (cle && Date.now() - Number(p.getProperty(k) || 0) < 20 * 36e5) return;
  MailApp.sendEmail(emailProprietaire(), 'Al-Fourqane – ' + sujet, texte);
  if (cle) p.setProperty(k, String(Date.now()));
}

// ---------------------------------------------------------------------------
// Actions reçues du programme de sauvegarde.
// ---------------------------------------------------------------------------

function nombre(v, min, max) {
  if (typeof v !== 'number' || !Number.isInteger(v) || v < min || v > max) throw new Error('valeur invalide');
  return v;
}

const ACTIONS_ECRITURE = {
  debut(d) {
    if (!NOM_COPIE.test(d.nom)) throw new Error('nom invalide');
    const morceaux = nombre(d.morceaux, 1, REGLES.maxMorceaux);
    if (!Array.isArray(d.empreintes) || d.empreintes.length !== morceaux || !d.empreintes.every((e) => EMPREINTE.test(e))) {
      throw new Error('empreintes invalides');
    }
    if (!EMPREINTE.test(d.sha256)) throw new Error('empreinte invalide');
    const manifeste = {
      nom: d.nom,
      taille: nombre(d.taille, 1, 1e12),
      sha256: d.sha256,
      morceaux: morceaux,
      empreintes: d.empreintes,
      lignes: nombre(d.lignes, 0, 1e12),
      fichiers: nombre(d.fichiers, 0, 1e9),
      tables: {},
    };
    const tables = d.tables || {};
    const noms = Object.keys(tables);
    if (noms.length > 1000) throw new Error('trop de tables');
    for (const t of noms) {
      if (!NOM_TABLE.test(t)) throw new Error('nom de table invalide');
      manifeste.tables[t] = nombre(tables[t], 0, 1e12);
    }
    faireDeLaPlace(manifeste.taille + REGLES.margeEnvoi);
    copies().filter((c) => c.nom === d.nom).forEach((c) => {
      if (c.etat !== 'en-cours') throw new Error('cette copie existe déjà');
      mettreALaCorbeille(c.id); // reprise d'un envoi interrompu
    });
    const dossier = creerDossier(d.nom, racine(), { etat: 'en-cours', date: new Date().toISOString() });
    deposer('manifeste.json', dossier, Utilities.newBlob(JSON.stringify(manifeste)).getBytes());
    return {};
  },

  morceau(d) {
    const copie = trouverCopie(d.nom);
    if (copie.etat !== 'en-cours') throw new Error('copie déjà terminée');
    const m = lireManifeste(copie.id);
    const i = nombre(d.index, 0, m.morceaux - 1);
    const octets = Utilities.base64Decode(d.donnees);
    const recu = hex(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, octets));
    if (recu !== m.empreintes[i]) throw new Error('morceau abîmé pendant l’envoi');
    lister(copie.id, 'id,name').filter((f) => f.name === nomMorceau(i)).forEach((f) => mettreALaCorbeille(f.id));
    deposer(nomMorceau(i), copie.id, octets);
    return {};
  },

  fin(d) {
    const verrou = LockService.getScriptLock();
    verrou.waitLock(60000);
    try {
      const copie = trouverCopie(d.nom);
      if (copie.etat !== 'en-cours') {
        // « fin » est répétable : si la première réponse s'est perdue, le nouvel essai reçoit
        // simplement l'état déjà décidé, sans rien refaire ni rien effacer.
        return {
          etat: copie.etat, raison: copie.raison, effacees: 0, repetee: true,
          dejaVerifiee: !!proprietes().getProperty('DERNIERE_VERIFICATION'),
        };
      }
      const m = lireManifeste(copie.id);
      const stockes = lister(copie.id, 'id,name,size,sha256Checksum');
      let total = 0;
      for (let i = 0; i < m.morceaux; i++) {
        const f = stockes.filter((x) => x.name === nomMorceau(i));
        if (f.length !== 1) throw new Error('morceau manquant');
        // Empreinte du fichier tel que Google l'a réellement enregistré.
        const stocke = f[0].sha256Checksum ||
          hex(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, lireOctets(f[0].id)));
        if (stocke !== m.empreintes[i]) throw new Error('morceau différent dans Drive');
        total += Number(f[0].size);
      }
      if (total !== m.taille) throw new Error('taille différente dans Drive');

      const precedentes = depuisDerniereReference(copies()
        .filter((c) => c.etat === 'valide' && c.nom !== copie.nom)
        .sort((a, b) => (a.date < b.date ? 1 : -1)));
      const tablesAvant = precedentes.length ? lireManifeste(precedentes[0].id).tables || null : null;
      const ev = evaluerCopie({ taille: m.taille, lignes: m.lignes, tables: m.tables }, precedentes, tablesAvant);
      modifier(copie.id, {
        appProperties: { etat: ev.etat, taille: String(m.taille), lignes: String(m.lignes), raison: ev.raison.slice(0, 80) },
      });

      let effacees = 0;
      if (ev.etat === 'valide') {
        const aSupprimer = choisirASupprimer(copies(), Date.now());
        copies().filter((c) => aSupprimer.indexOf(c.nom) >= 0).forEach((c) => { mettreALaCorbeille(c.id); effacees++; });
      } else {
        prevenir('', 'sauvegarde suspecte',
          'La sauvegarde ' + copie.nom + ' semble anormale (' + ev.raison + ').\n' +
          'Elle est gardée, mais aucune ancienne copie n’a été effacée.\n' +
          'Transférez ce message à la personne qui s’occupe de l’application.');
      }
      alerteEspace();
      return {
        etat: ev.etat, raison: ev.raison, effacees: effacees,
        dejaVerifiee: !!proprietes().getProperty('DERNIERE_VERIFICATION'),
      };
    } finally {
      verrou.releaseLock();
    }
  },

  test(d) {
    if (!NOM_TEST.test(d.nom) || !EMPREINTE.test(d.sha256)) throw new Error('essai invalide');
    const octets = Utilities.base64Decode(d.donnees);
    if (hex(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, octets)) !== d.sha256) {
      throw new Error('essai abîmé pendant l’envoi');
    }
    const dossier = dossierTest();
    lister(dossier, 'id,name').filter((f) => f.name === d.nom).forEach((f) => mettreALaCorbeille(f.id));
    deposer(d.nom, dossier, octets);
    return {};
  },

  'test-fin'() {
    lister(dossierTest(), 'id').forEach((f) => mettreALaCorbeille(f.id));
    return {};
  },
};

const ACTIONS_LECTURE = {
  liste() {
    return {
      copies: copies().filter((c) => c.etat === 'valide')
        .sort((a, b) => (a.date < b.date ? 1 : -1))
        .map((c) => ({ nom: c.nom, date: c.date })),
    };
  },

  manifeste(d) {
    const copie = trouverCopie(d.nom);
    if (copie.etat !== 'valide') throw new Error('copie non valide');
    return { manifeste: lireManifeste(copie.id) };
  },

  lire(d) {
    let parent;
    let nom;
    if (d.test) {
      if (!NOM_TEST.test(d.nom)) throw new Error('essai invalide');
      parent = dossierTest();
      nom = d.nom;
    } else {
      const copie = trouverCopie(d.nom);
      parent = copie.id;
      nom = nomMorceau(nombre(d.index, 0, REGLES.maxMorceaux));
    }
    const f = lister(parent, 'id,name').filter((x) => x.name === nom);
    if (f.length !== 1) throw new Error('morceau introuvable');
    return { donnees: Utilities.base64Encode(lireOctets(f[0].id)) };
  },

  verification(d) {
    if (d.resultat === 'ok') {
      proprietes().setProperty('DERNIERE_VERIFICATION', new Date().toISOString());
      return {};
    }
    prevenir('', 'la vérification de la sauvegarde a échoué',
      'La vérification hebdomadaire n’a pas pu relire ou restaurer la dernière copie.\n' +
      'Étape : ' + String(d.etape || '?').slice(0, 100) + '\n\n' + String(d.detail || '').slice(0, 3000) +
      '\n\nTransférez ce message à la personne qui s’occupe de l’application.');
    return {};
  },
};

function signalerEchec(d) {
  prevenir('', 'la sauvegarde a échoué',
    'La sauvegarde de cette nuit n’a pas pu se faire.\nÉtape : ' + String(d.etape || '?').slice(0, 100) +
    '\n\n' + String(d.detail || '').slice(0, 3000) +
    '\n\nLes anciennes copies sont intactes. Transférez ce message à la personne qui s’occupe de l’application.');
  return {};
}

function traiter(d) {
  const p = proprietes();
  const ecriture = jetonValide(d.jeton, p.getProperty('JETON_ECRITURE'));
  const lecture = jetonValide(d.jeton, p.getProperty('JETON_LECTURE'));
  if (d.action === 'echec' && (ecriture || lecture)) return signalerEchec(d);
  if (ecriture && Object.prototype.hasOwnProperty.call(ACTIONS_ECRITURE, d.action)) return ACTIONS_ECRITURE[d.action](d);
  if (lecture && Object.prototype.hasOwnProperty.call(ACTIONS_LECTURE, d.action)) return ACTIONS_LECTURE[d.action](d);
  throw new Error('accès refusé');
}

function doPost(e) {
  let reponse;
  try {
    reponse = traiter(JSON.parse(e.postData.contents));
    reponse.ok = true;
  } catch (err) {
    reponse = { ok: false, erreur: String((err && err.message) || err).slice(0, 200) };
  }
  return ContentService.createTextOutput(JSON.stringify(reponse)).setMimeType(ContentService.MimeType.JSON);
}

function doGet() {
  return ContentService.createTextOutput('{"ok":false}').setMimeType(ContentService.MimeType.JSON);
}

// ---------------------------------------------------------------------------
// Surveillance quotidienne (déclencheur horaire) et installation.
// ---------------------------------------------------------------------------

function surveiller() {
  const valides = copies().filter((c) => c.etat === 'valide').sort((a, b) => (a.date < b.date ? 1 : -1));
  const alertes = alertesSurveillance({
    derniereValide: valides.length ? valides[0].date : null,
    premiereValide: valides.length ? valides[valides.length - 1].date : null,
    derniereVerification: proprietes().getProperty('DERNIERE_VERIFICATION'),
    libre: espaceLibre(),
  }, Date.now());
  if (alertes.indexOf('retard') >= 0) {
    prevenir('retard', 'aucune sauvegarde depuis plus d’un jour',
      'Aucune sauvegarde réussie n’est arrivée depuis plus de 30 heures.\n' +
      'Le programme de sauvegarde ne s’est peut-être pas lancé. Prévenez la personne qui s’occupe de l’application.');
  }
  if (alertes.indexOf('verification') >= 0) {
    prevenir('verification', 'aucune vérification réussie depuis 8 jours',
      'La vérification hebdomadaire des sauvegardes n’a pas réussi depuis plus de 8 jours.\n' +
      'Prévenez la personne qui s’occupe de l’application.');
  }
  if (alertes.indexOf('espace') >= 0) alerteEspace();
}

function nouveauCode() {
  return (Utilities.getUuid() + Utilities.getUuid()).replace(/-/g, '');
}

/** À lancer une fois. Crée le dossier, les deux codes secrets et la surveillance quotidienne. */
function installer() {
  const p = proprietes();
  if (!p.getProperty('DOSSIER_ID')) p.setProperty('DOSSIER_ID', creerDossier(NOM_DOSSIER, null, {}));
  if (!p.getProperty('JETON_ECRITURE')) p.setProperty('JETON_ECRITURE', nouveauCode());
  if (!p.getProperty('JETON_LECTURE')) p.setProperty('JETON_LECTURE', nouveauCode());
  if (!ScriptApp.getProjectTriggers().some((t) => t.getHandlerFunction() === 'surveiller')) {
    ScriptApp.newTrigger('surveiller').timeBased().everyDays(1).atHour(10).create();
  }
  Logger.log('Installation terminée. Les codes ne sont envoyés nulle part : ' +
    'lancez « afficherCodeEcriture » puis « afficherCodeLecture » pour les copier un par un.');
}

/** Affiche le code d'écriture dans le journal d'exécution, pour le copier dans le secret GitHub DRIVE_JETON_ECRITURE. */
function afficherCodeEcriture() {
  Logger.log(proprietes().getProperty('JETON_ECRITURE'));
}

/** Affiche le code de lecture dans le journal d'exécution, pour le copier dans le secret GitHub DRIVE_JETON_LECTURE. */
function afficherCodeLecture() {
  Logger.log(proprietes().getProperty('JETON_LECTURE'));
}

// ---------------------------------------------------------------------------
// À lancer VOUS-MÊME, depuis l'éditeur du script. Aucun déclencheur, aucune demande
// venue d'Internet ne peut appeler ces fonctions.
// ---------------------------------------------------------------------------

/** Affiche les copies suspectes, avec leur raison. Ne change rien. */
function voirCopiesSuspectes() {
  const s = copies().filter((c) => c.etat === 'suspecte').sort((a, b) => (a.date < b.date ? 1 : -1));
  if (!s.length) Logger.log('Aucune copie suspecte.');
  s.forEach((c) => Logger.log(c.nom + ' : ' + (c.raison || 'raison non notée')));
}

/**
 * Accepte une copie suspecte précise comme NOUVELLE RÉFÉRENCE, quand la baisse est normale
 * (départ d'élèves, nettoyage voulu…). Les copies suivantes seront comparées à elle.
 * N'efface rien.
 */
function accepterCopie(nom) {
  if (typeof nom !== 'string' || !NOM_COPIE.test(nom)) throw new Error('Nom de copie invalide : ' + nom);
  const copie = trouverCopie(nom);
  if (copie.etat !== 'suspecte') throw new Error('La copie ' + nom + ' n’est pas suspecte (état : ' + copie.etat + ').');
  lireManifeste(copie.id); // copie complète : son manifeste doit exister
  modifier(copie.id, {
    appProperties: { etat: 'valide', reference: 'oui', acceptee: new Date().toISOString().slice(0, 19) },
  });
  Logger.log('Copie ' + nom + ' acceptée comme nouvelle référence. Raison qui l’avait rendue suspecte : ' +
    (copie.raison || 'non notée'));
}

/** Accepte la copie suspecte la plus récente (affiche son nom et sa raison). */
function accepterDerniereCopieSuspecte() {
  const s = copies().filter((c) => c.etat === 'suspecte').sort((a, b) => (a.date < b.date ? 1 : -1));
  if (!s.length) {
    Logger.log('Aucune copie suspecte : rien à accepter.');
    return;
  }
  accepterCopie(s[0].nom);
}

/** Si un code a fuité : en crée deux nouveaux (il faudra mettre à jour les secrets GitHub). */
function changerLesCodes() {
  proprietes().deleteProperty('JETON_ECRITURE');
  proprietes().deleteProperty('JETON_LECTURE');
  installer();
}
