// The Sinew relay's rules for one family, independent of Cloudflare so they can be tested with plain Node.
// It stores sealed objects, checks signatures, roles and order, and never holds a key that opens content.
// Protocol: docs/sharing-protocol.md (version 1.1).

export interface Blobs {
  get(key: string): Promise<Uint8Array | null>;
  put(key: string, value: Uint8Array): Promise<void>;
  delete(key: string): Promise<void>;
  list(prefix: string): Promise<string[]>;
}

export interface Meta {
  get<T>(key: string): Promise<T | undefined>;
  put<T>(key: string, value: T): Promise<void>;
  delete(key: string): Promise<void>;
}

export interface Settings {
  quotaBytes: number;
  maxFamilies: number;
  countFamilies: () => Promise<number>;
  registerFamily: (familyID: string) => Promise<void>;
  now?: () => number;
}

type Role = "keeper" | "contributor" | "viewer";
const SCOPES = ["core", "sideA", "sideB", "private"];

interface SignedObject { body: string; sig: string; by: string }
interface ManifestMember { memberID: string; signPub: string; agreePub: string; role: Role; scopes: string[] }
interface Manifest {
  familyID: string; version: number; prevHash: string; members: ManifestMember[];
  epochs: Record<string, number>; recoveryPub: string;
}

export class HttpError extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

const enc = new TextEncoder();
const dec = new TextDecoder();

