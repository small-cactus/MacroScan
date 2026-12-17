import { dishTitle } from "./meal-copy.mjs";

// Both meal schemas begin with found and name. Never search arbitrary JSON
// for "name" (ingredients, tools and citations all have names of their own).
function leadingTitle(prefix) {
  const match = /^\s*\{\s*"found"\s*:\s*true\s*,\s*"name"\s*:\s*("(?:[^"\\]|\\.)*")\s*,/u.exec(prefix);
  if (!match) return;
  try {
    const name = JSON.parse(match[1]);
    if (name.length > 160 || /[\p{Cc}\p{Cs}\u202a-\u202e\u2066-\u2069]|https?:\/\/|www\.|@/iu.test(name)) return;
    const clean = dishTitle(name);
    if (/[\p{L}\p{N}]/u.test(clean)) return clean;
  } catch {
    // Ignore malformed optional copy. The completed response still has to validate.
  }
}

// Read only public structured answer text. The complete response remains
// authoritative for tool calls, nutrition, validation, refunds and errors.
export async function readMealStream(response, report) {
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "", prefix = "", source, published = false;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) throw Error("incomplete");
      buffer += decoder.decode(value, { stream: true });
      if (buffer.length > 2_000_000) throw Error("incomplete");
      const lines = buffer.split("\n");
      buffer = lines.pop();
      for (const line of lines) {
        if (!line.startsWith("data:")) continue;
        const payload = line.slice(5).trim();
        if (!payload || payload === "[DONE]") continue;
        const event = JSON.parse(payload);
        if (event.type === "response.completed") return event.response;
        if (["response.failed", "response.incomplete", "error"].includes(event.type)) throw Error("incomplete");
        if (published || prefix.length >= 1024 || event.type !== "response.output_text.delta" ||
            typeof event.delta !== "string" || event.content_index !== 0) continue;
        source ??= event.output_index;
        if (source !== event.output_index) continue;
        prefix += event.delta.slice(0, 1024 - prefix.length);
        const title = leadingTitle(prefix);
        if (title) {
          published = true;
          report(title);
        }
      }
    }
  } finally {
    reader.cancel().catch(() => {});
  }
}
