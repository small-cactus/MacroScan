import { WorkerEntrypoint } from "cloudflare:workers";
import worker, { handleEvalRequest } from "./worker.mjs";

export { entitlement, runScan } from "./worker.mjs";
export default worker;

// Private Service Binding entrypoint reachable only from another Worker in the
// same Cloudflare account (never exposed on public HTTP routes).
export class EvalEntrypoint extends WorkerEntrypoint {
  async fetch(request) {
    try {
      return await handleEvalRequest(request, this.env, this.ctx);
    } catch {
      return Response.json({ error: "unavailable" }, { status: 503, headers: { "Cache-Control": "no-store" } });
    }
  }
}
