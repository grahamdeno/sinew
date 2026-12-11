import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  FamilyRoom, MemoryBlobs, MemoryMeta, b64, unb64, hex, sha256, memberIDOf, verifySig, signingString,
  type RelayRequest,
} from "../src/room.ts";

const enc = new TextEncoder();
const dec = new TextDecoder();

interface Device { priv: CryptoKey; pub: Uint8Array; id: string }

async function device(): Promise<Device> {
  const kp = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", kp.publicKey));
  return { priv: kp.privateKey, pub, id: await memberIDOf(pub) };
}

async function sign(d: Device, data: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, d.priv, data));
}

async function signed(d: Device, value: unknown) {
  const body = enc.encode(JSON.stringify(value));
  return { body: b64(body), sig: b64(await sign(d, body)), by: d.id };
}

const FAMILY = "0123456789abcdef0123456789abcdef";
let clock = 1_700_000_000_000;

function setup(maxFamilies = 5) {
  const blobs = new MemoryBlobs();
  const meta = new MemoryMeta();
  let families = 0;
  const room = new FamilyRoom(FAMILY, blobs, meta, {
    quotaBytes: 1000, maxFamilies, countFamilies: async () => families,
    registerFamily: async () => { families++; }, now: () => clock,
  });
  return { room, blobs, meta };
}

async function call(room: FamilyRoom, who: Device | null, method: string, path: string, body: Uint8Array | object = new Uint8Array(), nonce?: string) {
  const bytes = body instanceof Uint8Array ? body : enc.encode(JSON.stringify(body));
  const full = `/v1/families/${FAMILY}${path}`;
  const url = new URL("https://relay.test" + full);
  const headers = new Map<string, string>();
  if (who) {
    const time = String(Math.floor(clock / 1000));
    const n = nonce ?? hex(crypto.getRandomValues(new Uint8Array(16)));
    const sig = await sign(who, signingString(method, full, time, n, hex(await sha256(bytes))));
    headers.set("X-Kin-Member", who.id).set("X-Kin-Time", time).set("X-Kin-Nonce", n).set("X-Kin-Signature", b64(sig));
  }
  const req: RelayRequest = {
    method, path: url.pathname, query: url.searchParams, pathAndQuery: full,
    headers: { get: (k) => headers.get(k) ?? null }, body: bytes,
  };
  const res = await room.handle(req);
  const text = dec.decode(res.body);
  return { status: res.status, text, json: () => JSON.parse(text) };
}

const member = (d: Device, role: string, scopes: string[]) => ({ memberID: d.id, signPub: b64(d.pub), agreePub: b64(d.pub), role, scopes });

async function family() {
  const env = setup();
  const keeper = await device(), relative = await device(), recovery = await device(), stranger = await device();
  const epochs = { core: 1, sideA: 1, sideB: 1, private: 1 };
  const m1 = { familyID: FAMILY, version: 1, prevHash: "", members: [member(keeper, "keeper", ["core", "sideA", "sideB", "private"])], epochs, recoveryPub: b64(recovery.pub) };
  const o1 = await signed(keeper, m1);
  assert.equal((await call(env.room, keeper, "PUT", "/manifest/1", o1)).status, 200);
  const m2 = { ...m1, version: 2, prevHash: hex(await sha256(unb64(o1.body))), members: [...m1.members, member(relative, "contributor", ["core", "sideA"])] };
  const o2 = await signed(keeper, m2);
  assert.equal((await call(env.room, keeper, "PUT", "/manifest/2", o2)).status, 200);
  return { ...env, keeper, relative, recovery, stranger, m2, o2, epochs };
}

test("creates a family once and serves the chain to anyone", async () => {
  const f = await family();
  const chain = (await call(f.room, null, "GET", "/manifest")).json();
  assert.equal(chain.length, 2);
  const again = await signed(f.keeper, { familyID: FAMILY, version: 1, prevHash: "", members: [member(f.keeper, "keeper", ["core"])], epochs: f.epochs, recoveryPub: b64(f.recovery.pub) });
  assert.equal((await call(f.room, f.keeper, "PUT", "/manifest/1", again)).status, 409);
});

