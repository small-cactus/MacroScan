// Run with authenticated Wrangler. Writes one self-contained report to stdout.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
function query(database, file) {
  // Wrangler otherwise parses a leading SQL comment as another command option.
  const sql = readFileSync(new URL(file, import.meta.url), "utf8").replace(/^--.*$/gm, "").trim();
  return JSON.parse(execFileSync(process.env.WRANGLER || "wrangler", [
    "d1", "execute", database, "--remote", "--command", sql, "--json",
  ], {cwd:here,env:{...process.env,WRANGLER_SEND_METRICS:"false"},maxBuffer:16*1024*1024}))[0].results;
}
const fixture = process.argv.includes("--fixture");
const rows = fixture ? JSON.parse(readFileSync(0, "utf8")) : query("macroscan-metrics", "metrics-report.sql");
const quota = !fixture && process.argv.includes("--quota") && query("DB", "usage-report.sql")[0];
const n = v => Number(v).toLocaleString("en-US");
const snapshot = quota ? `
<h2>Scans today</h2>
<p>All builds on the shared service since midnight UTC. Includes trials, paid plans and test activity. These counts come from daily limits and are independent of voluntary reports.</p>
<section><table><thead><tr><th>Scans</th><th>Fast</th><th>Accurate</th><th>Ultra Accurate</th></tr></thead>
<tbody><tr><td>${n(quota.scans_today)}</td><td>${n(quota.scans_today-quota.accurate_today-quota.searches_today)}</td><td>${n(quota.accurate_today)}</td><td>${n(quota.searches_today)}</td></tr></tbody></table></section>
<h2>How many accounts reached each scan?</h2>
<section><table><thead><tr><th>One or more</th><th>Two or more</th><th>Three or more</th><th>Four or more</th></tr></thead>
<tbody><tr><td>${n(quota.accounts_with_usage_today)}</td><td>${n(quota.accounts_at_two_today)}</td><td>${n(quota.accounts_at_three_today)}</td><td>${n(quota.accounts_past_three_today)}</td></tr></tbody></table></section>
<p>${quota.truncated ? "Partial sample of 10,000 accounts. " : ""}Counts include in-flight reservations. Reaching three scans does not establish that someone saw the offer or upgraded.</p>
<h2>Voluntary reports</h2>` : "";

