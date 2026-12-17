// One authenticated request, no polling or persistent progress records.
// An allowlist keeps prompts, model reasoning, query text and food data off the progress channel.
const stages = new Set(["barcode", "inspect", "analyze", "usda", "web", "compare", "portions"]);

export function streamScan(run, refund, ctx) {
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
      const work = async () => {
        let delivered = false;
        try {
          const result = await run(progress, cancel.signal);
          send({result});
          delivered = !!result.food && !cancel.signal.aborted;
        } catch (error) {
          send({error:String(error.message).startsWith("provider_429") ? "busy" : "analysis_failed"});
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
