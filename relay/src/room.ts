// The Sinew relay's rules for one family, independent of Cloudflare so they can be tested with plain Node.
// It stores sealed objects, checks signatures, roles and order, and never holds a key that opens content.
// Protocol: docs/sharing-protocol.md (version 1.2: family lines).

export interface Blobs {
  get(key: string): Promise<Uint8Array | null>;
  put(key: string, value: Uint8Array): Promise<void>;
  delete(key: string): Promise<void>;
  list(prefix: string): Promise<string[]>;
}

/** Small values kept in the family's own object storage (records, heads, grants, manifests, counters). */
export interface Meta {
  get<T>(key: string): Promise<T | undefined>;
  put<T>(key: string, value: T): Promise<void>;
  delete(key: string): Promise<void>;
  /** Every key starting with the prefix, sorted. */
  list(prefix: string): Promise<string[]>;
}

export interface Settings {
  quotaBytes: number;
  maxFamilies: number;
  /** SHA-256 hex of keeper signing keys allowed to create a family. Empty: any, up to maxFamilies (CR-24). */
  allowedKeepers?: string[];
  countFamilies: () => Promise<number>;
  registerFamily: (familyID: string) => Promise<void>;
  unregisterFamily?: (familyID: string) => Promise<void>;
  now?: () => number;
}

type Role = "keeper" | "contributor" | "viewer";
/** Protocol 1.2, item 1. */
const SCOPE = /^(core|private|sideA|sideB|ln-[0-9a-f]{16})$/;
const STARTING_SCOPES = ["core", "private", "sideA", "sideB"];
const MAX_LIVE_LINES = 12;
const MAX_EPOCHS = 64;
const isLine = (s: string) => s !== "core" && s !== "private";

interface SignedObject { body: string; sig: string; by: string }
interface ManifestMember { memberID: string; signPub: string; agreePub: string; role: Role; scopes: string[] }
interface Manifest {
  familyID: string; version: number; prevHash: string; members: ManifestMember[];
  epochs: Record<string, number>; recoveryPub: string; retired: string[];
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
  /** Every request for this family runs one at a time, including across awaits on storage (CR-23). */
  private queue: Promise<unknown> = Promise.resolve();
  constructor(familyID: string, blobs: Blobs, meta: Meta, settings: Settings) {
    this.familyID = familyID; this.blobs = blobs; this.meta = meta; this.settings = settings;
  }

  private now(): number { return this.settings.now ? this.settings.now() : Date.now(); }

  private key(...parts: (string | number)[]): string { return [this.familyID, ...parts].join("/"); }

  private async getJSON<T>(k: string): Promise<T | undefined> {
    const v = await this.meta.get<string>(k);
    return v === undefined ? undefined : JSON.parse(v);
  }

  private async listJSON(prefix: string): Promise<{ key: string; value: any }[]> {
    const out = [];
    for (const k of await this.meta.list(prefix)) {
      const v = await this.meta.get<string>(k);
      if (v !== undefined) out.push({ key: k, value: JSON.parse(v) });
    }
    return out;
  }

  private async chain(): Promise<SignedObject[]> {
    const count = (await this.meta.get<number>("manifestVersion")) ?? 0;
    const out: SignedObject[] = [];
    for (let v = 1; v <= count; v++) {
      const o = await this.getJSON<SignedObject>(`manifest/${String(v).padStart(8, "0")}`);
      if (!o) throw new HttpError(500, "Manifest missing");
      out.push(o);
    }
    return out;
  }

  private async current(): Promise<{ manifest: Manifest; object: SignedObject } | null> {
    const v = (await this.meta.get<number>("manifestVersion")) ?? 0;
    if (v === 0) return null;
    const object = await this.getJSON<SignedObject>(`manifest/${String(v).padStart(8, "0")}`);
    if (!object) throw new HttpError(500, "Manifest missing");
    return { manifest: JSON.parse(dec.decode(unb64(object.body))), object };
  }

  /** A scope that exists and isn't retired (protocol 1.2, item 1). */
  private live(manifest: Manifest, scope: string): boolean {
    return SCOPE.test(scope) && manifest.epochs[scope] !== undefined && !(manifest.retired ?? []).includes(scope);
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
    await this.rateLimit(id, role);
    await this.housekeeping();
    return { id, role, scopes };
  }

