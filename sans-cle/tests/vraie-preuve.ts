// Sur les machines de GitHub : une VRAIE preuve d'identité est acceptée si tout concorde, et refusée par les réglages réels
// (ce dépôt-ci est public et n'est pas celui de l'application).
import { verifierPreuve } from "../supabase/functions/sauvegarde-acces/coeur.ts";
const e = (n: string) => Deno.env.get(n)!;
const jeton = async (aud: string) => (await (await fetch(e("ACTIONS_ID_TOKEN_REQUEST_URL") + "&audience=" + aud,
  { headers: { Authorization: "Bearer " + e("ACTIONS_ID_TOKEN_REQUEST_TOKEN") } })).json()).value;
const base = { emetteur: "https://token.actions.githubusercontent.com", cles: "https://token.actions.githubusercontent.com/.well-known/jwks",
  destinataire: "sauvegarde-al-fourqane", evenements: [e("GITHUB_EVENT_NAME")], base: "", supabase: "", cleService: "" };
const ici = { repository_id: e("GITHUB_REPOSITORY_ID"), repository_owner_id: "286657504", repository_visibility: "public", ref: e("GITHUB_REF"),
  workflow_ref: e("GITHUB_WORKFLOW_REF"), runner_environment: "github-hosted" };
const p = await verifierPreuve(await jeton("sauvegarde-al-fourqane"), { ...base, exiges: ici });
if (!p.execution.startsWith(e("GITHUB_RUN_ID"))) throw new Error("exécution");
console.log("  ✔ vraie preuve de GitHub acceptée (signature, dépôt, branche, programme)");
for (const [nom, r, aud] of [["autre dépôt", { ...base, exiges: { ...ici, repository_id: "1403100232" } }, "sauvegarde-al-fourqane"],
  ["dépôt public", { ...base, exiges: { ...ici, repository_visibility: "private" } }, "sauvegarde-al-fourqane"],
  ["autre destinataire", { ...base, exiges: ici }, "autre"]] as const) {
  let refuse = false; try { await verifierPreuve(await jeton(aud), r); } catch { refuse = true; }
  if (!refuse) throw new Error("accepté : " + nom);
}
console.log("  ✔ vraie preuve refusée : autre dépôt, dépôt public, autre destinataire");
