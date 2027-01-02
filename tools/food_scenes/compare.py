"""Offline matched-meal comparison with a shared layer selector."""
import argparse
from pathlib import Path
import json
import numpy as np

from check_pairs import matched
from review import STYLE, layers, write
from validate import validate

PAGE=STYLE.replace('680px','1080px')+"""
<style>
#grid{display:grid;grid-template-columns:1fr 1fr;gap:10px}
#grid img{width:100%;aspect-ratio:3/4;object-fit:contain;display:block;border-radius:12px}
h2{font-size:17px;margin:5px auto 10px}
h1{margin:10px auto 6px}
table{border-collapse:collapse;color:#ddd;margin:20px auto;width:min(100%,780px);font-size:14px}
th,td{text-align:right;padding:7px 3px;border-bottom:1px solid #333;font-variant-numeric:tabular-nums}
th:first-child,td:first-child{text-align:left}
</style>
<small>SIMULATED MEAL</small>
<h1>Same portion, different arrangement</h1>
<p id="totals"></p>
<div id="switch"></div>
<div id="grid"><div><h2>Grouped</h2><img id="left" alt="Grouped meal"></div>
<div><h2>Mixed</h2><img id="right" alt="Rearranged meal"></div></div>
<table><thead><tr><th>Both plates</th><th>Mass</th><th>Calories</th><th>Protein</th><th id="one">Covered<br>grouped</th><th id="two">Covered<br>mixed</th></tr></thead>
<tbody id="parts"></tbody></table>
<p id="explain">Both meals contain the same ingredients. Covered counts grams in pixels where the center ray hits another food first. The mass and protein views include every layer.</p>
<script>
const data=DATA;
const el=id=>document.getElementById(id);
const t=data.totals;
el('totals').textContent=t.grams.toFixed(2)+' g   ·   '+t.kcal.toFixed(2)+' kcal   ·   '+t.protein_g.toFixed(2)+' g protein';
let selected;
for(const name of Object.keys(data.left)){
 const b=document.createElement('button');
 b.textContent=name;
 b.onclick=()=>{
  el('left').src=data.left[name];el('right').src=data.right[name];
  if(selected)selected.className='';
  selected=b;b.className='active'
 };
 el('switch').append(b);
 if(!selected)b.onclick()
}
if(!data.covered){
 el('one').remove();el('two').remove();el('explain').textContent='Both meals contain the same ingredients.'
}
for(const [i,part] of data.parts.entries()){
 const tr=document.createElement('tr'),n=part.nutrition;
 const values=[part.name+(part.target?'':' (side)'),n.grams.toFixed(2)+' g',n.kcal.toFixed(2),n.protein_g.toFixed(2)+' g'];
 if(data.covered)for(const arr of data.covered)values.push(arr[i].toFixed(2)+' g');
 for(const val of values){
  const td=document.createElement('td');
  if(!tr.children.length){
   const c=document.createElement('i');c.style.background='rgb('+data.legend[i].rgb.join(',')+')';td.append(c)
  }
  td.append(val);tr.append(td)
 }
 el('parts').append(tr)
}
</script></main></html>"""


def build(grouped,mixed,out):
    for p in (grouped,mixed): validate(p)
    matched(grouped,mixed)
    a,b=[json.loads((p/'scene.json').read_text()) for p in (grouped,mixed)]
    if (a['layout'],b['layout'])!=('grouped','mixed') or a['camera']!=b['camera']:
        raise ValueError('Supply grouped and mixed layouts at a single camera pose')
    left,right=layers(grouped),layers(mixed)
    if left['fields'].keys()!=right['fields'].keys(): raise ValueError('Matched layer sets required')
    covered=None
    if 'mass' in a and 'mass' in b:
        covered=[]
        for folder in (grouped,mixed):
            with np.load(folder/'mass.npz') as data:
                covered.append(data['behind_other_food_center_g'].tolist())
    write(out,PAGE,dict(covered=covered,left=left['fields'],right=right['fields'],totals=a['totals'],
                        parts=list(a['ingredients'].values()),legend=left['legend']))


if __name__=='__main__':
    p=argparse.ArgumentParser()
    for key in ['grouped','mixed','out']: p.add_argument(key,type=Path)
    args=p.parse_args()
    build(args.grouped,args.mixed,args.out)
