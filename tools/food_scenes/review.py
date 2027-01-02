"""Create an offline human comparison and a per-pass viewer. No analytics or network."""
from pathlib import Path
import colorsys
import argparse
import base64
from io import BytesIO
import json
import numpy as np
from PIL import Image, ImageOps


def uri(img, photo=False):
    out=BytesIO()
    if photo:
        # Same dimensions and encoding for both groups, without EXIF or names.
        img=ImageOps.fit(ImageOps.exif_transpose(img).convert("RGB"),(690,920),
                         method=Image.Resampling.LANCZOS)
        img.save(out,'JPEG',quality=94,subsampling=0)
    else: img.save(out,'PNG')
    return 'data:image/'+('jpeg' if photo else 'png')+';base64,'+base64.b64encode(out.getvalue()).decode()


def paint(data):
    return uri(Image.fromarray(np.clip(np.nan_to_num(data)*255,0,255).astype('uint8')))


def layers(folder):
    manifest=json.loads((folder/'scene.json').read_text())
    with np.load(folder/'ground_truth.npz') as gt, np.load(folder/'depth.npz') as d:
        palette=np.array([[0,0,0],[.4,.71,.95],[1,.65,.27],[.87,.32,.42],[.33,.8,.62],
                          [.94,.82,.31],[.6,.48,.86],[1,.91,.88]])
        if len(manifest['ingredients'])>=len(palette):
            extra=[colorsys.hsv_to_rgb((.902+.618034*i)%1,.63,.9)
                   for i in range(len(manifest['ingredients'])+1-len(palette))]
            palette=np.vstack((palette,extra))
        focus=manifest['camera'].get('distance_m',.31)*1000
        def depth(z): return paint(np.where(z>0,np.clip(.62+(focus-z)/max(300,focus),0,1),0))
        fields={
            'Photo':uri(Image.open(folder/'photo.jpg'),True),
            'Ingredients':paint(palette[gt['ingredient_id']]),
            'Depth':depth(gt['z_mm']),
            'Sensor':depth(d['sensor_mm']),
            'Confidence':paint(d['confidence']*.5),
            'Normals':paint(.5*gt['normal_world']+.5),
            'Base color':paint(gt['base_color']**(1/2.2)),
            'Roughness':paint(gt['roughness']),
            'Metallic':paint(gt['metallic']),
            'Clear coat':paint(gt['coat']),
        }
        if 'serving_id' in gt:
            fields['Servings']=paint(palette[gt['serving_id']])
        if 'material_passes' in manifest:
            for title,key in [('Facets','normal_face_world'),('Smooth','normal_smooth_world'),
                              ('Relief','normal_detail_world')]:
                fields[title]=paint(gt[key]*.5+.5)
            fields['Transmission']=paint(gt['transmission'])
            fields['Scattering']=paint(gt['subsurface_weight'])
        if 'mass' in manifest:
            with np.load(folder/'mass.npz') as data:
                mass=data['grams']
            front=gt['ingredient_id']
            area=front.size/(600*800)
            total=np.zeros(front.shape,dtype='f')
            protein=np.zeros_like(total)
            behind=np.zeros((*front.shape,3),dtype='f')
            for i,g in enumerate(mass):
                entry=manifest['ingredients'][str(i+1)]
                if not entry['target']: continue
                total+=g
                protein+=g*(entry['per_100g']['protein_g']*.01)
                covered=g*(front!=0)*(front!=i+1)
                behind+=covered[...,None]*palette[i+1]
            def intensity(amount,scale):
                return 1.-np.exp(-amount*area/scale)
            fields['Mass']=paint(intensity(total,.004))
            fields['Protein']=paint(intensity(protein,.00035))
            fields['Behind food']=paint(intensity(behind,.0018))
        legend=[dict(name=e['name'],grams=e['nutrition']['grams'],target=e['target'],
                     rgb=(palette[int(k)]*255).astype(int).tolist())
                for k,e in manifest['ingredients'].items()]
    return dict(fields=fields,totals=manifest['totals'],legend=legend,recipe=manifest['recipe'],
                seed=manifest['seed'],view=manifest['view'],elevation=manifest['camera']['elevation_deg'])


STYLE="""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none';img-src data:;script-src 'unsafe-inline';style-src 'unsafe-inline'">
<title>Meal study</title><style>
*{box-sizing:border-box}body{margin:0;background:#111213;color:#faf9f7;font:16px/1.35 -apple-system,system-ui,sans-serif}
main{margin:auto;padding:18px 14px;width:min(100%,680px);text-align:center}
h1{font-size:clamp(22px,4vw,30px);letter-spacing:-.04em;margin:8px 0 15px}
p{margin:7px auto 14px;color:#c3c3c7}button,select{border:0;padding:11px 15px;border-radius:22px;background:#303133;color:white;font:inherit;cursor:pointer}
button:hover,button:focus-visible,button.active{background:#f3f3f2;color:#121313}
[hidden]{display:none!important}nav{display:flex;align-items:center;justify-content:space-between;gap:8px}
#pic{max-width:100%;height:min(61vh,920px);aspect-ratio:3/4;object-fit:contain;border-radius:9px;background:#202023}
#choices{display:flex;gap:12px;justify-content:center;margin-top:14px}#choices button{width:42%;font-weight:600;padding:15px}
#results{display:grid;grid-template-columns:repeat(3,1fr);gap:16px 10px;font-size:14px}#results img{width:100%;border-radius:8px}
#switch{display:flex;flex-wrap:wrap;gap:5px;justify-content:center;margin:12px 0}#switch button{font-size:14px;padding:7px 12px}
#legend{display:flex;justify-content:center;gap:8px 15px;flex-wrap:wrap;font-size:14px}
i{display:inline-block;margin-right:6px;border-radius:5px;width:11px;height:11px}
small{color:#a9abae;font-variant-numeric:tabular-nums}button:disabled{opacity:.3}
</style><main>"""