export function b64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export function unb64(s: string): Uint8Array {
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function hex(bytes: Uint8Array): string {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function sha256(bytes: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
}

export async function memberIDOf(signPub: Uint8Array): Promise<string> {
  return hex((await sha256(signPub)).slice(0, 16));
}

export async function verifySig(signPub: Uint8Array, sig: Uint8Array, data: Uint8Array): Promise<boolean> {
  try {
    const key = await crypto.subtle.importKey("raw", signPub, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    return await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, sig, data);
  } catch {
    return false;
  }
}

export function signingString(method: string, pathAndQuery: string, time: string, nonce: string, bodyHashHex: string): Uint8Array {
  return enc.encode(`kin-req-v1\n${method}\n${pathAndQuery}\n${time}\n${nonce}\n${bodyHashHex}`);
}

const ID = /^[0-9a-f]{32}$/;
const HASH = /^[0-9a-f]{64}$/;
const RECORD_ID = /^[A-Za-z0-9-]{1,80}$/;

export interface RelayRequest {
  method: string;
  path: string; // e.g. /v1/families/{id}/records/core/abc
  query: URLSearchParams;
  pathAndQuery: string;
  headers: { get(name: string): string | null };
  body: Uint8Array;
}

export interface RelayResponse { status: number; body: Uint8Array; contentType: string }

function json(value: unknown, status = 200): RelayResponse {
  return { status, body: enc.encode(JSON.stringify(value)), contentType: "application/json" };
}
function bytes(value: Uint8Array): RelayResponse {
  return { status: 200, body: value, contentType: "application/octet-stream" };
}
const ok = (): RelayResponse => json({ ok: true });

export class FamilyRoom {
  private familyID: string;
  private blobs: Blobs;
  private meta: Meta;
  private settings: Settings;
  constructor(familyID: string, blobs: Blobs, meta: Meta, settings: Settings) {
    this.familyID = familyID; this.blobs = blobs; this.meta = meta; this.settings = settings;
  }

  private now(): number { return this.settings.now ? this.settings.now() : Date.now(); }

  private key(...parts: (string | number)[]): string { return [this.familyID, ...parts].join("/"); }

  private async chain(): Promise<SignedObject[]> {
    const count = (await this.meta.get<number>("manifestVersion")) ?? 0;
    const out: SignedObject[] = [];
    for (let v = 1; v <= count; v++) {
      const raw = await this.blobs.get(this.key("manifest", v));
      if (!raw) throw new HttpError(500, "Manifest missing");
      out.push(JSON.parse(dec.decode(raw)));
    }
    return out;
  }

  private async current(): Promise<{ manifest: Manifest; object: SignedObject } | null> {
    const v = (await this.meta.get<number>("manifestVersion")) ?? 0;
    if (v === 0) return null;
    const raw = await this.blobs.get(this.key("manifest", v));
    if (!raw) throw new HttpError(500, "Manifest missing");
    const object: SignedObject = JSON.parse(dec.decode(raw));
    return { manifest: JSON.parse(dec.decode(unb64(object.body))), object };
  }

  /** Checks the request signature and returns who made it. */
  private async authenticate(req: RelayRequest, manifest: Manifest, override?: ManifestMember): Promise<{ id: string; role: Role | "recovery"; scopes: string[] }> {
    const id = req.headers.get("X-Kin-Member") ?? "";
    const time = req.headers.get("X-Kin-Time") ?? "";
    const nonce = req.headers.get("X-Kin-Nonce") ?? "";
    const sig = req.headers.get("X-Kin-Signature") ?? "";
    if (!ID.test(id) || !/^[0-9a-f]{32}$/.test(nonce) || !/^\d{1,12}$/.test(time) || !sig) throw new HttpError(401, "Unsigned request");
    if (Math.abs(this.now() / 1000 - Number(time)) > 300) throw new HttpError(401, "Request time is too far off");
    let signPub: string;
    let role: Role | "recovery";
    let scopes: string[] = [];
    const member = override && override.memberID === id ? override : manifest.members.find((m) => m.memberID === id);
    if (member) {
      signPub = member.signPub; role = member.role; scopes = member.scopes;
    } else if (manifest.recoveryPub && (await memberIDOf(unb64(manifest.recoveryPub))) === id) {
      signPub = manifest.recoveryPub; role = "recovery";
    } else {
      throw new HttpError(403, "Not a member of this family");
    }
    const bodyHash = hex(await sha256(req.body));
    if (!(await verifySig(unb64(signPub), unb64(sig), signingString(req.method, req.pathAndQuery, time, nonce, bodyHash)))) {
      throw new HttpError(401, "Bad signature");
    }
    const nonceKey = `nonce/${nonce}`;
    if (await this.meta.get(nonceKey)) throw new HttpError(409, "Request already used");
    await this.meta.put(nonceKey, Number(time));
    await this.rateLimit(id);
    return { id, role, scopes };
  }

  private async rateLimit(id: string): Promise<void> {
    const hour = Math.floor(this.now() / 3_600_000);
    const k = `rate/${id}/${hour}`;
    const n = ((await this.meta.get<number>(k)) ?? 0) + 1;
    if (n > 600) throw new HttpError(429, "Too many requests. Try again in a while.");
    await this.meta.put(k, n);
  }

  private async verifyObject(object: SignedObject, signer: ManifestMember | undefined): Promise<any> {
    if (!signer || signer.memberID !== object.by) throw new HttpError(403, "Signed by someone else");
    const body = unb64(object.body);
    if (!(await verifySig(unb64(signer.signPub), unb64(object.sig), body))) throw new HttpError(400, "Bad object signature");
    return JSON.parse(dec.decode(body));
  }

  private parseObject(req: RelayRequest): SignedObject {
    try {
      const o = JSON.parse(dec.decode(req.body));
      if (typeof o.body !== "string" || typeof o.sig !== "string" || typeof o.by !== "string") throw new Error();
      return o;
    } catch {
      throw new HttpError(400, "Malformed object");
    }
  }

  async handle(req: RelayRequest): Promise<RelayResponse> {
    try {
      return await this.route(req);
    } catch (e) {
      if (e instanceof HttpError) return json({ message: e.message }, e.status);
      return json({ message: "Something went wrong on the family server." }, 500);
    }
  }

  private async route(req: RelayRequest): Promise<RelayResponse> {
    const parts = req.path.split("/").filter(Boolean); // v1 families {id} ...
    if (parts[0] !== "v1" || parts[1] !== "families" || parts[2] !== this.familyID) throw new HttpError(404, "Not found");
    const [section, a, b, c] = parts.slice(3);
    const m = req.method;

    if (section === "manifest" && m === "GET" && !a) return json(await this.chain());
    if (section === "manifest" && m === "PUT" && a) return this.putManifest(req, Number(a));
    if (section === "joins" && m === "POST" && a) return this.postJoin(req, a);

    const cur = await this.current();
    if (!cur) throw new HttpError(404, "No such family");
    const who = await this.authenticate(req, cur.manifest);
    const manifest = cur.manifest;
    const isKeeper = who.role === "keeper";
    const canRead = (scope: string) => isKeeper || (who.scopes.includes(scope) && scope !== "private");
    const keeperOf = (id: string) => manifest.members.find((x) => x.memberID === id && x.role === "keeper");

    switch (section) {
      case "grants": {
        if (m === "GET" && !a) {
          if (who.role === "recovery") throw new HttpError(403, "Not allowed");
          const keys = await this.blobs.list(this.key("grants", who.id) + "/");
          const out = [];
          for (const k of keys) { const v = await this.blobs.get(k); if (v) out.push(JSON.parse(dec.decode(v))); }
          return json(out);
        }
        if (m === "PUT" && a && b && c) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper can share keys");
          if (!SCOPES.includes(a) || !/^\d+$/.test(b) || !ID.test(c)) throw new HttpError(400, "Bad grant path");
          const object = this.parseObject(req);
          const grant = await this.verifyObject(object, keeperOf(object.by));
          if (grant.familyID !== this.familyID || grant.scope !== a || grant.epoch !== Number(b) || grant.memberID !== c) {
            throw new HttpError(400, "Grant doesn't match its path");
          }
          await this.blobs.put(this.key("grants", c, a, b), req.body);
          return ok();
        }
        break;
      }
      case "records": {
        if (!a || !SCOPES.includes(a)) throw new HttpError(400, "Bad scope");
        if (m === "GET" && !b) {
          if (!canRead(a)) throw new HttpError(403, "Not shared with you");
          const keys = await this.blobs.list(this.key("records", a) + "/");
          const out = [];
          for (const k of keys) { const v = await this.blobs.get(k); if (v) out.push(JSON.parse(dec.decode(v))); }
          return json(out);
        }
        if (m === "PUT" && b) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper publishes records");
          if (!RECORD_ID.test(b)) throw new HttpError(400, "Bad record ID");
          const object = this.parseObject(req);
          const env = await this.verifyObject(object, keeperOf(object.by));
          const rev = Number(req.query.get("rev"));
          if (env.familyID !== this.familyID || env.scope !== a || env.recordID !== b || env.rev !== rev || !Number.isInteger(rev)) {
            throw new HttpError(400, "Record doesn't match its path");
          }
          if (env.epoch !== (manifest.epochs[a] ?? 1)) throw new HttpError(409, "Record uses an old key");
          const revKey = `rev/${a}/${b}`;
          const prior = (await this.meta.get<number>(revKey)) ?? 0;
          if (rev <= prior) throw new HttpError(409, "A newer version is already stored");
          await this.meta.put(revKey, rev);
          await this.blobs.put(this.key("records", a, b), req.body);
          return ok();
        }
        break;
      }
      case "heads": {
        if (!a || !SCOPES.includes(a)) throw new HttpError(400, "Bad scope");
        if (m === "GET") {
          if (!canRead(a)) throw new HttpError(403, "Not shared with you");
          const v = await this.blobs.get(this.key("heads", a));
          return bytes(v ?? new Uint8Array());
        }
        if (m === "PUT") {
          if (!isKeeper) throw new HttpError(403, "Only the keeper publishes heads");
          const object = this.parseObject(req);
          const head = await this.verifyObject(object, keeperOf(object.by));
          const seq = Number(req.query.get("seq"));
          if (head.familyID !== this.familyID || head.scope !== a || head.seq !== seq) throw new HttpError(400, "Head doesn't match");
          const prior = (await this.meta.get<number>(`seq/${a}`)) ?? 0;
          if (seq <= prior) throw new HttpError(409, "A newer head is already stored");
          await this.meta.put(`seq/${a}`, seq);
          await this.blobs.put(this.key("heads", a), req.body);
          return ok();
        }
        break;
      }
      case "blobs": {
        if (!a || !HASH.test(a)) throw new HttpError(400, "Bad blob ID");
        if (m === "GET") {
          if (who.role === "recovery") throw new HttpError(403, "Not allowed");
          const v = await this.blobs.get(this.key("blobs", a));
          if (!v) throw new HttpError(404, "No such file");
          return bytes(v);
        }
        if (m === "PUT") {
          if (who.role !== "keeper" && who.role !== "contributor") throw new HttpError(403, "Not allowed to upload");
          if (hex(await sha256(req.body)) !== a) throw new HttpError(400, "File doesn't match its name");
          if (await this.blobs.get(this.key("blobs", a))) return ok(); // write-once
          const used = (await this.meta.get<number>("bytesUsed")) ?? 0;
          if (used + req.body.length > this.settings.quotaBytes) throw new HttpError(413, "This family has used all its storage.");
          await this.meta.put("bytesUsed", used + req.body.length);
          await this.blobs.put(this.key("blobs", a), req.body);
          return ok();
        }
        break;
      }
      case "inbox": {
        if (m === "GET" && !a) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper reads suggestions");
          const keys = await this.blobs.list(this.key("inbox") + "/");
          const out = [];
          for (const k of keys) {
            const v = await this.blobs.get(k);
            if (v) out.push({ id: k.split("/").pop(), sealed: JSON.parse(dec.decode(v)) });
          }
          return json(out);
        }
        if (!a || !ID.test(a)) throw new HttpError(400, "Bad suggestion ID");
        if (m === "PUT") {
          if (who.role !== "contributor" && who.role !== "keeper") throw new HttpError(403, "Viewers can't suggest changes");
          if (req.body.length > 256 * 1024) throw new HttpError(413, "Suggestion too large");
          if (await this.blobs.get(this.key("inbox", a))) throw new HttpError(409, "Already sent");
          await this.blobs.put(this.key("inbox", a), req.body);
          return ok();
        }
        if (m === "DELETE") {
          if (!isKeeper) throw new HttpError(403, "Only the keeper removes suggestions");
          await this.blobs.delete(this.key("inbox", a));
          return ok();
        }
        break;
      }
      case "joins": {
        if (!a || !ID.test(a)) throw new HttpError(400, "Bad invite");
        if (!isKeeper) throw new HttpError(403, "Only the keeper sees join requests");
        if (m === "GET") {
          const keys = await this.blobs.list(this.key("joins", a) + "/");
          const out = [];
          for (const k of keys) { const v = await this.blobs.get(k); if (v) out.push(JSON.parse(dec.decode(v))); }
          return json(out);
        }
        if (m === "DELETE") {
          for (const k of await this.blobs.list(this.key("joins", a) + "/")) await this.blobs.delete(k);
          await this.meta.put(`invite/${a}/closed`, true);
          return ok();
        }
        break;
      }
    }
    throw new HttpError(404, "Not found");
  }

  private async putManifest(req: RelayRequest, version: number): Promise<RelayResponse> {
    if (!Number.isInteger(version) || version < 1) throw new HttpError(400, "Bad version");
    const object = this.parseObject(req);
    const body = unb64(object.body);
    let next: Manifest;
    try { next = JSON.parse(dec.decode(body)); } catch { throw new HttpError(400, "Malformed manifest"); }
    if (next.familyID !== this.familyID || next.version !== version) throw new HttpError(400, "Manifest doesn't match its path");
    if (!Array.isArray(next.members) || next.members.filter((x) => x.role === "keeper").length !== 1) {
      throw new HttpError(400, "A family needs exactly one keeper in this build");
    }
    for (const mem of next.members) {
      if (!ID.test(mem.memberID) || mem.memberID !== (await memberIDOf(unb64(mem.signPub)))) throw new HttpError(400, "Bad member entry");
      if (mem.role !== "keeper" && mem.scopes.includes("private")) throw new HttpError(400, "Only the keeper holds the private scope");
    }
    const cur = await this.current();
    if (version === 1) {
      if (cur) throw new HttpError(409, "This family already exists");
      if (next.prevHash !== "") throw new HttpError(400, "First manifest has no previous");
      const founder = next.members.find((x) => x.memberID === object.by && x.role === "keeper");
      await this.authenticate(req, next, founder);
      await this.verifyObject(object, founder);
      if ((await this.settings.countFamilies()) >= this.settings.maxFamilies) {
        throw new HttpError(403, "New families are limited during testing.");
      }
      await this.settings.registerFamily(this.familyID);
    } else {
      if (!cur) throw new HttpError(404, "No such family");
      const curVersion = cur.manifest.version;
      if (version !== curVersion + 1) throw new HttpError(409, "Out of order");
      if (next.prevHash !== hex(await sha256(unb64(cur.object.body)))) throw new HttpError(409, "Doesn't follow the current manifest");
      const who = await this.authenticate(req, cur.manifest);
      if (who.id !== object.by) throw new HttpError(403, "Signed by someone else");
      if (who.role === "keeper") {
        await this.verifyObject(object, cur.manifest.members.find((x) => x.memberID === who.id));
      } else if (who.role === "recovery") {
        const recovery = { memberID: who.id, signPub: cur.manifest.recoveryPub, agreePub: "", role: "keeper" as Role, scopes: [] };
        await this.verifyObject(object, recovery);
        if (next.recoveryPub !== cur.manifest.recoveryPub) throw new HttpError(403, "The recovery key can't replace itself");
      } else {
        throw new HttpError(403, "Only the keeper changes membership");
      }
    }
    await this.blobs.put(this.key("manifest", version), req.body);
    await this.meta.put("manifestVersion", version);
    // Grants for members who left are removed at once; they could only open old epochs anyway.
    const remaining = new Set(next.members.map((x) => x.memberID));
    if (cur) {
      for (const old of cur.manifest.members) {
        if (!remaining.has(old.memberID)) {
          for (const k of await this.blobs.list(this.key("grants", old.memberID) + "/")) await this.blobs.delete(k);
        }
      }
    }
    return ok();
  }

  private async postJoin(req: RelayRequest, inviteID: string): Promise<RelayResponse> {
    if (!ID.test(inviteID)) throw new HttpError(400, "Bad invite");
    if (!(await this.current())) throw new HttpError(404, "No such family");
    if (await this.meta.get(`invite/${inviteID}/closed`)) throw new HttpError(410, "This invite was already used");
    if (req.body.length > 4096) throw new HttpError(413, "Too large");
    try {
      const j = JSON.parse(dec.decode(req.body));
      for (const f of ["signPub", "agreePub", "sealedName", "mac"]) if (typeof j[f] !== "string") throw new Error();
    } catch { throw new HttpError(400, "Malformed join request"); }
    const countKey = `invite/${inviteID}/count`;
    const n = ((await this.meta.get<number>(countKey)) ?? 0) + 1;
    if (n > 5) throw new HttpError(429, "Too many join requests for this invite");
    const first = (await this.meta.get<number>(`invite/${inviteID}/first`)) ?? this.now();
    if (this.now() - first > 24 * 3_600_000) throw new HttpError(410, "This invite has expired");
    await this.meta.put(`invite/${inviteID}/first`, first);
    await this.meta.put(countKey, n);
    await this.blobs.put(this.key("joins", inviteID, n), req.body);
    return ok();
  }
}

/** In-memory stores for tests. */
export class MemoryBlobs implements Blobs {
  map = new Map<string, Uint8Array>();
  async get(k: string) { return this.map.get(k) ?? null; }
  async put(k: string, v: Uint8Array) { this.map.set(k, v); }
  async delete(k: string) { this.map.delete(k); }
  async list(prefix: string) { return [...this.map.keys()].filter((k) => k.startsWith(prefix)).sort(); }
}

export class MemoryMeta implements Meta {
  map = new Map<string, unknown>();
  async get<T>(k: string) { return this.map.get(k) as T | undefined; }
  async put<T>(k: string, v: T) { this.map.set(k, v); }
  async delete(k: string) { this.map.delete(k); }
}
