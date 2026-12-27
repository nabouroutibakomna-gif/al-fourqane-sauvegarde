// La vraie porte d'entrée (coeur.ts), avec les adresses des faux services.
import { traiter } from "../supabase/functions/sauvegarde-acces/coeur.ts";
const H = Deno.env.get("FAUX")!;
Deno.serve({ port: 58091, hostname: "127.0.0.1" }, (req) => traiter(req, {
  emetteur: H, cles: H + "/jwks", destinataire: "sauvegarde-al-fourqane",
  exiges: { repository_id: "1403100232", repository_owner_id: "286657504", repository_visibility: "private", ref: "refs/heads/main",
    workflow_ref: "nabouroutibakomna-gif/al-fourqane-/.github/workflows/sauvegarde-nuit.yml@refs/heads/main", runner_environment: "github-hosted" },
  evenements: ["schedule", "workflow_dispatch"], base: Deno.env.get("BASE")!, supabase: H, cleService: "cle-service" }));
