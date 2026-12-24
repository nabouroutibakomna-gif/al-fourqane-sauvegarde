// Simulateur local pour les tests : exécute le vrai google/Code.gs avec un faux Google Drive
// en mémoire, derrière un faux serveur « script.google.com » (POST puis redirection, comme Google).
// Il simule aussi le stockage Supabase (téléchargement des fichiers).
import { createHash, randomUUID } from 'node:crypto';
import { readFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import { join, dirname } from 'node:path';
import vm from 'node:vm';

const RACINE_TESTS = new URL('.', import.meta.url).pathname;
const CODE = readFileSync(join(RACINE_TESTS, '../google/Code.gs'), 'utf8');

export function creerScript(options = {}) {
  const fichiers = new Map(); // id -> {id,name,mimeType,parents,appProperties,trashed,content}
  const envois = new Map();
  const props = new Map();
  const mails = [];
  const journal = [];
  const suppressions = []; // effacements définitifs demandés à Drive
  let quota = { limit: options.limite ?? 15 * 2 ** 30, usageFixe: options.utilise ?? 0 };

  const octets = (buf) => Array.from(new Int8Array(buf.buffer, buf.byteOffset, buf.length));
  const tampon = (arr) => Buffer.from(Int8Array.from(arr).buffer);
  const reponse = (code, corps, entetes = {}) => ({
    getResponseCode: () => code,
    getContentText: () => (typeof corps === 'string' ? corps : JSON.stringify(corps)),
    getContent: () => octets(Buffer.isBuffer(corps) ? corps : Buffer.from(JSON.stringify(corps))),
    getHeaders: () => entetes,
  });
  const nouveauFichier = (meta, contenu) => {
    const id = 'f' + randomUUID().slice(0, 8);
    const f = { id, name: meta.name, mimeType: meta.mimeType || 'application/octet-stream', parents: meta.parents || ['root'],
      appProperties: { ...(meta.appProperties || {}) }, trashed: false, content: contenu || null };
    fichiers.set(id, f);
    return f;
  };
  const vue = (f) => {
    const v = { id: f.id, name: f.name, mimeType: f.mimeType, appProperties: f.appProperties };
    if (f.content) {
      v.size = String(f.content.length);
      if (!options.sansEmpreinteDrive) v.sha256Checksum = createHash('sha256').update(f.content).digest('hex');
    }
    return v;
  };

  const UrlFetchApp = {
    fetch(url, o) {
      const m = (o.method || 'get').toLowerCase();
      if (url.startsWith('mem://envoi/') && m === 'put') {
        const meta = envois.get(url);
        const contenu = tampon(o.payload);
        if (options.abimerDepot) contenu[0] ^= 1;
        return reponse(200, { id: nouveauFichier(meta, contenu).id });
      }
      const u = new URL(url);
      const chemin = u.pathname;
      if (m === 'post' && chemin === '/upload/drive/v3/files') {
        const cle = 'mem://envoi/' + randomUUID();
        envois.set(cle, JSON.parse(o.payload));
        return reponse(200, '', { Location: cle });
      }
      if (m === 'post' && chemin === '/drive/v3/files') return reponse(200, { id: nouveauFichier(JSON.parse(o.payload)).id });
      if (m === 'get' && chemin === '/drive/v3/files') {
        const q = u.searchParams.get('q');
        const parent = /'([^']+)' in parents/.exec(q)[1];
        const corbeille = /trashed = true/.test(q);
        return reponse(200, { files: [...fichiers.values()].filter((f) => f.trashed === corbeille && f.parents.includes(parent)).map(vue) });
      }
      if (m === 'get' && chemin === '/drive/v3/about') {
        // Comme Google : « usage » compte aussi la corbeille. Un dossier compte ses fichiers.
        const dansCorbeille = (f) => f.trashed || f.parents.some((p) => fichiers.get(p) && dansCorbeille(fichiers.get(p)));
        const tous = [...fichiers.values()].filter((f) => f.content);
        const taille = (l) => l.reduce((s, f) => s + f.content.length, 0);
        return reponse(200, { storageQuota: { limit: String(quota.limit), usage: String(quota.usageFixe + taille(tous)),
          usageInDriveTrash: String(taille(tous.filter(dansCorbeille))) } });
      }
      const id = chemin.split('/').pop();
      const f = fichiers.get(id);
      if (!f) return reponse(404, {});
      if (m === 'get' && u.searchParams.get('alt') === 'media') return reponse(200, f.content);
      if (m === 'delete') {
        suppressions.push({ id, nom: f.name, dansLaCorbeille: f.trashed });
        const effacer = (id2) => { [...fichiers.values()].filter((x) => x.parents.includes(id2)).forEach((x) => effacer(x.id)); fichiers.delete(id2); };
        effacer(id);
        return reponse(204, '');
      }
      if (m === 'patch') {
        const c = JSON.parse(o.payload);
        if (c.appProperties) Object.assign(f.appProperties, c.appProperties);
        if (c.trashed) f.trashed = true;
        return reponse(200, vue(f));
      }
      return reponse(400, {});
    },
  };

  const contexte = {
    console,
    Logger: { log: (t) => journal.push(String(t)) },
    UrlFetchApp,
    ScriptApp: {
      getOAuthToken: () => 'jeton-oauth',
      getProjectTriggers: () => [],
      newTrigger: () => ({ timeBased: () => ({ everyDays: () => ({ atHour: () => ({ create() {} }) }) }) }),
    },
    Utilities: {
      DigestAlgorithm: { SHA_256: 'sha256' },
      base64Decode: (s) => octets(Buffer.from(s, 'base64')),
      base64Encode: (a) => tampon(a).toString('base64'),
      computeDigest: (_, a) => octets(createHash('sha256').update(tampon(a)).digest()),
      newBlob: (x) => ({
        getBytes: () => octets(Buffer.from(x, 'utf8')),
        getDataAsString: () => tampon(x).toString('utf8'),
      }),
      getUuid: () => randomUUID(),
    },
    PropertiesService: {
      getScriptProperties: () => ({
        getProperty: (k) => (props.has(k) ? props.get(k) : null),
        setProperty: (k, v) => props.set(k, String(v)),
        deleteProperty: (k) => props.delete(k),
      }),
    },
    MailApp: { sendEmail: (a, sujet, texte) => mails.push({ a, sujet, texte }) },
    Session: { getEffectiveUser: () => ({ getEmail: () => 'proprietaire@example.com' }) },
    LockService: { getScriptLock: () => ({ waitLock() {}, releaseLock() {} }) },
    ContentService: {
      MimeType: { JSON: 'json' },
      createTextOutput: (t) => ({ setMimeType: () => ({ texte: t }) }),
    },
  };
  vm.createContext(contexte);
  vm.runInContext(CODE + '\nthis.__ = { installer, doPost, surveiller, afficherCodeEcriture, afficherCodeLecture, accepterCopie, accepterDerniereCopieSuspecte, voirCopiesSuspectes, evaluerCopie, choisirASupprimer, alertesSurveillance, jetonValide, REGLES };', contexte);
  const s = contexte.__;
  s.installer();
  return { s, fichiers, props, mails, journal, suppressions, quota, options, appel: (d) => JSON.parse(s.doPost({ postData: { contents: JSON.stringify(d) } }).texte) };
}

