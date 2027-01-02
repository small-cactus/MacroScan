"""Pack a local sequence player. The video and the HTML need no server."""
import argparse
import base64
import colorsys
import json
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image

from check_pairs import matched
from provenance import verify,outside_repo
from review import uri,write


def rgb(array):
    return uri(Image.fromarray(np.uint8(np.clip(array,0,255))))


def ramp(t,colors):
    values=np.arange(len(colors))
    return np.stack([np.interp(np.nan_to_num(t)*values[-1],values,c) for c in np.asarray(colors).T],axis=-1)


def frame(folder,manifest,palette,near,far):
    m=manifest['camera']
    state=m.get('sequence',{})
    image=folder/'photo.jpg'
    fields={'Photo':'data:image/jpeg;base64,'+base64.b64encode(image.read_bytes()).decode()}
    def distance(v):
        valid=np.isfinite(v)&(v>0)
        c=ramp((far-v)/(far-near),[(27,34,49),(46,76,116),(38,165,164),(165,216,151),(255,219,131)])
        return rgb(np.where(valid[...,None],c,0.))
    with np.load(folder/'ground_truth.npz') as gt,np.load(folder/'depth.npz') as depth:
        front=gt['ingredient_id']
        fields['Ingredients']=rgb(palette[front])
        if 'serving_id' in gt:
            colors=[[24,29,35]]*(1+len(manifest['servings']))
            for k,row in manifest['servings'].items():
                colors[int(k)]=dict(meal=[253,179,104],guest=[124,188,237]).get(row['role'],[156,130,210])
            fields['Servings']=rgb(np.asarray(colors)[gt['serving_id']])
        fields['True depth']=distance(gt['z_mm'])
        fields['Sensor depth']=distance(depth['sensor_mm'])
        confidence=np.array([[185,82,45],[245,196,91],[77,183,152]])
        fields['Confidence']=rgb(np.where(depth['valid'][...,None],confidence[depth['confidence']],0))
        returns=100.*float(depth['valid'].mean())
        with np.load(folder/'mass.npz') as mass:
            grams=mass['grams']
            excluded=[]
            if 'serving_id' in gt:
                ids=gt['serving_id']
                weights=mass['in_frame_g']
                for k,row in manifest['servings'].items():
                    if row['role']=='meal': continue
                    indices=row['ingredients']
                    name=('Other meal' if row['role']=='guest' else
                          ', '.join(dict.fromkeys(manifest['ingredients'][str(i)]['name'] for i in indices)))
                    excluded.append(dict(name=name,portion=row['totals']['grams'],
                        in_frame=float(weights[np.asarray(indices)-1].sum()),pixels=int((ids==int(k)).sum()),
                        color=colors[int(k)]))
            rows=[]
            energy=np.zeros(front.shape,'f')
            hidden=np.zeros((*front.shape,3),'f')
            for i,g in enumerate(grams):
                meta=manifest['ingredients'][str(i+1)]
                if not meta['target']: continue
                energy+=g*meta['per_100g']['protein_g']*.01
                covered=(front!=0)&(front!=i+1)
                hidden+=((g*covered)[...,None]*palette[i+1])
                rows.append([float(mass['in_frame_g'][i]),float(mass['behind_other_food_center_g'][i])])
            scale=front.size/260000.
            strength=hidden.max(-1)
            norm=hidden/np.maximum(1.e-10,strength[...,None])
            fields['Under food']=rgb(19+norm*233.*(1.-np.exp(-strength[...,None]*scale*7.5)))
            fields['Protein']=rgb(ramp(1.-np.exp(-energy*scale*1700.),
                                [(22,24,28),(133,67,83),(255,145,59),(255,243,184)]))
    if 'flow' in manifest:
        with np.load(folder/'flow.npz') as flow:
            colors=np.array([[10,11,12],[68,74,107],[238,111,73],[131,211,181],[246,206,130]])
            key='next' if 'next' in manifest['flow']['links'] else 'prev'
            codes=flow[key+'_status']
            fields['Sightlines']=rgb(colors[codes])
    return dict(view=manifest['view'],fields=fields,rows=rows,excluded=excluded,angle=m['elevation_deg'],
                focus=m['focus_m']*1000,coverage=returns,t=state.get('timestamp_s'),
                arrow=key if 'flow' in manifest else None)