test("rejects manifests that skip a version, break the chain or come from a contributor", async () => {
  const f = await family();
  const skip = await signed(f.keeper, { ...f.m2, version: 4, prevHash: hex(await sha256(unb64(f.o2.body))) });
  assert.equal((await call(f.room, f.keeper, "PUT", "/manifest/4", skip)).status, 409);
  const unchained = await signed(f.keeper, { ...f.m2, version: 3, prevHash: "00".repeat(32) });
  assert.equal((await call(f.room, f.keeper, "PUT", "/manifest/3", unchained)).status, 409);
  const byRelative = await signed(f.relative, { ...f.m2, version: 3, prevHash: hex(await sha256(unb64(f.o2.body))) });
  assert.equal((await call(f.room, f.relative, "PUT", "/manifest/3", byRelative)).status, 403);
});

test("the recovery key can replace the keeper", async () => {
  const f = await family();
  const newKeeper = await device();
  const m3 = { ...f.m2, version: 3, prevHash: hex(await sha256(unb64(f.o2.body))), members: [member(newKeeper, "keeper", ["core", "sideA", "sideB", "private"]), f.m2.members[1]] };
  assert.equal((await call(f.room, f.recovery, "PUT", "/manifest/3", await signed(f.recovery, m3))).status, 200);
  // The old keeper is out at once.
  assert.equal((await call(f.room, f.keeper, "GET", "/inbox")).status, 403);
});

test("unsigned, stale, replayed and stranger requests are refused", async () => {
  const f = await family();
  assert.equal((await call(f.room, null, "GET", "/records/core")).status, 401);
  assert.equal((await call(f.room, f.stranger, "GET", "/records/core")).status, 403);
  const nonce = "b".repeat(32);
  assert.equal((await call(f.room, f.relative, "GET", "/records/core", new Uint8Array(), nonce)).status, 200);
  assert.equal((await call(f.room, f.relative, "GET", "/records/core", new Uint8Array(), nonce)).status, 409);
  const saved = clock;
  const time = String(Math.floor(clock / 1000) - 1000);
  clock = saved;
  const full = `/v1/families/${FAMILY}/records/core`;
  const n = "c".repeat(32);
  const sig = await sign(f.relative, signingString("GET", full, time, n, hex(await sha256(new Uint8Array()))));
  const headers = new Map([["X-Kin-Member", f.relative.id], ["X-Kin-Time", time], ["X-Kin-Nonce", n], ["X-Kin-Signature", b64(sig)]]);
  const res = await f.room.handle({ method: "GET", path: full, query: new URLSearchParams(), pathAndQuery: full, headers: { get: (k) => headers.get(k) ?? null }, body: new Uint8Array() });
  assert.equal(res.status, 401);
});

