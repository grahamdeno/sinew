// Cloudflare entry point: one Durable Object per family serialises every write (protocol 1.2; CR-23);
// R2 holds the sealed objects. The rules live in room.ts.
import { FamilyRoom, type Blobs, type Meta } from "./room.ts";

interface Env {
  BLOBS: any; // R2Bucket
  FAMILY: any; // DurableObjectNamespace
  MAX_FAMILIES: string;
  /** Comma-separated SHA-256 hex of keeper signing keys allowed to create a family (CR-24). Empty: any. */
  ALLOWED_KEEPERS?: string;
  QUOTA_BYTES: string;
}

const FAMILY_PATH = /^\/v1\/families\/([0-9a-f]{32})(\/.*)?$/;

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const match = FAMILY_PATH.exec(url.pathname);
    if (!match) return new Response(JSON.stringify({ message: "Not found" }), { status: 404 });
    if (Number(request.headers.get("content-length") ?? 0) > 64 * 1024 * 1024) {
      return new Response(JSON.stringify({ message: "Too large" }), { status: 413 });
    }
    const stub = env.FAMILY.get(env.FAMILY.idFromName(match[1]));
    return stub.fetch(request);
  },
};

function r2Blobs(bucket: any): Blobs {
  return {
    async get(k) { const o = await bucket.get(`families/${k}`); return o ? new Uint8Array(await o.arrayBuffer()) : null; },
    async put(k, v) { await bucket.put(`families/${k}`, v); },
    async delete(k) { await bucket.delete(`families/${k}`); },
    async list(prefix) {
      const out: string[] = [];
      let cursor: string | undefined;
      do {
        const page = await bucket.list({ prefix: `families/${prefix}`, cursor });
        for (const o of page.objects) out.push(o.key.slice("families/".length));
        cursor = page.truncated ? page.cursor : undefined;
      } while (cursor);
      return out.sort();
    },
  };
}

export class FamilyObject {
  private state: any;
  private env: Env;
  /** One room per object, made on the first request and reused, so its queue covers every request (CR-23, SR-07). */
  private room?: FamilyRoom;
  constructor(state: any, env: Env) { this.state = state; this.env = env; }

  private roomFor(familyID: string): FamilyRoom {
    if (this.room) return this.room;
    const meta: Meta = {
      get: (k) => this.state.storage.get(k),
      put: (k, v) => this.state.storage.put(k, v),
      delete: async (k) => { await this.state.storage.delete(k); },
      list: async (p) => [...(await this.state.storage.list({ prefix: p })).keys()].sort(),
    };
    const env = this.env;
    this.room = new FamilyRoom(familyID, r2Blobs(env.BLOBS), meta, {
      quotaBytes: Number(env.QUOTA_BYTES),
      maxFamilies: Number(env.MAX_FAMILIES),
      allowedKeepers: (env.ALLOWED_KEEPERS ?? "").split(",").map((s) => s.trim().toLowerCase()).filter((s) => /^[0-9a-f]{64}$/.test(s)),
      countFamilies: async () => (await env.BLOBS.list({ prefix: "registry/", limit: 1000 })).objects.length,
      registerFamily: async (id) => { await env.BLOBS.put(`registry/${id}`, ""); },
      unregisterFamily: async (id) => { await env.BLOBS.delete(`registry/${id}`); },
    });
    return this.room;
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const familyID = FAMILY_PATH.exec(url.pathname)![1];
    const room = this.roomFor(familyID);
    const body = new Uint8Array(await request.arrayBuffer());
    const res = await room.handle({
      method: request.method,
      path: url.pathname,
      query: url.searchParams,
      pathAndQuery: url.pathname + url.search,
      headers: request.headers,
      body,
    });
    return new Response(res.body, { status: res.status, headers: { "content-type": res.contentType, "cache-control": "no-store" } });
  }
}
