// Writes relay/test/sas-vectors.json. Run once: node --experimental-strip-types test/make-sas-vectors.ts
import { writeFileSync } from "node:fs";
import { b64, hex, sha256 } from "../src/room.ts";
import { code, commit, keeperInput, revealMAC, sasKey } from "./sas-ref.ts";

const fill = (n: number, v: number) => new Uint8Array(n).fill(v);
const kp = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
const keeperSignPub = new Uint8Array(await crypto.subtle.exportKey("raw", kp.publicKey));
const secret = fill(32, 7);
const inviteID = hex((await sha256(secret)).slice(0, 16));
const familyID = "0123456789abcdef0123456789abcdef";
const joinerSignPub = new Uint8Array(65).map((_, i) => (i === 0 ? 4 : i));
const joinerAgreePub = new Uint8Array(65).map((_, i) => (i === 0 ? 4 : 200 - i));
const nonceJ = fill(32, 0x11);
const request = new TextEncoder().encode('{"agreePub":"x","commit":"y","mac":"z","sealedName":"w","signPub":"v"}');
const c = await commit(joinerSignPub, joinerAgreePub, nonceJ);
const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, kp.privateKey,
  keeperInput(familyID, inviteID, 1, await sha256(request), fill(32, 0x22))));

// Find keeper nonces giving a code with a leading zero and one without, so formatting is covered both ways.
const cases = [];
for (let v = 0x22; cases.length < 2 && v < 256; v++) {
  const keeperNonce = fill(32, v);
  const sas = await code({ secret, familyID, inviteID, n: 1, commit: c, role: "contributor", scopes: ["ln-0123456789abcdef", "core"],
    keeperSignPub, joinerSignPub, joinerAgreePub, keeperNonce, nonceJ });
  const lead = sas < 100_000;
  if (cases.length === 0 || (cases.length === 1 && lead !== (cases[0].code < 100_000))) cases.push({ keeperNonce: b64(keeperNonce), code: sas });
}

const out = {
  secret: b64(secret), inviteID, familyID, n: 1, role: "contributor", scopes: ["ln-0123456789abcdef", "core"],
  keeperSignPub: b64(keeperSignPub), joinerSignPub: b64(joinerSignPub), joinerAgreePub: b64(joinerAgreePub),
  nonceJ: b64(nonceJ), request: b64(request), requestHash: b64(await sha256(request)),
  commit: b64(c), sasKey: b64(await sasKey(secret)),
  revealMAC: b64(await revealMAC(secret, inviteID, 1, nonceJ)),
  keeperNonceForSig: b64(fill(32, 0x22)), keeperSig: b64(sig),
  codes: cases,
};
writeFileSync(new URL("./sas-vectors.json", import.meta.url), JSON.stringify(out, null, 2) + "\n");
console.log(out.codes);
