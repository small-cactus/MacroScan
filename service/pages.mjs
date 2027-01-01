const support = `
<h1>MacroScan support</h1>
<h2>How do I log a meal?</h2>
<p>On Home, tap + to take a picture, pick a photo or describe a meal. With previews on, tap Add to Today to save the estimate or Not now to discard it. There’s no countdown. If you close the app, reopen it to finish reviewing the meal. Use Profile settings to manage meal analysis.</p>
<h2>How do I add another serving?</h2>
<p>In Fix estimate, write “one more serving of rice” to add to the current dish. To log the rice by itself, describe the same thing as a new meal. If you shared a side, try “I split the rice with a friend” to keep half the rice and leave everything else alone. Check the matched serving before continuing. Tap the × on the match for a fresh estimate. If the app asks a question, answering helps identify the food. A question alone does not use a scan.</p>
<h2>How do I track a goal?</h2>
<p>Open Profile to edit Daily goals or Target weight. Use Insights to log your weight and follow your progress. Your totals reflect meals saved on this device. You can remove individual entries in History. Estimates can be inaccurate. Verify portions and nutrition labels before relying on them.</p>
<h2>How do I restore a purchase?</h2>
<p>Use the same Apple Account you used to subscribe, then choose Restore Purchases in Profile. You can <a href="https://apps.apple.com/account/subscriptions">manage your subscription with Apple</a>. Removing the app or closing your account does not cancel billing.</p>
<h2>Need help?</h2>
<p>Contact our team below. Include your app version and the steps that led to the issue. Please leave out passwords, receipts and private meal photos.</p>`;
const privacy = `
<h1>Privacy policy</h1>
<p>Updated December 31, 2026.</p>
<h2>Your journal</h2>
<p>MacroScan saves meal history, photos, goals and preferences on your device. Your device\u2019s backup settings may also apply. We do not store a copy of your meal journal in our service database.</p>
<p>Newer versions keep pending estimates and unfinished requests in protected storage on your device, excluded from backups. When you reopen the app, an interrupted request can be sent again to finish the estimate. Adding or discarding the meal clears its pending copy. Turning off meal analysis clears pending requests and previews.</p>
<h2>Meal analysis</h2>
<p>To estimate nutrition, your selected photos, descriptions, corrections and barcode details go through Cloudflare to OpenAI. For localized food names, newer versions include the app language and device region setting. These are preferences, not GPS coordinates. Camera and library photos can include depth information. When available, the app may send an estimated weight or a coarse map of which areas are nearer or farther away. Detailed scans may also include rounded lens and exposure readings and a small distance grid. The original depth map stays on your device. Cloudflare computes scale measurements and sends relevant summaries to OpenAI. The app omits location tags and camera identifiers. Please keep personal details out of photos, including those with a selection.</p>
<p>Newer versions can recognize repeat servings and preparation preferences on your device. These come from your descriptions and corrections. For analysis, including edit suggestions and previews, the app can share simple preferences such as no added cooking oil through Cloudflare with OpenAI. You can remove a preference in Profile settings under Privacy &amp; Data. Clearing the journal also clears these preferences. For a matched portion, the app can send the name and amount of that item instead of the original dish. When all the values are saved, it can reuse them locally and check your scan allowance without sending the food. If we need more detail, the app sends your answer with the original request.</p>
<p>With analysis enabled, we prepare suggestions for Fix estimate after a scan or when you edit a saved meal. We send the estimated meal name, serving, calorie total, ingredient names and amounts, the estimate’s assumption, up to two uncertain food details and app language through Cloudflare to OpenAI. This step does not send the photo again or include your draft edits. For live calorie previews, newer versions separately send the current correction after a pause in typing, a reduced copy of the original photo if available, the estimate, portion and suggested changes through Cloudflare to OpenAI, even if you later cancel. Drafts are not analytics. Only applying a change updates your meal.</p>
<p>Barcodes go to Open Food Facts. We use a local USDA food index. Detailed modes can look up public food names and nutrition references online without sending the photo or your notes to web search. For orders, the service can check public restaurant and delivery menus using recognized public names, and retrieve a matching restaurant photo. Your original remains available in meal details.</p>
<p>We disable storage on the Responses API. OpenAI may retain inputs and outputs in abuse monitoring logs for up to 30 days, or longer when legally required. Read <a href="https://developers.openai.com/api/docs/guides/your-data/">OpenAI\u2019s data controls</a>. You can withdraw consent in Privacy &amp; Data to stop future analysis and revoke camera or photo access in iOS Settings.</p>
<h2>Optional usage counts</h2>
<p>Your device locally counts actions such as opening screens, using scan modes, seeing and applying suggestions, and interacting with subscription offers. It classifies submitted edits on the device. Only when you tap Send usage report in Privacy &amp; Data does it send one report. Reports contain broad categories, counters, speed ranges, app build and release channel. They do not include your meals, photos, correction text, health measurements, account or a device identifier. Meal analysis is a separate request described above.</p>
<p>Cloudflare processes network traffic and stores daily totals for up to 90 days and random one-use upload receipts for up to three days, cleaned up as new reports arrive. We use totals to improve the app. We do not use them for ads or to follow you across apps. There is no ongoing sharing. Resetting the app clears unsent counts. Already combined totals cannot be separated by person.</p>
<h2>Access and purchases</h2>
<p>You may use a guest account or Sign in with Apple. If you share a name or email through Apple, the app stores it locally. Cloudflare processes network requests and hosts our database of pseudonymous account identifiers, expiring session records and usage counters. We use temporary rate limits to prevent abuse. To recognize interrupted requests, Cloudflare stores a one-way digest and an attempt counter. Retry credits expire after 24 hours and expired records are cleared during routine cleanup. This record contains no photo or meal text. We verify Apple\u2019s signed purchase details to provide access to paid features.</p>
<p>Apple handles payments. Older releases use Superwall, which processes identifiers, device information, app interactions and subscription activity for offer delivery and analytics. See <a href="https://superwall.com/privacy">Superwall\u2019s privacy policy</a>. MacroScan does not sell your meal data.</p>
<h2>Your choices</h2>
<p>Keep your account until you choose Delete Account in Profile. Deletion removes the local journal, profile and corresponding service account and sessions. It does not erase records that Apple or other providers retain under their own policies. Deleting the app alone does not cancel a subscription. If you need help with an older account or have a privacy request, contact us below.</p>`;
export function page(path) {
  const content = path === "/privacy" ? privacy : path === "/support" ? support : null;
  if (!content) return null;
  return new Response(
    `<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MacroScan \xB7 ${path === "/privacy" ? "Privacy" : "Support"}</title>
<style>body{font:17px/1.55 system-ui,sans-serif;color:#202023;margin:auto;padding:40px 24px;max-width:42rem}h1{font-size:2.3rem;letter-spacing:-.04em;line-height:1.1}h2{font-size:1.22rem;margin-top:2rem}a{color:#125ac9}footer{padding:1rem 0;border-top:1px solid #ccc;margin-top:2rem}nav a{margin-right:1rem}</style>
<nav><strong>MacroScan</strong> &nbsp; <a href="/support">Support</a><a href="/privacy">Privacy</a></nav>
<main>${content}</main><footer><a href="mailto:macroscan.help@gmail.com">macroscan.help@gmail.com</a></footer></html>`,
    {
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
        "Referrer-Policy": "no-referrer",
      },
    },
  );
}
