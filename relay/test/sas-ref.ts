// Reference implementation of the remote-invite safety code (proposal 1.3 draft, change 40), used to make and
// check relay/test/sas-vectors.json. The app's version is App/Sinew/Sharing/RemoteInvite.swift; both must agree.
const enc = new TextEncoder();

export function u32(n: number): Uint8Array {
  return new Uint8Array([(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]);
}
export function lp(b: Uint8Array): Uint8Array { return cat(u32(b.length), b); }
export function cat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((a, p) => a + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}
export const utf8 = (s: string) => enc.encode(s);

async function sha(b: Uint8Array) { return new Uint8Array(await crypto.subtle.digest("SHA-256", b)); }
async function hmac(key: Uint8Array, data: Uint8Array) {
  const k = await crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, data));
}

export async function commit(joinerSignPub: Uint8Array, joinerAgreePub: Uint8Array, nonceJ: Uint8Array) {
  return sha(cat(utf8("sinew-sas-commit-v1"), lp(joinerSignPub), lp(joinerAgreePub), lp(nonceJ)));
}

export function keeperInput(familyID: string, inviteID: string, n: number, requestHash: Uint8Array, keeperNonce: Uint8Array) {
  return cat(utf8("sinew-sas-keeper-v1"), lp(utf8(familyID)), lp(utf8(inviteID)), u32(n), lp(requestHash), lp(keeperNonce));
}

export async function revealMAC(secret: Uint8Array, inviteID: string, n: number, nonceJ: Uint8Array) {
  return hmac(secret, cat(utf8("sinew-sas-reveal-v1"), lp(utf8(inviteID)), u32(n), lp(nonceJ)));
}

export async function sasKey(secret: Uint8Array) {
  const k = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info: utf8("sinew-sas-v1") }, k, 256));
}

export interface CodeInput {
  secret: Uint8Array; familyID: string; inviteID: string; n: number; commit: Uint8Array; role: string; scopes: string[];
  keeperSignPub: Uint8Array; joinerSignPub: Uint8Array; joinerAgreePub: Uint8Array; keeperNonce: Uint8Array; nonceJ: Uint8Array;
}

export async function code(i: CodeInput): Promise<number> {
  const scopes = [...i.scopes].sort();
  const mac = await hmac(await sasKey(i.secret), cat(
    lp(utf8(i.familyID)), lp(utf8(i.inviteID)), u32(i.n), lp(i.commit), lp(utf8(i.role)),
    u32(scopes.length), ...scopes.map((s) => lp(utf8(s))),
    lp(i.keeperSignPub), lp(i.joinerSignPub), lp(i.joinerAgreePub), lp(i.keeperNonce), lp(i.nonceJ),
  ));
  return (((mac[0] << 24) >>> 0) + (mac[1] << 16) + (mac[2] << 8) + mac[3]) % 1_000_000;
}
