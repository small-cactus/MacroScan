// One authenticated request, no polling or persistent progress records.
// Opt-in dish title, serving and short ingredient names. Never forward raw provider events.
const stages = new Set(["barcode", "inspect", "analyze", "usda", "web", "compare", "portions"]);

export function streamScan(run, refund, ctx, titles = false, labels = false, failureReceipt) {
  const encoder = new TextEncoder();
  const cancel = new AbortController();
  const body = new ReadableStream({
    start(controller) {
      let previous;
      const send = (value) => {
        if (cancel.signal.aborted) return;
        controller.enqueue(encoder.encode(JSON.stringify(value) + "\n"));
      };
      const progress = (stage) => {
        if (!stages.has(stage) || previous === stage) return;
        previous = stage;
        send({stage});
      };
      if (titles) {
        if (labels) {
          const seen = new Set();
          progress.label = label => {
            if (seen.size >= 6 || seen.has(label)) return;
            seen.add(label);
            send({label});
          };
        }
        let sent = false;
        progress.title = (title) => {
          if (sent || typeof title !== "string" || !title.trim() || Array.from(title).length > 80) return;
          sent = true;
          send({title});
        };
      }
      const work = async () => {
        let delivered = false;
        try {
          const result = await run(progress, cancel.signal);
          send({result});
          delivered = (!!result.food || result.reused === true) && !cancel.signal.aborted;
        } catch (error) {
          send({error:String(error.message).startsWith("provider_429") ? "busy" : "analysis_failed", scanReceipt: failureReceipt?.()});
        } finally {
          if (!cancel.signal.aborted) controller.close();
          if (!delivered) await refund();
        }
      };
      ctx.waitUntil(work());
    },
    cancel() { cancel.abort(); }
  });
  return new Response(body, {headers:{
    "Content-Type":"application/x-ndjson; charset=utf-8",
    "Cache-Control":"no-store, no-transform"
  }});
}