test("records: keeper only, revs must rise, readers need the scope", async () => {
  const f = await family();
  const env = (rev: number, scope = "sideA") => ({ familyID: FAMILY, scope, epoch: 1, recordID: "r1", rev, ct: b64(new Uint8Array([1, 2])) });
  assert.equal((await call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=2", await signed(f.keeper, env(2)))).status, 200);
  assert.equal((await call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=1", await signed(f.keeper, env(1)))).status, 409);
  assert.equal((await call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=3", await signed(f.keeper, env(4)))).status, 400);
  assert.equal((await call(f.room, f.relative, "PUT", "/records/sideA/r1?rev=5", await signed(f.relative, env(5)))).status, 403);
  assert.equal((await call(f.room, f.relative, "GET", "/records/sideA")).json().length, 1);
  assert.equal((await call(f.room, f.relative, "GET", "/records/sideB")).status, 403);
  assert.equal((await call(f.room, f.relative, "GET", "/records/private")).status, 403);
});

test("grants are signed by the keeper and served only to their member", async () => {
  const f = await family();
  const grant = { familyID: FAMILY, scope: "sideA", epoch: 1, memberID: f.relative.id, sealed: { enc: "AA==", ct: "AA==" } };
  assert.equal((await call(f.room, f.keeper, "PUT", `/grants/sideA/1/${f.relative.id}`, await signed(f.keeper, grant))).status, 200);
  assert.equal((await call(f.room, f.keeper, "PUT", `/grants/sideB/1/${f.relative.id}`, await signed(f.keeper, grant))).status, 400);
  assert.equal((await call(f.room, f.relative, "GET", "/grants")).json().length, 1);
  assert.equal((await call(f.room, f.keeper, "GET", "/grants")).json().length, 0);
});

test("blobs are content-addressed, write-once and within quota", async () => {
  const f = await family();
  const data = new Uint8Array([9, 9, 9]);
  const id = hex(await sha256(data));
  assert.equal((await call(f.room, f.relative, "PUT", `/blobs/${id}`, data)).status, 200);
  assert.equal((await call(f.room, f.relative, "PUT", `/blobs/${"0".repeat(64)}`, data)).status, 400);
  const big = new Uint8Array(2000);
  assert.equal((await call(f.room, f.keeper, "PUT", `/blobs/${hex(await sha256(big))}`, big)).status, 413);
});

test("inbox: contributors write, only the keeper reads and deletes", async () => {
  const f = await family();
  const id = "d".repeat(32);
  assert.equal((await call(f.room, f.relative, "PUT", `/inbox/${id}`, { enc: "AA==", ct: "AA==" })).status, 200);
  assert.equal((await call(f.room, f.relative, "GET", "/inbox")).status, 403);
  assert.equal((await call(f.room, f.keeper, "GET", "/inbox")).json().length, 1);
  assert.equal((await call(f.room, f.keeper, "DELETE", `/inbox/${id}`)).status, 200);
});

test("joins: unsigned, limited to five, closed after use", async () => {
  const f = await family();
  const invite = "e".repeat(32);
  const join = { signPub: "AA==", agreePub: "AA==", sealedName: "AA==", mac: "AA==" };
  for (let i = 0; i < 5; i++) assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, join)).status, 200);
  assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, join)).status, 429);
  assert.equal((await call(f.room, f.keeper, "GET", `/joins/${invite}`)).json().length, 5);
  assert.equal((await call(f.room, f.keeper, "DELETE", `/joins/${invite}`)).status, 200);
  assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, join)).status, 410);
});

test("family creation is limited", async () => {
  const env = setup(0);
  const keeper = await device();
  const m1 = { familyID: FAMILY, version: 1, prevHash: "", members: [member(keeper, "keeper", ["core"])], epochs: {}, recoveryPub: b64(keeper.pub) };
  assert.equal((await call(env.room, keeper, "PUT", "/manifest/1", await signed(keeper, m1))).status, 403);
});

test("shared vectors from the iOS code verify here", async () => {
  const v = JSON.parse(readFileSync(new URL("./vectors.json", import.meta.url), "utf8"));
  const pub = unb64(v.keeperSignPub);
  assert.equal(await memberIDOf(pub), v.keeperMemberID);
  assert.ok(await verifySig(pub, unb64(v.manifest.sig), unb64(v.manifest.body)));
  assert.ok(await verifySig(pub, unb64(v.record.sig), unb64(v.record.body)));
  const r = v.request;
  assert.ok(await verifySig(pub, unb64(r.sig), signingString(r.method, r.pathAndQuery, r.time, r.nonce, hex(await sha256(unb64(r.body))))));
  const manifest = JSON.parse(dec.decode(unb64(v.manifest.body)));
  assert.equal(manifest.familyID, v.familyID);
  assert.equal(manifest.members[0].memberID, v.keeperMemberID);
  // And the relay accepts the iOS-made manifest as a new family.
  const blobs = new MemoryBlobs();
  const room = new FamilyRoom(v.familyID, blobs, new MemoryMeta(), { quotaBytes: 1, maxFamilies: 1, countFamilies: async () => 0, registerFamily: async () => {} });
  const res = await room.handle({
    method: "PUT", path: `/v1/families/${v.familyID}/manifest/1`, query: new URLSearchParams(), pathAndQuery: "",
    headers: { get: () => null }, body: enc.encode(JSON.stringify(v.manifest)),
  });
  assert.equal(res.status, 401, "Still needs a signed request");
});
