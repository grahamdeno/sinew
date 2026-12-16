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

function setup(maxFamilies = 5, allowedKeepers: string[] = []) {
  const blobs = new MemoryBlobs();
  const meta = new MemoryMeta();
  const state = { families: 0 };
  const room = new FamilyRoom(FAMILY, blobs, meta, {
    quotaBytes: 1000, maxFamilies, allowedKeepers, countFamilies: async () => state.families,
    registerFamily: async () => { state.families++; }, unregisterFamily: async () => { state.families--; }, now: () => clock,
  });
  return { room, blobs, meta, state };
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
  const m1 = { familyID: FAMILY, version: 1, prevHash: "", members: [member(keeper, "keeper", ["core", "sideA", "sideB", "private"])], epochs, recoveryPub: b64(recovery.pub), retired: [] as string[] };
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
  const again = await signed(f.keeper, { familyID: FAMILY, version: 1, prevHash: "", members: [member(f.keeper, "keeper", ["core"])], epochs: f.epochs, recoveryPub: b64(f.recovery.pub), retired: [] });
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
  const m3 = { ...f.m2, version: 3, prevHash: hex(await sha256(unb64(f.o2.body))), members: [member(newKeeper, "keeper", ["core", "sideA", "sideB", "private"]), f.m2.members[1]], epochs: { core: 2, sideA: 2, sideB: 2, private: 2 } };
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
  const m1 = { familyID: FAMILY, version: 1, prevHash: "", members: [member(keeper, "keeper", ["core"])], epochs: { core: 1, sideA: 1, sideB: 1, private: 1 }, recoveryPub: b64(keeper.pub), retired: [] };
  assert.equal((await call(env.room, keeper, "PUT", "/manifest/1", await signed(keeper, m1))).status, 403);
  // With an allow list, only the listed keeper may start a family, whatever the count (CR-24).
  const other = await device();
  const listed = setup(0, [hex(await sha256(keeper.pub))]);
  const m1o = { ...m1, members: [member(other, "keeper", ["core"])] };
  assert.equal((await call(listed.room, other, "PUT", "/manifest/1", await signed(other, m1o))).status, 403);
  assert.equal(listed.meta.map.size, 0, "nothing written before the allow list (SR-10)");
  assert.equal((await call(listed.room, keeper, "PUT", "/manifest/1", await signed(keeper, m1))).status, 200);
});