  /** The keeper re-seals everything after a removal, so the keeper's limit fits a full family (CR-25). */
  private async rateLimit(id: string, role: Role | "recovery"): Promise<void> {
    const hour = Math.floor(this.now() / 3_600_000);
    const k = `rate/${hour}/${id}`;
    const n = ((await this.meta.get<number>(k)) ?? 0) + 1;
    const limit = role === "keeper" || role === "recovery" ? 20_000 : 600;
    if (n > limit) throw new HttpError(429, "Too many requests. Try again in a while.");
    await this.meta.put(k, n);
  }

  /** Drops request nonces older than 10 minutes and counters from earlier hours, at most every 10 minutes (CR-35). */
  private async housekeeping(): Promise<void> {
    const last = (await this.meta.get<number>("housekeptAt")) ?? 0;
    if (this.now() - last < 600_000) return;
    await this.meta.put("housekeptAt", this.now());
    const cutoff = this.now() / 1000 - 600;
    for (const k of await this.meta.list("nonce/")) {
      const t = await this.meta.get<number>(k);
      if (t === undefined || t < cutoff) await this.meta.delete(k);
    }
    const hour = Math.floor(this.now() / 3_600_000);
    for (const k of await this.meta.list("rate/")) {
      if (Number(k.split("/")[1]) < hour) await this.meta.delete(k);
    }
  }

  private async verifyObject(object: SignedObject, signer: ManifestMember | undefined): Promise<any> {
    if (!signer || signer.memberID !== object.by) throw new HttpError(403, "Signed by someone else");
    const body = unb64(object.body);
    if (!(await verifySig(unb64(signer.signPub), unb64(object.sig), body))) throw new HttpError(400, "Bad object signature");
    return JSON.parse(dec.decode(body));
  }

  private parse(raw: unknown): SignedObject {
    const o = raw as any;
    if (!o || typeof o.body !== "string" || typeof o.sig !== "string" || typeof o.by !== "string") throw new HttpError(400, "Malformed object");
    return o;
  }

  private parseObject(req: RelayRequest): SignedObject {
    try { return this.parse(JSON.parse(dec.decode(req.body))); } catch (e) {
      if (e instanceof HttpError) throw e;
      throw new HttpError(400, "Malformed object");
    }
  }