def video(folders,fps,out):
    # Pass only bytes over stdin. No shell expansion of file paths.
    cmd=['ffmpeg','-hide_banner','-loglevel','error','-n','-f','image2pipe','-framerate',str(fps),
         '-vcodec','mjpeg','-i','pipe:0','-an','-vf','pad=ceil(iw/2)*2:ceil(ih/2)*2',
         '-c:v','libx264','-crf','13','-pix_fmt','yuv420p','-movflags','+faststart',str(out)]
    with subprocess.Popen(cmd,stdin=subprocess.PIPE) as job:
        for folder in folders: job.stdin.write((folder/'photo.jpg').read_bytes())
        job.stdin.close()
        if job.wait(): raise RuntimeError('Video export failed')


def read_set(root):
    folders=sorted((p.parent for p in root.glob('*/VALIDATED')),
                   key=lambda f:json.loads((f/'scene.json').read_text())['view'])
    if len(folders)<2: raise ValueError('Provide a group of adjacent validated views')
    records=[]
    for i,folder in enumerate(folders):
        verify(folder)
        label=json.loads((folder/'scene.json').read_text())
        if i:
            if records[-1]['view']+1!=label['view'] or records[-1]['layout']!=label['layout']:
                raise ValueError('Frame gap or changed meal')
            matched(folders[i-1],folder,False)
        records.append(label)
    return folders,records


def build(root,out,mp4=False,compare=None):
    folders,records=read_set(root)
    start=records[0]
    if compare:
        if mp4: raise ValueError('Use --mp4 on an individual clip')
        right,other=read_set(compare)
        if len(records)!=len(other): raise ValueError('Unequal frame counts')
        for a,b,f,g in zip(records,other,folders,right):
            if (a['layout'],b['layout'])!=('grouped','mixed') or a['view']!=b['view']:
                raise ValueError('Compare grouped against mixed at the same views')
            if ('flow' in a)!=('flow' in b): raise ValueError('Different flow passes')
            matched(f,g,False)
    seq=start['camera'].get('sequence')
    fps=seq['fps'] if seq else None
    if mp4 and not fps: raise ValueError('An independent camera set is not a movie')
    palette=np.array([[25,29,35]]+[
        [round(x*255) for x in colorsys.hsv_to_rgb((.079+.618034*i)%1,.57,.958)]
        for i in range(len(start['ingredients']))])
    food=[dict(name=e['name'],grams=e['nutrition']['grams'],protein=e['nutrition']['protein_g'],
               color=palette[int(k)].tolist()) for k,e in start['ingredients'].items() if e['target']]
    distances=np.array([m['camera']['distance_m'] for m in records])*1000
    near=max(30,int(distances.min())-81)
    far=int(distances.max())+150
    frames=[frame(folder,label,palette,near,far) for folder,label in zip(folders,records)]
    pair=[frame(folder,label,palette,near,far) for folder,label in zip(right,other)] if compare else None
    template=Path(__file__).with_name('motion_review.html').read_text()
    write(out,template,dict(frames=frames,pair=pair,food=food,fps=fps,near=near,far=far,seed=str(start['seed']),
                            totals=start['totals'],width=start['camera']['width'],height=start['camera']['height']))
    if mp4: video(folders,fps,out.with_suffix('.mp4'))
    print(f'Packed {len(frames)} frames at {out}')


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('folder',type=Path)
    p.add_argument('out',type=outside_repo)
    p.add_argument('--mp4',action='store_true')
    p.add_argument('--compare',type=Path,help='Matching mixed scene folder. Pass the grouped set first.')
    args=p.parse_args()
    if args.out.suffix!='.html': p.error('Use an .html destination')
    build(args.folder,args.out,args.mp4,args.compare)