export function demarrerServeur(script, { port = 0, limiteRequeteMo = 50, stockage, cible } = {}) {
  const sorties = new Map();
  const serveur = createServer((req, res) => {
    const morceaux = [];
    req.on('data', (c) => morceaux.push(c));
    req.on('end', () => {
      const u = new URL(req.url, 'http://x');
      if (req.method === 'POST' && u.pathname === '/exec') {
        const corps = Buffer.concat(morceaux);
        if (corps.length > limiteRequeteMo * 2 ** 20) { res.writeHead(413); res.end(); return; }
        const sortie = script.s.doPost({ postData: { contents: corps.toString('utf8') } });
        // Simule une réponse de Google perdue après que « fin » a bien été exécutée.
        if (script.options.perdrePremiereFin && !script.finPerdue && JSON.parse(corps.toString('utf8')).action === 'fin') {
          script.finPerdue = true;
          req.socket.destroy();
          return;
        }
        const id = randomUUID();
        sorties.set(id, sortie.texte);
        res.writeHead(302, { Location: `/echo?id=${id}` });
        res.end();
        return;
      }
      if (req.method === 'GET' && u.pathname === '/echo') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(sorties.get(u.searchParams.get('id')) || '{}');
        return;
      }
      const pref = '/storage/v1/object/';
      // Stockage de la NOUVELLE base (tests du secours) : enregistre le fichier et crée sa ligne,
      // comme le vrai stockage Supabase (nouvelle « version », propriétaire vide).
      if (req.method === 'POST' && cible && u.pathname.startsWith(pref)) {
        if (req.headers.authorization !== 'Bearer ' + cible.cle) { res.writeHead(403); res.end(); return; }
        const chemin = decodeURIComponent(u.pathname.slice(pref.length));
        const [bucket, ...reste] = chemin.split('/');
        const p = join(cible.dossier, chemin);
        mkdirSync(dirname(p), { recursive: true });
        writeFileSync(p, Buffer.concat(morceaux));
        execFileSync(cible.psql, [cible.base, '-qAtX', '-v', 'ON_ERROR_STOP=1', '-v', 'b=' + bucket, '-v', 'n=' + reste.join('/'),
          '-v', 't=' + (req.headers['content-type'] || '')], {
          input: "insert into storage.objects (bucket_id, name, version, metadata) values (:'b', :'n', gen_random_uuid()::text, jsonb_build_object('mimetype', :'t')) on conflict (bucket_id, name) do update set version = excluded.version, metadata = excluded.metadata, owner = null;\n",
        });
        res.writeHead(200); res.end('{}'); return;
      }
      if (req.method === 'GET' && stockage && u.pathname.startsWith(pref)) {
        if (req.headers.authorization !== 'Bearer ' + stockage.cle) { res.writeHead(403); res.end(); return; }
        const p = join(stockage.dossier, decodeURIComponent(u.pathname.slice(pref.length)));
        if (!existsSync(p)) { res.writeHead(400); res.end('{"statusCode":"404"}'); return; }
        res.writeHead(200); res.end(readFileSync(p)); return;
      }
      if (u.pathname !== '/etat') { res.writeHead(404); res.end(); }
    });
  });
  return new Promise((ok) => serveur.listen(port, '127.0.0.1', () => ok(serveur)));
}
