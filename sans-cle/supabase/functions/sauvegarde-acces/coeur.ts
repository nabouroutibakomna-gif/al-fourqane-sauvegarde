import postgres from "postgres";

export type Reglages = {
  emetteur: string;
  cles: string;
  destinataire: string;
  exiges: Record<string, string>;
  evenements: string[];
  base: string;
  supabase: string;
  cleService: string;
};

const octets = (s: string) => new Uint8Array(new TextEncoder().encode(s));
const b64 = (u: Uint8Array) => btoa(String.fromCharCode(...u));
function deB64url(s: string): Uint8Array<ArrayBuffer> {
  if (!/^[A-Za-z0-9_-]+$/.test(s)) throw new Refus("format");
  return Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
}

export class Refus extends Error {}

/** Vérifie la preuve d'identité de GitHub : signature, dates, puis dépôt, branche et programme exacts. */
export async function verifierPreuve(jeton: string, r: Reglages, maintenant = Date.now()) {
  const parties = jeton.split(".");
  if (parties.length !== 3) throw new Refus("format");
  let entete, contenu;
  try {
    entete = JSON.parse(new TextDecoder().decode(deB64url(parties[0])));
    contenu = JSON.parse(new TextDecoder().decode(deB64url(parties[1])));
  } catch {
    throw new Refus("format");
  }
  if (entete.alg !== "RS256" || typeof entete.kid !== "string") throw new Refus("algorithme");
  const reponse = await fetch(r.cles, { signal: AbortSignal.timeout(10_000) });
  if (!reponse.ok) throw new Error("clés publiques de GitHub indisponibles");
  const cle = (await reponse.json()).keys.find((k: { kid: string; kty: string }) => k.kid === entete.kid && k.kty === "RSA");
  if (!cle) throw new Refus("clé inconnue");
  const publique = await crypto.subtle.importKey("jwk", { kty: "RSA", n: cle.n, e: cle.e },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
  const juste = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", publique, deB64url(parties[2]), octets(parties[0] + "." + parties[1]));
  if (!juste) throw new Refus("signature");

  const s = maintenant / 1000;
  if (contenu.iss !== r.emetteur) throw new Refus("émetteur");
  if (contenu.aud !== r.destinataire) throw new Refus("destinataire");
  if (!(contenu.exp > s) || !(contenu.exp < s + 3600)) throw new Refus("preuve expirée");
  if (!(contenu.iat <= s + 60) || (contenu.nbf !== undefined && !(contenu.nbf <= s + 60))) throw new Refus("preuve pas encore valable");
  for (const [champ, valeur] of Object.entries(r.exiges)) {
    if (contenu[champ] !== valeur) throw new Refus(champ);
  }
  if (!r.evenements.includes(contenu.event_name)) throw new Refus("event_name");
  if (typeof contenu.jti !== "string" || contenu.jti.length < 8) throw new Refus("jti");
  return { jti: contenu.jti as string, execution: `${contenu.run_id}/${contenu.run_attempt}` };
}

/** Empreinte SCRAM-SHA-256 au format de PostgreSQL : la base ne reçoit jamais le mot de passe lui-même. */
export async function empreinteScram(motDePasse: string, sel = crypto.getRandomValues(new Uint8Array(16))) {
  const base = await crypto.subtle.importKey("raw", octets(motDePasse), "PBKDF2", false, ["deriveBits"]);
  const sale = await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt: sel, iterations: 4096 }, base, 256);
  const hmac = async (texte: string) => {
    const k = await crypto.subtle.importKey("raw", sale, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return new Uint8Array(await crypto.subtle.sign("HMAC", k, octets(texte)));
  };
  const stockee = new Uint8Array(await crypto.subtle.digest("SHA-256", await hmac("Client Key")));
  return `SCRAM-SHA-256$4096:${b64(sel)}$${b64(stockee)}:${b64(await hmac("Server Key"))}`;
}

async function signer(objets: { b: string; n: string }[], r: Reglages) {
  const parSeau = new Map<string, string[]>();
  for (const o of objets) parSeau.set(o.b, [...(parSeau.get(o.b) ?? []), o.n]);
  const liens: Record<string, string | null> = {};
  for (const [seau, chemins] of parSeau) {
    const rep = await fetch(`${r.supabase}/storage/v1/object/sign/${encodeURIComponent(seau)}`, {
      method: "POST",
      headers: { Authorization: `Bearer ${r.cleService}`, apikey: r.cleService, "Content-Type": "application/json" },
      body: JSON.stringify({ expiresIn: 900, paths: chemins }),
    });
    if (!rep.ok) throw new Error(`liens refusés par le stockage (${rep.status})`);
    for (const l of await rep.json() as { path: string; signedURL: string | null }[]) {
      liens[JSON.stringify([seau, l.path])] = l.signedURL ? `${r.supabase}/storage/v1${l.signedURL}` : null;
    }
  }
  return objets.map((o) => liens[JSON.stringify([o.b, o.n])] ?? null);
}

const reponse = (corps: unknown, status = 200) => Response.json(corps, { status, headers: { "Cache-Control": "no-store" } });

export async function traiter(req: Request, r: Reglages): Promise<Response> {
  if (req.method !== "POST") return reponse({ erreur: "méthode" }, 405);
  if (!r.base || !r.supabase || !r.cleService) return reponse({ erreur: "configuration" }, 500);
  let sql: ReturnType<typeof postgres> | undefined;
  try {
    const preuve = await verifierPreuve((req.headers.get("authorization") ?? "").replace(/^Bearer /, ""), r);
    const texte = await req.text();
    if (texte.length > 1_000_000) throw new Refus("taille");
    const demande = JSON.parse(texte);
    sql = postgres(r.base, { prepare: false, max: 1 });
    if (demande.action === "ouvrir") {
      const motDePasse = Array.from(crypto.getRandomValues(new Uint8Array(32)), (o) => o.toString(16).padStart(2, "0")).join("");
      const [{ fin }] = await sql`select private.sauvegarde_ouvrir(${preuve.jti}, ${preuve.execution}, ${await empreinteScram(motDePasse)}) as fin`;
      return reponse({ role: "sauvegarde_nuit", motDePasse, fin });
    }
    if (demande.action === "signer") {
      const o = demande.objets;
      if (!Array.isArray(o) || o.length > 500 || o.some((x) => typeof x?.b !== "string" || typeof x?.n !== "string")) throw new Refus("objets");
      const [{ ouverte }] = await sql`select private.sauvegarde_ouverte() as ouverte`;
      if (!ouverte) throw new Refus("accès fermé");
      await sql`select private.sauvegarde_noter(${preuve.jti}, 'signer', ${preuve.execution})`;
      return reponse({ liens: await signer(o, r) });
    }
    if (demande.action === "fermer") {
      await sql`select private.sauvegarde_fermer(${preuve.jti}, ${preuve.execution})`;
      return reponse({ ferme: true });
    }
    throw new Refus("action");
  } catch (e) {
    if (e instanceof Refus || e instanceof SyntaxError) {
      console.warn("Refus :", e instanceof Refus ? e.message : "format");
      return reponse({ erreur: "accès refusé" }, 401);
    }
    if ((e as { code?: string }).code === "23505") return reponse({ erreur: "accès refusé" }, 401); // preuve déjà utilisée
    console.error("Erreur :", (e as Error).message);
    return reponse({ erreur: "erreur interne" }, 500);
  } finally {
    await sql?.end({ timeout: 5 });
  }
}