  async handle(req: RelayRequest): Promise<RelayResponse> {
    const run = this.queue.then(() => this.route(req));
    this.queue = run.catch(() => undefined);
    try {
      return await run;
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

    if (section === "manifest" && m === "GET" && !a) {
      if (!(await this.current())) throw new HttpError(404, "No such family");
      return json(await this.chain());
    }
    if (section === "manifest" && m === "PUT" && a) return this.putManifest(req, Number(a));
    if (section === "joins" && m === "POST" && a && !b) return this.postJoin(req, a);
    // Remote invites (proposal 1.3 draft, change 40): the relative is not a member yet, so these two are unsigned.
    if (section === "joins" && a && b && c === "keeper" && m === "GET") return this.getKeeperNonce(a, b);
    if (section === "joins" && a && b && c === "reveal" && m === "PUT") return this.putReveal(req, a, b);

    const cur = await this.current();
    if (!cur) throw new HttpError(404, "No such family");
    const who = await this.authenticate(req, cur.manifest);
    const manifest = cur.manifest;
    const isKeeper = who.role === "keeper";
    const canRead = (scope: string) =>
      this.live(manifest, scope) && (isKeeper || (who.scopes.includes(scope) && scope !== "private"));
    const keeperOf = (id: string) => manifest.members.find((x) => x.memberID === id && x.role === "keeper");

    switch (section) {
      case "family": {
        // Keeper-signed removal of the whole family from the server (CR-26).
        if (m === "DELETE" && !a) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper can delete the family");
          for (const k of await this.blobs.list(this.key("blobs") + "/")) await this.blobs.delete(k);
          for (const k of await this.meta.list("")) await this.meta.delete(k);
          await this.settings.unregisterFamily?.(this.familyID);
          return ok();
        }
        break;
      }
      case "grants": {
        if (m === "GET" && !a) {
          if (who.role === "recovery") throw new HttpError(403, "Not allowed");
          const out = (await this.listJSON(`grant/${who.id}/`))
            .filter((g) => this.live(manifest, g.key.split("/")[2]) && who.scopes.includes(g.key.split("/")[2]))
            .map((g) => g.value);
          return json(out);
        }
        if (m === "PUT" && a && b && c) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper can share keys");
          if (!this.live(manifest, a) || !/^\d+$/.test(b) || !ID.test(c)) throw new HttpError(400, "Bad grant path");
          if (Number(b) !== manifest.epochs[a]) throw new HttpError(409, "Grant uses an old key");
          const object = this.parseObject(req);
          const grant = await this.verifyObject(object, keeperOf(object.by));
          if (grant.familyID !== this.familyID || grant.scope !== a || grant.epoch !== Number(b) || grant.memberID !== c) {
            throw new HttpError(400, "Grant doesn't match its path");
          }
          await this.meta.put(`grant/${c}/${a}/${String(b).padStart(8, "0")}`, JSON.stringify(object));
          return ok();
        }
        break;
      }
      case "records": {
        if (!a || !SCOPE.test(a)) throw new HttpError(400, "Bad scope");
        if (m === "GET" && !b) {
          if (!canRead(a)) throw new HttpError(403, "Not shared with you");
          return json((await this.listJSON(`rec/${a}/`)).map((r) => r.value));
        }
        if (m === "GET" && b === "revs") {
          // Routing fields only (record ID and rev), so a keeper's phone can catch up after a lost reply (CR-15).
          if (!isKeeper) throw new HttpError(403, "Only the keeper");
          const out: Record<string, number> = {};
          for (const k of await this.meta.list(`rev/${a}/`)) out[k.split("/")[2]] = (await this.meta.get<number>(k)) ?? 0;
          return json(out);
        }
        if (m === "POST" && b === "batch") {
          // Several records in one request (CR-25): [{ recordID, rev, object }], at most 200.
          if (!isKeeper) throw new HttpError(403, "Only the keeper publishes records");
          if (!this.live(manifest, a)) throw new HttpError(400, "Bad scope");
          let items: any[];
          try { items = JSON.parse(dec.decode(req.body)); } catch { throw new HttpError(400, "Malformed batch"); }
          if (!Array.isArray(items) || items.length > 200) throw new HttpError(400, "Malformed batch");
          // Check everything first, then store, so a batch is all or nothing.
          const checked: { id: string; rev: number; raw: string }[] = [];
          for (const it of items) {
            const object = this.parse(it?.object);
            checked.push(await this.checkRecord(manifest, a, String(it?.recordID ?? ""), Number(it?.rev), object, keeperOf(object.by)));
          }
          for (const x of checked) await this.storeRecord(a, x.id, x.rev, x.raw);
          return ok();
        }
        if (m === "PUT" && b) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper publishes records");
          if (!this.live(manifest, a)) throw new HttpError(400, "Bad scope");
          const object = this.parseObject(req);
          const x = await this.checkRecord(manifest, a, b, Number(req.query.get("rev")), object, keeperOf(object.by));
          await this.storeRecord(a, x.id, x.rev, x.raw);
          return ok();
        }
        break;
      }
      case "heads": {
        if (!a || !SCOPE.test(a)) throw new HttpError(400, "Bad scope");
        if (m === "GET") {
          if (!canRead(a)) throw new HttpError(403, "Not shared with you");
          const v = await this.getJSON<SignedObject>(`head/${a}`);
          return v ? json(v) : bytes(new Uint8Array());
        }
        if (m === "PUT") {
          if (!isKeeper) throw new HttpError(403, "Only the keeper publishes heads");
          if (!this.live(manifest, a)) throw new HttpError(400, "Bad scope");
          const object = this.parseObject(req);
          const head = await this.verifyObject(object, keeperOf(object.by));
          const seq = Number(req.query.get("seq"));
          if (head.familyID !== this.familyID || head.scope !== a || head.seq !== seq || !Number.isInteger(seq)) {
            throw new HttpError(400, "Head doesn't match");
          }
          if (head.epoch !== manifest.epochs[a]) throw new HttpError(409, "Head uses an old key");
          const prior = (await this.meta.get<number>(`seq/${a}`)) ?? 0;
          if (seq <= prior) throw new HttpError(409, "A newer head is already stored");
          // Store first, counter second, so a failed store never blocks the next write (CR-15).
          await this.meta.put(`head/${a}`, JSON.stringify(object));
          await this.meta.put(`seq/${a}`, seq);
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
          if (await this.meta.get(`blobsize/${a}`)) return ok(); // write-once
          await this.charge(req.body.length);
          await this.blobs.put(this.key("blobs", a), req.body);
          await this.meta.put(`blobsize/${a}`, req.body.length);
          return ok();
        }
        if (m === "DELETE") {
          // The keeper removes files no record uses any more, which frees the family's storage (CR-26).
          if (!isKeeper) throw new HttpError(403, "Only the keeper removes files");
          const size = (await this.meta.get<number>(`blobsize/${a}`)) ?? 0;
          await this.blobs.delete(this.key("blobs", a));
          await this.meta.delete(`blobsize/${a}`);
          await this.meta.put("bytesUsed", Math.max(((await this.meta.get<number>("bytesUsed")) ?? 0) - size, 0));
          return ok();
        }
        break;
      }
      case "inbox": {
        if (m === "GET" && !a) {
          if (!isKeeper) throw new HttpError(403, "Only the keeper reads suggestions");
          return json((await this.listJSON("inbox/")).map((x) => ({ id: x.key.split("/")[1], sealed: x.value })));
        }
        if (!a || !ID.test(a)) throw new HttpError(400, "Bad suggestion ID");
        if (m === "PUT") {
          if (who.role !== "contributor" && who.role !== "keeper") throw new HttpError(403, "Viewers can't suggest changes");
          if (req.body.length > 256 * 1024) throw new HttpError(413, "Suggestion too large");
          if (await this.meta.get(`inbox/${a}`)) throw new HttpError(409, "Already sent");
          let sealed: unknown;
          try { sealed = JSON.parse(dec.decode(req.body)); } catch { throw new HttpError(400, "Malformed suggestion"); }
          await this.charge(req.body.length);
          await this.meta.put(`inbox/${a}`, JSON.stringify(sealed));
          await this.meta.put(`inboxsize/${a}`, req.body.length);
          return ok();
        }
        if (m === "DELETE") {
          if (!isKeeper) throw new HttpError(403, "Only the keeper removes suggestions");
          await this.meta.delete(`inbox/${a}`);
          await this.refund((await this.meta.get<number>(`inboxsize/${a}`)) ?? 0);
          await this.meta.delete(`inboxsize/${a}`);
          return ok();
        }
        break;
      }
      case "joins": {
        if (!a || !ID.test(a)) throw new HttpError(400, "Bad invite");
        if (!isKeeper) throw new HttpError(403, "Only the keeper sees join requests");
        if (b) {
          const n = this.requestNumber(b);
          if (c === "keeper" && m === "PUT") return this.putKeeperNonce(req, a, n, manifest.members.find((x) => x.memberID === who.id));
          if (c === "reveal" && m === "GET") {
            const v = await this.meta.get<string>(`joinreveal/${a}/${String(n).padStart(2, "0")}`);
            if (v === undefined) throw new HttpError(404, "No reveal yet");
            return { status: 200, body: enc.encode(v), contentType: "application/json" };
          }
          break;
        }
        // The exact bytes each phone sent, with their numbers, so both phones hash the same request (proposal 1.3).
        if (m === "GET" && req.query.get("raw") === "1") {
          const out = [];
          for (const k of await this.meta.list(`join/${a}/`)) {
            const v = await this.meta.get<string>(k);
            if (v !== undefined) out.push({ n: Number(k.split("/")[2]), body: v });
          }
          return json(out);
        }
        if (m === "GET") return json((await this.listJSON(`join/${a}/`)).map((x) => x.value));
        if (m === "DELETE") {
          for (const p of [`join/${a}/`, `joinkeeper/${a}/`, `joinreveal/${a}/`]) {
            for (const k of await this.meta.list(p)) await this.meta.delete(k);
          }
          await this.meta.put(`invite/${a}/closed`, true);
          return ok();
        }
        break;
      }
    }
    throw new HttpError(404, "Not found");
  }

  private async charge(n: number): Promise<void> {
    const used = (await this.meta.get<number>("bytesUsed")) ?? 0;
    if (used + n > this.settings.quotaBytes) throw new HttpError(413, "This family has used all its storage.");
    await this.meta.put("bytesUsed", used + n);
  }

  private async refund(n: number): Promise<void> {
    await this.meta.put("bytesUsed", Math.max(((await this.meta.get<number>("bytesUsed")) ?? 0) - n, 0));
  }

  private async checkRecord(manifest: Manifest, scope: string, recordID: string, rev: number, object: SignedObject,
                            signer: ManifestMember | undefined): Promise<{ id: string; rev: number; raw: string }> {
    if (!RECORD_ID.test(recordID)) throw new HttpError(400, "Bad record ID");
    if (object.body.length + object.sig.length > 1_400_000) throw new HttpError(413, "This item is too large to share.");
    const env = await this.verifyObject(object, signer);
    if (env.familyID !== this.familyID || env.scope !== scope || env.recordID !== recordID || env.rev !== rev || !Number.isInteger(rev)) {
      throw new HttpError(400, "Record doesn't match its path");
    }
    if (env.epoch !== manifest.epochs[scope]) throw new HttpError(409, "Record uses an old key");
    const prior = (await this.meta.get<number>(`rev/${scope}/${recordID}`)) ?? 0;
    if (rev <= prior) throw new HttpError(409, "A newer version is already stored");
    return { id: recordID, rev, raw: JSON.stringify(object) };
  }

  /** Store first, counter second (CR-15). */
  private async storeRecord(scope: string, recordID: string, rev: number, raw: string): Promise<void> {
    await this.meta.put(`rec/${scope}/${recordID}`, raw);
    await this.meta.put(`rev/${scope}/${recordID}`, rev);
  }

  /** Protocol 1.2 rules for a manifest on its own: scope names, limits, who may hold what. */
  private checkShape(next: Manifest): void {
    if (!next.epochs || typeof next.epochs !== "object" || !Array.isArray(next.retired)) throw new HttpError(400, "Malformed manifest");
    const scopes = Object.keys(next.epochs);
    if (scopes.length > MAX_EPOCHS) throw new HttpError(400, "Too many scopes");
    for (const s of scopes) {
      if (!SCOPE.test(s) || !Number.isInteger(next.epochs[s]) || next.epochs[s] < 1) throw new HttpError(400, "Bad scope in manifest");
    }
    for (const s of STARTING_SCOPES) if (next.epochs[s] === undefined) throw new HttpError(400, "Missing a starting scope");
    for (const s of next.retired) {
      if (!SCOPE.test(s) || !isLine(s) || next.epochs[s] === undefined) throw new HttpError(400, "Bad retired line");
    }
    const live = scopes.filter((s) => isLine(s) && !next.retired.includes(s));
    if (live.length > MAX_LIVE_LINES) throw new HttpError(400, "A family can have up to 12 lines");
    for (const mem of next.members) {
      if (!Array.isArray(mem.scopes) || !["keeper", "contributor", "viewer"].includes(mem.role)) throw new HttpError(400, "Bad member entry");
      for (const s of mem.scopes) {
        if (next.epochs[s] === undefined || next.retired.includes(s)) throw new HttpError(400, "Member holds a scope that doesn't exist");
        if (s === "private" && mem.role !== "keeper") throw new HttpError(400, "Only the keeper holds the private scope");
      }
      if (mem.role !== "keeper" && !mem.scopes.includes("core")) throw new HttpError(400, "Every member reads immediate family");
    }
  }

  /** Rules between the current manifest and the next (protocol 1.2, items 1, 5, 6; 1.1 item 9). */
  private checkStep(cur: Manifest, next: Manifest, byRecovery: boolean): void {
    for (const [s, e] of Object.entries(cur.epochs)) {
      if (next.epochs[s] === undefined) throw new HttpError(400, "A scope can't be removed");
      if (next.epochs[s] < e) throw new HttpError(400, "An epoch can't go down");
    }
    for (const s of cur.retired ?? []) if (!next.retired.includes(s)) throw new HttpError(400, "A retired line never comes back");
    // Anyone who loses a scope (removed, or a line taken away) means a new key for that scope.
    for (const old of cur.members) {
      const now = next.members.find((x) => x.memberID === old.memberID);
      for (const s of old.scopes) {
        const lost = !now || !now.scopes.includes(s);
        const retiring = next.retired.includes(s) && !(cur.retired ?? []).includes(s);
        if (lost && !retiring && next.epochs[s] === cur.epochs[s]) throw new HttpError(400, "Taking a scope away needs a new key");
      }
    }
    if (byRecovery) {
      // The recovery key may only replace the keeper's own entry, and every scope moves to a new key (CR-31).
      const others = (m: Manifest) => JSON.stringify(m.members.filter((x) => x.role !== "keeper").sort((p, q) => p.memberID.localeCompare(q.memberID)));
      if (others(cur) !== others(next)) throw new HttpError(403, "The recovery key can only replace the keeper");
      for (const [s, e] of Object.entries(cur.epochs)) {
        if (!(cur.retired ?? []).includes(s) && next.epochs[s] <= e) throw new HttpError(400, "After a recovery every key changes");
      }
    }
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
    }
    this.checkShape(next);
    const cur = await this.current();
    if (version === 1) {
      if (cur) throw new HttpError(409, "This family already exists");
      if (next.prevHash !== "") throw new HttpError(400, "First manifest has no previous");
      for (const s of STARTING_SCOPES) if (next.epochs[s] !== 1) throw new HttpError(400, "A new family starts at epoch 1");
      if (Object.keys(next.epochs).length !== STARTING_SCOPES.length || next.retired.length) throw new HttpError(400, "A new family starts with two lines");
      const founder = next.members.find((x) => x.memberID === object.by && x.role === "keeper");
      if (!founder) throw new HttpError(403, "Signed by someone else");
      // The allow list is checked before anything is written, so strangers can't fill objects (SR-10).
      const allowed = this.settings.allowedKeepers ?? [];
      if (allowed.length) {
        if (!allowed.includes(hex(await sha256(unb64(founder.signPub))))) throw new HttpError(403, "New families are limited during testing.");
      } else if ((await this.settings.countFamilies()) >= this.settings.maxFamilies) {
        throw new HttpError(403, "New families are limited during testing.");
      }
      await this.authenticate(req, next, founder);
      await this.verifyObject(object, founder);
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
      this.checkStep(cur.manifest, next, who.role === "recovery");
    }
    await this.meta.put(`manifest/${String(version).padStart(8, "0")}`, JSON.stringify(object));
    await this.meta.put("manifestVersion", version);
    if (cur) {
      // Grants a member no longer holds are removed at once; they could only open old epochs anyway.
      for (const old of cur.manifest.members) {
        const now = next.members.find((x) => x.memberID === old.memberID);
        for (const k of await this.meta.list(`grant/${old.memberID}/`)) {
          if (!now || !now.scopes.includes(k.split("/")[2])) await this.meta.delete(k);
        }
      }
      // A newly retired line's records, head and grants go (protocol 1.2, item 6).
      for (const s of next.retired) {
        if ((cur.manifest.retired ?? []).includes(s)) continue;
        for (const prefix of [`rec/${s}/`, `rev/${s}/`]) for (const k of await this.meta.list(prefix)) await this.meta.delete(k);
        await this.meta.delete(`head/${s}`);
        for (const k of await this.meta.list("grant/")) if (k.split("/")[2] === s) await this.meta.delete(k);
      }
    }
    return ok();
  }

  private async postJoin(req: RelayRequest, inviteID: string): Promise<RelayResponse> {
    if (!ID.test(inviteID)) throw new HttpError(400, "Bad invite");
    if (!(await this.current())) throw new HttpError(404, "No such family");
    if (await this.meta.get(`invite/${inviteID}/closed`)) throw new HttpError(410, "This invite was already used");
    if (req.body.length > 4096) throw new HttpError(413, "Too large");
    let remote = false;
    try {
      const j = JSON.parse(dec.decode(req.body));
      for (const f of ["signPub", "agreePub", "sealedName", "mac"]) if (typeof j[f] !== "string") throw new Error();
      if (j.commit !== undefined && typeof j.commit !== "string") throw new Error();
      remote = typeof j.commit === "string";
    } catch { throw new HttpError(400, "Malformed join request"); }
    const countKey = `invite/${inviteID}/count`;
    const n = ((await this.meta.get<number>(countKey)) ?? 0) + 1;
    if (n > 5) throw new HttpError(429, "Too many join requests for this invite");
    // A second line only: the keeper's phone counts remote requests itself (proposal 1.3, K3).
    if (remote && n > 3) throw new HttpError(429, "Too many join requests for this invite");
    const first = (await this.meta.get<number>(`invite/${inviteID}/first`)) ?? this.now();
    if (this.now() - first > 24 * 3_600_000) throw new HttpError(410, "This invite has expired");
    if (n === 1) {
      // At most 10 open invites at a time (CR-35).
      const open = (await this.meta.list("invite/")).filter((k) => k.endsWith("/first"));
      let live = 0;
      for (const k of open) {
        const id = k.split("/")[1];
        const t = (await this.meta.get<number>(k)) ?? 0;
        if (this.now() - t <= 24 * 3_600_000 && !(await this.meta.get(`invite/${id}/closed`))) live++;
      }
      if (live >= 10) throw new HttpError(429, "Too many open invitations");
    }
    await this.meta.put(`invite/${inviteID}/first`, first);
    await this.meta.put(countKey, n);
    await this.meta.put(`join/${inviteID}/${String(n).padStart(2, "0")}`, dec.decode(req.body));
    return json({ ok: true, n });
  }

  private requestNumber(b: string): number {
    if (!/^[0-9]{1,2}$/.test(b) || Number(b) < 1 || Number(b) > 5) throw new HttpError(400, "Bad request number");
    return Number(b);
  }

  private async openRequest(inviteID: string, n: number): Promise<string> {
    if (!ID.test(inviteID)) throw new HttpError(400, "Bad invite");
    if (await this.meta.get(`invite/${inviteID}/closed`)) throw new HttpError(410, "This invite was closed");
    const first = await this.meta.get<number>(`invite/${inviteID}/first`);
    if (first === undefined || this.now() - first > 24 * 3_600_000) throw new HttpError(410, "This invite has expired");
    const body = await this.meta.get<string>(`join/${inviteID}/${String(n).padStart(2, "0")}`);
    if (body === undefined) throw new HttpError(404, "No such request");
    return body;
  }

  /** Keeper: the signed keeper nonce for one remote request, written once (proposal 1.3, step 2). */
  private async putKeeperNonce(req: RelayRequest, inviteID: string, n: number, keeper: ManifestMember | undefined): Promise<RelayResponse> {
    const body = await this.openRequest(inviteID, n);
    if (!("commit" in JSON.parse(body))) throw new HttpError(400, "This request has no commitment");
    if (req.body.length > 1024) throw new HttpError(413, "Too large");
    try {
      const o = JSON.parse(dec.decode(req.body));
      for (const f of ["keeperNonce", "keeperSignPub", "sig"]) if (typeof o[f] !== "string") throw new Error();
      if (!keeper || o.keeperSignPub !== keeper.signPub) throw new HttpError(403, "Not this family's keeper");
    } catch (e) {
      if (e instanceof HttpError) throw e;
      throw new HttpError(400, "Malformed keeper nonce");
    }
    const k = `joinkeeper/${inviteID}/${String(n).padStart(2, "0")}`;
    const existing = await this.meta.get<string>(k);
    if (existing !== undefined) {
      if (existing === dec.decode(req.body)) return ok();
      throw new HttpError(409, "Already answered");
    }
    await this.meta.put(k, dec.decode(req.body));
    return ok();
  }

  private async getKeeperNonce(inviteID: string, b: string): Promise<RelayResponse> {
    const n = this.requestNumber(b);
    if (!(await this.current())) throw new HttpError(404, "No such family");
    await this.openRequest(inviteID, n);
    const v = await this.meta.get<string>(`joinkeeper/${inviteID}/${String(n).padStart(2, "0")}`);
    if (v === undefined) throw new HttpError(404, "Not answered yet");
    return { status: 200, body: enc.encode(v), contentType: "application/json" };
  }

  /** Relative: reveals the nonce once the keeper has answered; written once (proposal 1.3, step 3). */
  private async putReveal(req: RelayRequest, inviteID: string, b: string): Promise<RelayResponse> {
    const n = this.requestNumber(b);
    if (!(await this.current())) throw new HttpError(404, "No such family");
    await this.openRequest(inviteID, n);
    const tag = String(n).padStart(2, "0");
    if ((await this.meta.get<string>(`joinkeeper/${inviteID}/${tag}`)) === undefined) throw new HttpError(409, "The keeper hasn't answered yet");
    if (req.body.length > 512) throw new HttpError(413, "Too large");
    try {
      const o = JSON.parse(dec.decode(req.body));
      for (const f of ["nonceJ", "mac"]) if (typeof o[f] !== "string") throw new Error();
    } catch { throw new HttpError(400, "Malformed reveal"); }
    const k = `joinreveal/${inviteID}/${tag}`;
    const existing = await this.meta.get<string>(k);
    if (existing !== undefined) {
      if (existing === dec.decode(req.body)) return ok();
      throw new HttpError(409, "Already revealed");
    }
    await this.meta.put(k, dec.decode(req.body));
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
  async list(prefix: string) { return [...this.map.keys()].filter((k) => k.startsWith(prefix)).sort(); }
}
