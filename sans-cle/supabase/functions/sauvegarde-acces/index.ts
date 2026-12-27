// Porte d'entrée de la sauvegarde de nuit. Aucun mot de passe partagé : GitHub présente une preuve d'identité
// signée (OIDC), valable quelques minutes et une seule fois. Déployée sans vérification JWT de Supabase,
// car elle vérifie elle-même la signature de GitHub.
import { type Reglages, traiter } from "./coeur.ts";

const REGLAGES: Reglages = {
  emetteur: "https://token.actions.githubusercontent.com",
  cles: "https://token.actions.githubusercontent.com/.well-known/jwks",
  destinataire: "sauvegarde-al-fourqane",
  exiges: {
    repository_id: "1403100232", // al-fourqane- (le numéro ne change pas, même si le dépôt est renommé)
    repository_owner_id: "286657504",
    repository_visibility: "private",
    ref: "refs/heads/main",
    workflow_ref: "nabouroutibakomna-gif/al-fourqane-/.github/workflows/sauvegarde-nuit.yml@refs/heads/main",
    runner_environment: "github-hosted",
  },
  evenements: ["schedule", "workflow_dispatch"],
  base: Deno.env.get("SUPABASE_DB_URL") ?? "",
  supabase: Deno.env.get("SUPABASE_URL") ?? "",
  cleService: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
};

Deno.serve((req) => traiter(req, REGLAGES));