BLIND=STYLE+"""<small id="count"></small><h1 id="title">Photo or render?</h1>
<p id="note">View from about one foot away. Choose by eye.<br>Answers appear after the last image.</p>
<img id="pic" alt="Meal under review"><div id="choices">
<button onclick="pick(1)">Photo</button><button onclick="pick(0)">Render</button></div>
<div id="results"></div><script>
const items=DATA;
const el=id=>document.getElementById(id);
for(let i=items.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[items[i],items[j]]=[items[j],items[i]]}
const votes=[];
function next(){
 el('count').textContent=(votes.length+1)+' / '+items.length;
 el('pic').src=items[votes.length][1];
}
function pick(answer){
 if(votes.length>=items.length)return;
 votes.push(answer);
 if(votes.length<items.length){next();return}
 el('choices').hidden=el('pic').hidden=true;
 const score=votes.filter((v,i)=>v===items[i][0]).length;
 const fooled=votes.filter((v,i)=>v===1&&!items[i][0]).length;
 el('count').textContent='Complete';
 el('title').textContent=score+' of '+items.length+' correct';
 el('note').textContent='You judged '+fooled+' of the '+items.length/2+' renders to be photos. Real references from DiningBench. This small trial is exploratory.';
 items.forEach(([truth,img],i)=>{
   const box=document.createElement('div'),im=document.createElement('img');im.src=img;box.append(im);
   box.append((truth?'Photo':'Render')+(votes[i]===truth?' ✓':' ✕'));
   el('results').append(box)
 })
}
document.addEventListener('keydown',e=>{if(e.repeat)return;if(e.key==='1')pick(1);if(e.key==='2')pick(0)});
next();
</script></main></html>"""

INSPECT=STYLE+"""<nav><button onclick="move(-1)" aria-label="Previous">←</button><small id="count"></small>
<button onclick="move(1)" aria-label="Next">→</button></nav><h1 id="title"></h1>
<img id="pic" alt="Render pass"><div id="switch"></div><p id="note"></p><div id="legend"></div>
<script>const items=DATA,el=id=>document.getElementById(id);let i=0,key='Photo';
const map={'Depth':'Axial depth in mm · bright is close','Sensor':'Simulated depth · 192 × 256 · invalid pixels are black',
'Confidence':'Black low · gray medium · white high','Normals':'World normals · RGB encodes XYZ',
'Ingredients':'Visible ingredient surfaces · black is background',
'Mass':'All target ingredients along each ray · brighter pixels contain more mass',
'Protein':'Total protein in each pixel · includes hidden food',
'Behind food':'Color shows mass where a different ingredient is in front at the pixel center',
'Roughness':'White is rough · black is smooth','Metallic':'White is metallic','Clear coat':'White is fully coated','Base color':'Surface color before lighting'};
function move(n){i=(i+items.length+n)%items.length;draw()}
function draw(){
 const row=items[i],t=row.totals;
 el('count').textContent=(i+1)+' / '+items.length+'   ·   '+row.recipe+'   ·   seed '+row.seed+'   ·   '+row.elevation.toFixed(1)+'°';
 el('title').textContent=t.grams.toFixed(1)+' g   ·   '+Math.round(t.kcal)+' kcal   ·   '+t.protein_g.toFixed(1)+' g protein';
 if(!(key in row.fields))key='Photo';
 el('pic').src=row.fields[key];el('note').textContent=map[key]||'Simulated serving · USDA nutrient values';
 el('switch').replaceChildren();el('legend').replaceChildren();
 for(const k of Object.keys(row.fields)){
   const b=document.createElement('button');b.textContent=k;b.onclick=()=>{key=k;draw()};
   if(k===key)b.className='active';el('switch').append(b)
 }
 for(const item of row.legend){
   const box=document.createElement('span'),c=document.createElement('i');
   c.style.background='rgb('+item.rgb.join(',')+')';box.append(c,item.name+' '+item.grams.toFixed(2)+' g'+(item.target?'':' · background'));
   el('legend').append(box)
 }
}
document.addEventListener('keydown',e=>{if(e.key==='ArrowRight')move(1);if(e.key==='ArrowLeft')move(-1)});draw();
</script></main></html>"""


def write(path,html,data):
    path.write_text(html.replace('=DATA','= '+json.dumps(data,allow_nan=False).replace('<','\\u003c'),1))


def build(root,real,out):
    folders=sorted(p.parent for p in root.glob('*/VALIDATED'))
    if not folders or len(folders)!=len(real): raise ValueError("Match one reference per validated capture")
    out.mkdir(exist_ok=True,parents=True)
    assets=[layers(p) for p in folders]
    cards=[[0,x['fields']['Photo']] for x in assets]+[[1,uri(Image.open(p),True)] for p in real]
    write(out/'blind.html',BLIND,cards)
    write(out/'inspect.html',INSPECT,assets)


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('folder',type=Path)
    p.add_argument('out',type=Path)
    p.add_argument('references',type=Path,nargs='+')
    args=p.parse_args()
    build(args.folder,args.references,args.out)