console.log(`<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<title>MacroScan · Product usage</title>
<style>
*{box-sizing:border-box}body{max-width:1080px;margin:auto;font:16px/1.5 system-ui;background:#f7f8fa;color:#171719;padding:4vw}strong,h1,h2{font-family:ui-rounded,system-ui;letter-spacing:-.035em}h1{font-size:clamp(36px,5vw,58px);line-height:1.07;margin:18px 0 10px}h2{font-size:24px;margin:32px 0 6px}p,small{color:#61636b}p{max-width:790px;margin:6px 0 18px}nav{display:flex;gap:12px;flex-wrap:wrap;padding:16px 0}select{font:inherit;color:inherit;background:#fff;border:1px solid #ddd;border-radius:12px;padding:10px}section{overflow:auto;background:white;border-radius:16px}table{font-size:15px;border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}th,td{text-align:right;white-space:nowrap;padding:12px 14px;border-bottom:1px solid #f0f1f2}th{font-size:13px;color:#64656b}th:first-child,td:first-child{text-align:left}td:first-child{font-weight:550}#summary{display:flex;flex-wrap:wrap;gap:28px;padding:22px 0}#summary strong{font-size:32px;display:block}footer{padding:36px 0;color:#777}summary{padding:24px 0;cursor:pointer}td[data-value]{background:linear-gradient(to right,#def4e9 var(--n),transparent var(--n))}
</style>
<header><strong>macroscan　/　Product usage</strong><h1>What helps people log?</h1>
<p>Private snapshot · ${new Date().toISOString().slice(0,16).replace("T"," ")} UTC${fixture?' · <b>Simulated data</b>':''}</p>
${snapshot}
<nav><select aria-label="Channel" id="channel"><option value="release">App Store</option><option value="beta">TestFlight</option></select>
<select aria-label="Build" id="build"><option value="">All builds</option></select>
<select aria-label="Period" id="days"><option>7 days</option><option selected>30 days</option><option>90 days</option></select></nav></header>
<main></main><footer>Counts come from voluntarily submitted reports. Repeated actions are counted. Upload date is UTC. Small samples, retries and delayed uploads can distort ratios. Purchase confirmations include trials and do not measure paid renewals.</footer>
<script>
const rows=${JSON.stringify(rows).replaceAll("<","\\u003c")};
const el=id=>document.getElementById(id),main=document.querySelector("main");
for(const build of [...new Set(rows.map(r=>r.build))].sort((a,b)=>b-a))el("build").add(new Option("Build "+build,build));
const label=k=>k.replaceAll(".", " · ").replace(/([a-z])([A-Z])/g,"$1 $2").replace(/^./,v=>v.toUpperCase());
const pct=(a,b)=>b?(100*a/b).toFixed(1)+"%":"—";
function render(){
  main.replaceChildren();
  const first=new Date(Date.now()-(parseInt(el("days").value)-1)*86400000).toISOString().slice(0,10);
  const selected=rows.filter(r=>r.day>=first&&r.channel===el("channel").value&&(!el("build").value||String(r.build)===el("build").value));
  const counts=new Map();
  for(const r of selected)for(const [key,n] of Object.entries(JSON.parse(r.counts)))counts.set(key,(counts.get(key)||0)+n);
  const get=k=>counts.get(k)||0;
  const sorted=(prefix,index)=>[...new Set([...counts.keys()].filter(k=>k.startsWith(prefix+".")).map(k=>k.split(".")[index]))].sort();
  function add(tag,txt,parent=main){const x=document.createElement(tag);x.textContent=txt;parent.append(x);return x}
  if(!selected.length){add("h2","No reports yet");add("p","No usage counts were received for these filters. Try a different channel or build.");return}
  const box=add("div","");box.id="summary";
  for(const [name,n] of [["Editor opens",get("editorOpened")],["Suggestions ready under 100 ms",get("suggestionsReady")],["Typed edits applied",sorted("note",2).reduce((n,k)=>n+get("note.applied."+k),0)],["Scans completed",get("scanSucceeded")]]){
    const item=add("div","",box);add("strong",n.toLocaleString(),item);add("small",name,item)}
  function table(title,desc,headers,data){
    if(!data.length)return;
    add("h2",title);if(desc)add("p",desc);
    const t=add("table","",add("section",""));
    const head=add("tr","",t);for(const h of headers)add("th",h,head);
    for(const row of data){const tr=add("tr","",t);for(const value of row){
      const td=add("td",String(value),tr);if(String(value).endsWith("%")){td.dataset.value=value;td.style.setProperty("--n",Math.min(100,parseFloat(value))+"%")}
    }}
  }
  const ranks=sorted("suggestion",3).flatMap(k=>[1,2].map(rank=>{
    const v=["shown","selected","removed","submitted","applied"].map(s=>get("suggestion."+s+"."+rank+"."+k));
    return [label(k),rank,...v,pct(v[4],v[0])];
  })).filter(r=>r.slice(2,-1).some(Boolean)).sort((a,b)=>b[2]-a[2]);
  table("Suggestions","Compare positions within a category. Applied means the correction returned a usable result. It can still be discarded in preview.",["Category","Rank","Shown","Taps on","Taps off","Submitted","Applied","Applied / shown"],ranks);
  table("Typed corrections","Look for frequent typed corrections with few matching suggestions. The on-device classifier chooses one category per submitted note and groups unrecognized wording under Other.",["Intent","Submitted","Applied","No suggestion selected","With suggestion"],sorted("note",2).map(k=>[label(k),...["submitted","applied","alone","alongside"].map(s=>get("note."+s+"."+k))]).sort((a,b)=>b[2]-a[2]));
  table("How people edit","",["Method","Submitted","Applied","Success"],sorted("edit",2).map(k=>{const a=get("edit.submitted."+k),b=get("edit.applied."+k);return [label(k),a,b,pct(b,a)]}));
  table("Scans","Search is Ultra Accurate. Circle and barcode scans are counted separately from regular camera and gallery scans.",["Source and mode","Started","Completed","Failed","Canceled","Blocked","Success"],[...new Set([...counts.keys()].filter(k=>k.startsWith("scan.")).map(k=>k.split(".").slice(1,3).join(".")))].map(k=>{const v=["started","succeeded","failed","cancelled","blocked"].map(s=>get("scan."+k+"."+s));return [label(k),...v,pct(v[1],v[0])]}));
  table("Time to result","Successful scans in seconds, including image preparation.",["Mode","Under 3","3–6","6–10","10–20","20+"],sorted("speed",1).map(m=>[label(m),...["under3","under6","under10","under20","longer"].map(b=>get("speed."+m+"."+b))]));
  table("Offers","Compare offers in context. This is a ratio of actions, not unique customers.",["Placement","Shown","Closed","Monthly starts","Annual starts","Verified","Canceled","Verified / shown"],sorted("offer",1).map(k=>{const base="offer."+k+".",n=s=>get(base+s+".annual")+get(base+s+".monthly"),shown=get(base+"shown");return [label(k),shown,get(base+"closed"),get(base+"started.monthly"),get(base+"started.annual"),n("verified"),n("cancelled"),pct(n("verified"),shown)]}));
  table("Setup","First reach on an installation and background events. Backgrounding does not establish abandonment. People who leave during setup are unlikely to send a report.",["Step","Reached","Paused"],"welcome accuracy labels practice privacy gender age body activity goal pace blueprint loading".split(" ").map(k=>[label(k),get("reached."+k),get("paused."+k)]).filter(r=>r[1]||r[2]));
  table("All counters","",["Action","Count"],[...counts].sort().map(([k,n])=>[label(k),n]));
}
document.querySelector("nav").onchange=render;render();
</script></html>`);
