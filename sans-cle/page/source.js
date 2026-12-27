import { scrypt } from "@noble/hashes/scrypt.js";
import { x25519 } from "@noble/curves/ed25519.js";
import { bech32 } from "@scure/base";
import { Decrypter, Encrypter } from "age-encryption";
export const normaliser = (p) => p.normalize("NFKD").replace(/\p{M}/gu, "").replace(/\u2019/g, "'").toLowerCase().split(/\s+/u).filter(Boolean).join(" ");
export function calculer(phrase) {
  const graine = scrypt(new TextEncoder().encode(normaliser(phrase)), new TextEncoder().encode("al-fourqane/sauvegarde/v1"), { N: 2 ** 17, r: 8, p: 1, dkLen: 32 });
  return { code: bech32.encodeFromBytes("age", x25519.getPublicKey(graine)), ouverture: bech32.encodeFromBytes("age-secret-key-", graine).toUpperCase() };
}
export async function essayer({ code, ouverture }) {
  const f = new Encrypter(); f.addRecipient(code);
  const ferme = await f.encrypt("al-fourqane");
  const o = new Decrypter(); o.addIdentity(ouverture);
  return (await o.decrypt(ferme, "text")) === "al-fourqane";
}
