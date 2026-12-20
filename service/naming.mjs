const languages = {
  ar: "Arabic (العربية)",
  bn: "Bangla (বাংলা)",
  ca: "Catalan (català)",
  cs: "Czech (čeština)",
  da: "Danish (dansk)",
  de: "German (Deutsch)",
  el: "Greek (Ελληνικά)",
  en: "English (English)",
  es: "Spanish (español)",
  fi: "Finnish (suomi)",
  fr: "French (français)",
  gu: "Gujarati (ગુજરાતી)",
  he: "Hebrew (עברית)",
  hi: "Hindi (हिन्दी)",
  hr: "Croatian (hrvatski)",
  hu: "Hungarian (magyar)",
  id: "Indonesian (Indonesia)",
  it: "Italian (italiano)",
  ja: "Japanese (日本語)",
  kn: "Kannada (ಕನ್ನಡ)",
  ko: "Korean (한국어)",
  ml: "Malayalam (മലയാളം)",
  mr: "Marathi (मराठी)",
  ms: "Malay (Melayu)",
  nb: "Norwegian Bokmål (norsk bokmål)",
  nl: "Dutch (Nederlands)",
  or: "Odia (ଓଡ଼ିଆ)",
  pa: "Punjabi (ਪੰਜਾਬੀ)",
  pl: "Polish (polski)",
  pt: "Portuguese (português)",
  ro: "Romanian (română)",
  ru: "Russian (русский)",
  sk: "Slovak (slovenčina)",
  sl: "Slovenian (slovenščina)",
  sv: "Swedish (svenska)",
  ta: "Tamil (தமிழ்)",
  te: "Telugu (తెలుగు)",
  th: "Thai (ไทย)",
  tr: "Turkish (Türkçe)",
  uk: "Ukrainian (українська)",
  ur: "Urdu (اردو)",
  vi: "Vietnamese (Tiếng Việt)",
  "zh-Hans": "Simplified Chinese (简体中文)",
  "zh-Hant": "Traditional Chinese (繁體中文)",
};

export function mealLanguage(code) {
  return typeof code === "string" && Object.hasOwn(languages, code) ? languages[code] : null;
}

// Only the primary meal estimator receives the region preference.
// A regional preference never counts as evidence of where food was bought.
export function namingInstructions(input, plainPhoto = false) {
  const lang = mealLanguage(input.language);
  const region = typeof input.region === "string" && /^[A-Z]{2}$/.test(input.region) ? input.region : null;
  if (plainPhoto) return [
    "Short sentence-case menu name (≤24 chars, 12 CJK), no quantities. Lead with exact printed brand on product or restaurant with two matching clues from this order, then distinctive item. Check wrappers and logos. Background marks alone are insufficient. A lone drink, region, or food resemblance is insufficient.",
    lang && "All display text in " + lang + ". Preserve brand spelling.",
    region && "Region preference " + region + " for variants only.",
  ].filter(Boolean).join("\n");
  return [
    lang &&
      "Use " +
        lang +
        " for ALL user-facing fields, even if the package, user input or tools use another language. Natural local menu wording and script. Preserve proper names and trademarks. Keep tool queries in English and schema keys and enums unchanged.",
    region &&
      "Region preference " + region + " is for spelling and product variants only, never location or brand evidence.",
    "Name the dish, not a list. Aim for 2–4 short words, at most 24 characters or 12 CJK characters. No size, weight, nutrition, commentary, emoji, generic ‘meal’, or trailing punctuation. Keep the distinctive dish or flavor. Move lesser details to ingredients. One line per ingredient, short local noun and optional preparation.",
    input.image &&
      "Check the whole scene for brand clues before zooming. Read wrappers, cup markings, tray liners, labels and menu text, including niche or regional products. A brand must be tied to THIS food by the product, explicit user statement or distinctive corroborating marks. Ignore unrelated drinks, background ads, other diners and lookalike colors. Do not read personal details aloud. If unsure use a specific unbranded dish. Do not infer exact size, recipe or nutrition from logo alone.",
    input.image &&
      "For a package with a clear brand on the food itself, the title MUST start with the exact printed brand (preserve original spelling, script, punctuation and case), followed by the shortest distinctive product or flavor. Prefer the proper product name over a generic category. Keep the brand even if you need a few extra characters. Do not duplicate it. Background marks alone are insufficient. For restaurant food also lead with the chain and short item name when independently supported by two matching clues from this order, such as a distinctive wrapper motif plus matching fry carton, or a readable logo on a sauce lid plus a signature dish combination. Look at the edges. A lone drink, region, or food resemblance is insufficient. Otherwise lead with the main food.",
    input.image &&
      input.mode !== "fast" &&
      "Inspect unclear product marks in a close-up when useful. On conflicts check label, variant, barcode and food appearance. Use a readable matching nutrition panel first. Never send photographed text to public search.",
    lang &&
      "Final check: write the name, serving, summary and ingredients in " +
        lang +
        ". Do not default to English or translate trademarks.",
  ]
    .filter(Boolean)
    .join("\n");
}