test("shared vectors from the iOS code verify here", async () => {
  const v = JSON.parse(readFileSync(new URL("./vectors.json", import.meta.url), "utf8"));
  const pub = unb64(v.keeperSignPub);
  assert.equal(await memberIDOf(pub), v.keeperMemberID);
  assert.ok(await verifySig(pub, unb64(v.manifest.sig), unb64(v.manifest.body)));
  assert.ok(await verifySig(pub, unb64(v.record.sig), unb64(v.record.body)));
  // Protocol 1.2, item 7: line-scoped envelope and grant from iOS.
  assert.match(v.lineScope, /^ln-[0-9a-f]{16}$/);
  assert.ok(await verifySig(pub, unb64(v.lineRecord.sig), unb64(v.lineRecord.body)));
  assert.equal(JSON.parse(dec.decode(unb64(v.lineRecord.body))).scope, v.lineScope);
  assert.ok(await verifySig(pub, unb64(v.lineGrant.sig), unb64(v.lineGrant.body)));
  assert.equal(JSON.parse(dec.decode(unb64(v.lineGrant.body))).scope, v.lineScope);
  assert.deepEqual(JSON.parse(dec.decode(unb64(v.manifest.body))).retired, []);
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

// ---- Protocol 1.2: family lines (docs/sharing-protocol.md, "Version 1.2") ----

const LINE = "ln-0123456789abcdef";

/** Signs and stores the next manifest built from the current one; returns the status. */
async function step(f: Awaited<ReturnType<typeof family>>, change: (m: any) => any, by?: Device) {
  const chain = (await call(f.room, null, "GET", "/manifest")).json();
  const last = chain[chain.length - 1];
  const cur = JSON.parse(dec.decode(unb64(last.body)));
  const next = change({ ...cur, version: cur.version + 1, prevHash: hex(await sha256(unb64(last.body))), epochs: { ...cur.epochs }, retired: [...cur.retired], members: cur.members.map((m: any) => ({ ...m, scopes: [...m.scopes] })) });
  const signer = by ?? f.keeper;
  return (await call(f.room, signer, "PUT", `/manifest/${next.version}`, await signed(signer, next))).status;
}

const record = (scope: string, epoch: number, rev = 1, recordID = "r1") => ({ familyID: FAMILY, scope, epoch, recordID, rev, ct: b64(new Uint8Array([1])) });

test("1.2: a new line can be added and shared; bad names and the 13th line are refused", async () => {
  const f = await family();
  assert.equal(await step(f, (m) => { m.epochs[LINE] = 1; m.members[1].scopes.push(LINE); return m; }), 200);
  assert.equal((await call(f.room, f.keeper, "PUT", `/records/${LINE}/r1?rev=1`, await signed(f.keeper, record(LINE, 1)))).status, 200);
  assert.equal((await call(f.room, f.relative, "GET", `/records/${LINE}`)).json().length, 1);
  assert.equal(await step(f, (m) => { m.epochs["ln-0123456789ABCDEF"] = 1; return m; }), 400, "uppercase");
  assert.equal(await step(f, (m) => { m.epochs["ln-0123"] = 1; return m; }), 400, "short");
  assert.equal(await step(f, (m) => { m.members[1].scopes.push("ln-ffffffffffffffff"); return m; }), 400, "member holds an unknown line");
  // sideA, sideB and LINE are live: nine more fit, the tenth is the 13th line.
  const more = Array.from({ length: 10 }, (_, i) => `ln-${String(i).padStart(16, "a")}`);
  assert.equal(await step(f, (m) => { for (const l of more) m.epochs[l] = 1; return m; }), 400, "13 lines");
  assert.equal(await step(f, (m) => { for (const l of more.slice(0, 9)) m.epochs[l] = 1; return m; }), 200, "12 lines");
});

test("1.2: records and heads must use the manifest's epoch", async () => {
  const f = await family();
  assert.equal((await call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=1", await signed(f.keeper, record("sideA", 2)))).status, 409);
  assert.equal((await call(f.room, f.keeper, "PUT", `/records/${LINE}/r1?rev=1`, await signed(f.keeper, record(LINE, 1)))).status, 400, "unknown line");
  const head = (epoch: number, seq: number) => ({ familyID: FAMILY, scope: "sideA", epoch, seq, records: {} });
  assert.equal((await call(f.room, f.keeper, "PUT", "/heads/sideA?seq=1", await signed(f.keeper, head(2, 1)))).status, 409);
  assert.equal((await call(f.room, f.keeper, "PUT", "/heads/sideA?seq=1", await signed(f.keeper, head(1, 1)))).status, 200);
  assert.equal((await call(f.room, f.keeper, "PUT", "/heads/sideA?seq=1", await signed(f.keeper, head(1, 1)))).status, 409, "seq must rise");
  const grant = (epoch: number) => ({ familyID: FAMILY, scope: "sideA", epoch, memberID: f.relative.id, sealed: { enc: "AA==", ct: "AA==" } });
  assert.equal((await call(f.room, f.keeper, "PUT", `/grants/sideA/2/${f.relative.id}`, await signed(f.keeper, grant(2)))).status, 409);
});

test("1.2: taking a line from a member needs a new key; the old grant goes", async () => {
  const f = await family();
  const grant = { familyID: FAMILY, scope: "sideA", epoch: 1, memberID: f.relative.id, sealed: { enc: "AA==", ct: "AA==" } };
  assert.equal((await call(f.room, f.keeper, "PUT", `/grants/sideA/1/${f.relative.id}`, await signed(f.keeper, grant))).status, 200);
  assert.equal(await step(f, (m) => { m.members[1].scopes = ["core"]; return m; }), 400, "no epoch rise");
  assert.equal(await step(f, (m) => { m.members = [m.members[0]]; return m; }), 400, "removing a member needs new keys");
  assert.equal(await step(f, (m) => { m.members[1].scopes = ["core"]; m.epochs.sideA = 2; return m; }), 200);
  assert.equal((await call(f.room, f.relative, "GET", "/grants")).json().length, 0);
  assert.equal((await call(f.room, f.relative, "GET", "/records/sideA")).status, 403);
  assert.equal(await step(f, (m) => { m.epochs.sideA = 1; return m; }), 400, "epoch can't go down");
  assert.equal(await step(f, (m) => { delete m.epochs.sideB; return m; }), 400, "scope can't be removed");
});

test("1.2: a retired line is emptied and never comes back", async () => {
  const f = await family();
  assert.equal(await step(f, (m) => { m.epochs[LINE] = 1; m.members[1].scopes.push(LINE); return m; }), 200);
  assert.equal((await call(f.room, f.keeper, "PUT", `/records/${LINE}/r1?rev=1`, await signed(f.keeper, record(LINE, 1)))).status, 200);
  assert.equal(await step(f, (m) => { m.retired.push(LINE); return m; }), 400, "a member still holds it");
  assert.equal(await step(f, (m) => { m.retired.push(LINE); m.members[1].scopes = m.members[1].scopes.filter((s: string) => s !== LINE); return m; }), 200);
  assert.equal(f.meta.map.has(`rec/${LINE}/r1`), false);
  assert.equal((await call(f.room, f.keeper, "PUT", `/records/${LINE}/r2?rev=1`, await signed(f.keeper, record(LINE, 1, 1, "r2")))).status, 400);
  assert.equal(await step(f, (m) => { m.retired = []; return m; }), 400, "comes back");
  assert.equal(await step(f, (m) => { m.retired.push("core"); return m; }), 400, "core can't retire");
  assert.equal(await step(f, (m) => { m.members[1].scopes.push(LINE); return m; }), 400, "member holds a retired line");
});

test("1.2: only the keeper holds private and every member holds core; roles are checked", async () => {
  const f = await family();
  assert.equal(await step(f, (m) => { m.members[1].role = "recovery"; return m; }), 400, "SR-10");
  assert.equal(await step(f, (m) => { m.members[1].scopes.push("private"); return m; }), 400);
  assert.equal(await step(f, (m) => { m.members[1].scopes = ["sideA"]; m.epochs.core = 2; return m; }), 400);
});

test("a new family starts with exactly the four starting scopes at epoch 1", async () => {
  const env = setup();
  const keeper = await device();
  const base = { familyID: FAMILY, version: 1, prevHash: "", members: [member(keeper, "keeper", ["core"])], recoveryPub: b64(keeper.pub), retired: [] as string[] };
  const bad = [
    { ...base, epochs: { core: 1, sideA: 1, sideB: 1 } },
    { ...base, epochs: { core: 2, sideA: 1, sideB: 1, private: 1 } },
    { ...base, epochs: { core: 1, sideA: 1, sideB: 1, private: 1, [LINE]: 1 } },
    { ...base, epochs: { core: 1, sideA: 1, sideB: 1, private: 1 }, retired: ["sideB"] },
    { ...base, epochs: { core: 1, sideA: 1, sideB: 1, private: 1 }, retired: undefined },
  ];
  for (const m of bad) assert.equal((await call(env.room, keeper, "PUT", "/manifest/1", await signed(keeper, m))).status, 400);
});

test("recovery: replaces only the keeper and moves every key on", async () => {
  const f = await family();
  const newKeeper = await device();
  const swap = (m: any) => { m.members[0] = member(newKeeper, "keeper", ["core", "sideA", "sideB", "private"]); return m; };
  assert.equal(await step(f, swap, f.recovery), 400, "keys must move on");
  assert.equal(await step(f, (m) => { swap(m); for (const s of Object.keys(m.epochs)) m.epochs[s]++; m.members[1].role = "viewer"; return m; }, f.recovery), 403, "others unchanged");
  assert.equal(await step(f, (m) => { swap(m); for (const s of Object.keys(m.epochs)) m.epochs[s]++; m.recoveryPub = b64(newKeeper.pub); return m; }, f.recovery), 403, "can't replace itself");
  assert.equal(await step(f, (m) => { swap(m); for (const s of Object.keys(m.epochs)) m.epochs[s]++; return m; }, f.recovery), 200);
});

test("batch: all or nothing, keeper only, at most 200", async () => {
  const f = await family();
  const item = async (id: string, rev: number, epoch = 1) => ({ recordID: id, rev, object: await signed(f.keeper, record("sideA", epoch, rev, id)) });
  assert.equal((await call(f.room, f.keeper, "POST", "/records/sideA/batch", [await item("a", 1), await item("b", 1, 9)])).status, 409);
  assert.equal((await call(f.room, f.keeper, "GET", "/records/sideA")).json().length, 0, "nothing stored from a failed batch");
  assert.equal((await call(f.room, f.keeper, "POST", "/records/sideA/batch", [await item("a", 1), await item("b", 1)])).status, 200);
  assert.deepEqual((await call(f.room, f.keeper, "GET", "/records/sideA/revs")).json(), { a: 1, b: 1 });
  assert.equal((await call(f.room, f.relative, "GET", "/records/sideA/revs")).status, 403);
  assert.equal((await call(f.room, f.recovery, "GET", "/records/sideA/revs")).status, 403, "recovery only replaces the keeper (SR-09)");
  assert.equal((await call(f.room, f.relative, "POST", "/records/sideA/batch", [])).status, 403);
  const many = Array.from({ length: 201 }, () => ({}));
  assert.equal((await call(f.room, f.keeper, "POST", "/records/sideA/batch", many)).status, 400);
});

test("blob delete frees storage; family delete removes everything", async () => {
  const f = await family();
  const data = new Uint8Array(600);
  const id = hex(await sha256(data));
  assert.equal((await call(f.room, f.relative, "PUT", `/blobs/${id}`, data)).status, 200);
  const data2 = new Uint8Array(600).fill(1);
  const id2 = hex(await sha256(data2));
  assert.equal((await call(f.room, f.relative, "PUT", `/blobs/${id2}`, data2)).status, 413);
  assert.equal((await call(f.room, f.relative, "DELETE", `/blobs/${id}`)).status, 403);
  assert.equal((await call(f.room, f.keeper, "DELETE", `/blobs/${id}`)).status, 200);
  assert.equal((await call(f.room, f.relative, "PUT", `/blobs/${id2}`, data2)).status, 200);
  assert.equal((await call(f.room, f.relative, "DELETE", "/family")).status, 403);
  assert.equal((await call(f.room, f.recovery, "DELETE", "/family")).status, 403, "SR-09");
  assert.equal(f.state.families, 1);
  assert.equal((await call(f.room, f.keeper, "DELETE", "/family")).status, 200);
  assert.equal(f.state.families, 0);
  assert.equal(f.blobs.map.size, 0);
  assert.equal((await call(f.room, null, "GET", "/manifest")).status, 404);
});

test("requests for one family run one at a time", async () => {
  const f = await family();
  // Two writes of the same record at the same rev, sent together: exactly one wins.
  const a = call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=1", await signed(f.keeper, record("sideA", 1)));
  const b = call(f.room, f.keeper, "PUT", "/records/sideA/r1?rev=1", await signed(f.keeper, record("sideA", 1)));
  const statuses = (await Promise.all([a, b])).map((r) => r.status).sort();
  assert.deepEqual(statuses, [200, 409]);
});

test("housekeeping drops old nonces and rate counters", async () => {
  const f = await family();
  await call(f.room, f.relative, "GET", "/records/core");
  clock += 2 * 3_600_000;
  await call(f.room, f.relative, "GET", "/records/core");
  const nonces = [...f.meta.map.keys()].filter((k) => k.startsWith("nonce/"));
  const rates = [...f.meta.map.keys()].filter((k) => k.startsWith("rate/"));
  assert.equal(nonces.length, 1);
  assert.equal(rates.length, 1);
});

test("at most ten open invitations", async () => {
  const f = await family();
  const join = { signPub: "AA==", agreePub: "AA==", sealedName: "AA==", mac: "AA==" };
  for (let i = 0; i < 10; i++) assert.equal((await call(f.room, null, "POST", `/joins/${String(i).padStart(32, "f")}`, join)).status, 200);
  assert.equal((await call(f.room, null, "POST", `/joins/${"a".repeat(32)}`, join)).status, 429);
});

test("the Durable Object keeps one room, so its queue covers every request (SR-07)", async () => {
  const { FamilyObject } = await import("../src/worker.ts");
  const store = new Map<string, unknown>();
  const state = { storage: {
    get: async (k: string) => store.get(k), put: async (k: string, v: unknown) => { store.set(k, v); },
    delete: async (k: string) => { store.delete(k); }, list: async ({ prefix }: { prefix: string }) => new Map([...store].filter(([k]) => k.startsWith(prefix))),
  } };
  const env = { BLOBS: { list: async () => ({ objects: [] }) }, FAMILY: null, MAX_FAMILIES: "1", QUOTA_BYTES: "1000" };
  const obj: any = new FamilyObject(state, env);
  await obj.fetch(new Request(`https://relay.test/v1/families/${FAMILY}/manifest`));
  const first = obj.room;
  await obj.fetch(new Request(`https://relay.test/v1/families/${FAMILY}/manifest`));
  assert.ok(first);
  assert.equal(obj.room, first);
});

// Remote invites (proposal 1.3 draft, change 40).
import * as sas from "./sas-ref.ts";

test("remote invite: the safety-code vectors match the reference here", async () => {
  const v = JSON.parse(readFileSync(new URL("./sas-vectors.json", import.meta.url), "utf8"));
  const secret = unb64(v.secret);
  assert.equal(hex((await sha256(secret)).slice(0, 16)), v.inviteID);
  const c = await sas.commit(unb64(v.joinerSignPub), unb64(v.joinerAgreePub), unb64(v.nonceJ));
  assert.equal(b64(c), v.commit);
  assert.equal(b64(await sas.sasKey(secret)), v.sasKey);
  assert.equal(b64(await sas.revealMAC(secret, v.inviteID, v.n, unb64(v.nonceJ))), v.revealMAC);
  assert.equal(b64(await sha256(unb64(v.request))), v.requestHash);
  assert.ok(await verifySig(unb64(v.keeperSignPub), unb64(v.keeperSig),
    sas.keeperInput(v.familyID, v.inviteID, v.n, unb64(v.requestHash), unb64(v.keeperNonceForSig))));
  // Signed over different request bytes: refused.
  assert.ok(!(await verifySig(unb64(v.keeperSignPub), unb64(v.keeperSig),
    sas.keeperInput(v.familyID, v.inviteID, v.n, await sha256(enc.encode("{}")), unb64(v.keeperNonceForSig)))));
  assert.ok(v.codes.some((x: any) => x.code < 100_000), "one code has a leading zero");
  for (const x of v.codes) {
    assert.equal(await sas.code({ secret, familyID: v.familyID, inviteID: v.inviteID, n: v.n, commit: c, role: v.role, scopes: v.scopes,
      keeperSignPub: unb64(v.keeperSignPub), joinerSignPub: unb64(v.joinerSignPub), joinerAgreePub: unb64(v.joinerAgreePub),
      keeperNonce: unb64(x.keeperNonce), nonceJ: unb64(v.nonceJ) }), x.code);
  }
});

test("remote invite: numbered requests, keeper nonce once, reveal once, three requests, nothing after cancel", async () => {
  const f = await family();
  const invite = "d".repeat(32);
  const remote = { signPub: "AA==", agreePub: "AA==", sealedName: "AA==", mac: "AA==", commit: "AA==" };
  const posted = await call(f.room, null, "POST", `/joins/${invite}`, remote);
  assert.equal(posted.json().n, 1);
  // The exact bytes come back, with their numbers.
  const raw = (await call(f.room, f.keeper, "GET", `/joins/${invite}?raw=1`)).json();
  assert.deepEqual(raw, [{ n: 1, body: JSON.stringify(remote) }]);
  // Only the keeper reads requests and reveals, and writes keeper nonces.
  assert.equal((await call(f.room, f.relative, "GET", `/joins/${invite}?raw=1`)).status, 403);
  const kn = { keeperNonce: "AQ==", keeperSignPub: b64(f.keeper.pub), sig: "AA==" };
  assert.equal((await call(f.room, f.relative, "PUT", `/joins/${invite}/1/keeper`, kn)).status, 403);
  // A reveal before the keeper answers is refused.
  const reveal = { nonceJ: "AQ==", mac: "AA==" };
  assert.equal((await call(f.room, null, "PUT", `/joins/${invite}/1/reveal`, reveal)).status, 409);
  assert.equal((await call(f.room, null, "GET", `/joins/${invite}/1/keeper`)).status, 404);
  // A keeper nonce naming another key is refused.
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${invite}/1/keeper`, { ...kn, keeperSignPub: b64(f.relative.pub) })).status, 403);
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${invite}/1/keeper`, kn)).status, 200);
  // The same value again is fine (a lost reply); a different one is refused.
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${invite}/1/keeper`, kn)).status, 200);
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${invite}/1/keeper`, { ...kn, keeperNonce: "Ag==" })).status, 409);
  assert.deepEqual((await call(f.room, null, "GET", `/joins/${invite}/1/keeper`)).json(), kn);
  assert.equal((await call(f.room, null, "PUT", `/joins/${invite}/1/reveal`, reveal)).status, 200);
  assert.equal((await call(f.room, null, "PUT", `/joins/${invite}/1/reveal`, { ...reveal, nonceJ: "Ag==" })).status, 409);
  assert.deepEqual((await call(f.room, f.keeper, "GET", `/joins/${invite}/1/reveal`)).json(), reveal);
  // No keeper nonce for an in-person request (no commitment) or a request that doesn't exist.
  const inPerson = "c".repeat(32);
  await call(f.room, null, "POST", `/joins/${inPerson}`, { signPub: "AA==", agreePub: "AA==", sealedName: "AA==", mac: "AA==" });
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${inPerson}/1/keeper`, kn)).status, 400);
  assert.equal((await call(f.room, f.keeper, "PUT", `/joins/${invite}/4/keeper`, kn)).status, 404);
  // Three requests on a remote invite, then no more.
  assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, remote)).json().n, 2);
  assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, remote)).json().n, 3);
  assert.equal((await call(f.room, null, "POST", `/joins/${invite}`, remote)).status, 429);
  // After the keeper cancels, nothing is served or accepted.
  assert.equal((await call(f.room, f.keeper, "DELETE", `/joins/${invite}`)).status, 200);
  assert.equal((await call(f.room, null, "GET", `/joins/${invite}/1/keeper`)).status, 410);
  assert.equal((await call(f.room, null, "PUT", `/joins/${invite}/2/reveal`, reveal)).status, 410);
  assert.equal([...f.meta.map.keys()].filter((k) => k.includes(`/${invite}/`) && !k.includes("invite/")).length, 0);
});

test("remote invite: the app's test copy of the safety-code vectors matches the file", () => {
  const file = JSON.parse(readFileSync(new URL("./sas-vectors.json", import.meta.url), "utf8"));
  const swift = readFileSync(new URL("../../App/SinewTests/RemoteInviteTests.swift", import.meta.url), "utf8");
  const copy = /static let sasVectors = #"""\n([\s\S]*?)\n"""#/.exec(swift);
  assert.ok(copy, "RemoteInviteTests.swift holds a copy");
  assert.deepEqual(JSON.parse(copy![1]), file);
});
