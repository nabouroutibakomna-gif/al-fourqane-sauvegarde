// La vraie porte d'entrée installée doit refuser ce dépôt public, même avec une vraie preuve de GitHub.
const e = (n: string) => Deno.env.get(n)!;
const jeton = (await (await fetch(e("ACTIONS_ID_TOKEN_REQUEST_URL") + "&audience=sauvegarde-al-fourqane",
  { headers: { Authorization: "Bearer " + e("ACTIONS_ID_TOKEN_REQUEST_TOKEN") } })).json()).value;
for (const [nom, j] of [["sans preuve", ""], ["fausse preuve", "a.b.c"], ["vraie preuve d'un autre dépôt", jeton]]) {
  const r = await fetch("https://jqxutboljomrrgmgwhke.supabase.co/functions/v1/sauvegarde-acces",
    { method: "POST", headers: { Authorization: "Bearer " + j }, body: '{"action":"ouvrir"}' });
  const t = await r.text();
  if (r.status !== 401 || t !== '{"erreur":"accès refusé"}') throw new Error(`${nom} : réponse ${r.status}`);
  console.log("  ✔ refusé :", nom);
}
