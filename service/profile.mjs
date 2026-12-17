import settings from "./scan-profile.json" with { type: "json" };
function checkShape(node, contract, depth = 0) {
  if (!node || typeof node !== "object" || depth > 6 || (contract && node.type !== contract.type)) {
    throw Error("incompatible_schema");
  }
  for (const [low, high] of [
    ["minItems", "maxItems"],
    ["minLength", "maxLength"],
    ["minimum", "maximum"],
  ]) {
    for (const key of [low, high]) {
      if (
        key in node &&
        (!Number.isFinite(node[key]) || (low !== "minimum" && (node[key] < 0 || !Number.isInteger(node[key]))))
      )
        throw Error("invalid_bounds");
    }
    if (node[low] > node[high]) throw Error("invalid_bounds");
  }
  if (node.type === "array") return checkShape(node.items, contract?.items, depth + 1);
  if (node.type !== "object") {
    if (!["string", "integer", "number", "boolean"].includes(node.type)) throw Error("unsupported_type");
    return;
  }
  const fields = Object.keys(node.properties || {});
  if (
    node.additionalProperties !== false ||
    !Array.isArray(node.required) ||
    !fields.length ||
    fields.length > 50 ||
    fields.length !== node.required.length ||
    !fields.every((k) => node.required.includes(k)) ||
    !Object.keys(contract?.properties || {}).every((k) => fields.includes(k))
  ) {
    throw Error("incompatible_properties");
  }
  for (const key of fields) checkShape(node.properties[key], contract?.properties[key], depth + 1);
}
function checkProfile(config) {
  if (
    typeof config?.version !== "string" ||
    !/^[a-z0-9][a-z0-9._-]{0,63}$/.test(config.version) ||
    typeof config.guidance !== "string" ||
    config.guidance.length > 2e3 ||
    JSON.stringify(config).length > 24e3
  )
    throw Error("invalid_profile");
  for (const key of ["fastText", "fast", "accurate", "search"]) {
    const route = config.routes?.[key];
    if (
      typeof route?.model !== "string" ||
      !/^gpt-[a-z0-9.:-]{1,80}$/.test(route.model) ||
      /(?:^|-)astra(?:-|$)/.test(route.model) ||
      (route.toolRounds !== undefined &&
        (!Number.isInteger(route.toolRounds) || route.toolRounds < 2 || route.toolRounds > 4)) ||
      !["none", "minimal", "low", "medium", "high", "xhigh", "max"].includes(route.effort) ||
      !Number.isInteger(route.maxOutput) ||
      route.maxOutput < 512 ||
      route.maxOutput > 6e3
    ) {
      throw Error("invalid_route_" + key);
    }
  }
  if (config.prompts !== undefined) {
    for (const key of Object.keys(settings.prompts)) {
      const text = config.prompts?.[key];
      if (typeof text !== "string" || !text.trim() || text.length > 2e3) throw Error("invalid_prompt_" + key);
    }
  }
  checkShape(config.schema, settings.schema);
  if (
    config.tool?.name !== "lookup_foods" ||
    config.tool.type !== "function" ||
    config.tool.strict !== true ||
    typeof config.tool.description !== "string"
  )
    throw Error("invalid_tool");
  checkShape(config.tool.parameters, settings.tool.parameters);
  const names = config.tool.parameters.properties.foods;
  if (!(names.minItems >= 1 && names.maxItems <= 6) || (names.items.maxLength ?? 120) > 120) {
    throw Error("invalid_tool_limits");
  }
  return config;
}
const defaultProfile = checkProfile(settings);
function activeProfile(raw) {
  if (!raw) return defaultProfile;
  try {
    return checkProfile(JSON.parse(raw));
  } catch {
    return defaultProfile;
  }
}

export { activeProfile, defaultProfile, checkProfile };
