"""Self-contained offline portion inspector. No web requests or analytics."""
import argparse
import base64
import json
from pathlib import Path
import zlib

import numpy as np

from motion_review import read_set
from provenance import outside_repo,verify
from review import write


def packed(arr,kind):
    """Little-endian, byte-shuffled for more compact embedded strings."""
    a=np.ascontiguousarray(arr,dtype=kind)
    buf=a.view('u1').reshape(-1,a.dtype.itemsize).T.tobytes()
    return base64.b64encode(zlib.compress(buf,6)).decode('ascii')


def frame(folder,label):
    with np.load(folder/'mass.npz') as m, np.load(folder/'ground_truth.npz') as gt:
        if label['mass'].get('parts')!='row_major_sparse_v1':
            raise ValueError('This capture predates individual piece mass labels')
        if int(m['part_offsets'][-1])>=2**32:
            raise ValueError('Too many entries for this viewer')
        return dict(angle=label['camera']['elevation_deg'],view=label['view'],
            image='data:image/jpeg;base64,'+base64.b64encode((folder/'photo.jpg').read_bytes()).decode('ascii'),
            obj=packed(gt['object_id'],'<u2'),pixels=packed(np.diff(m['part_pixels'],prepend=0),'<i4'),
            ptr=packed(m['part_offsets'],'<u4'),g=packed(m['part_grams'],'<f4'),
            frontCount=m['part_visible_pixels'].tolist(),inside=m['part_in_frame_g'].tolist())


def build(folder,dest):
    if (folder/'scene.json').exists():
        verify(folder)
        folders,records=[folder],[json.loads((folder/'scene.json').read_text())]
    else:
        folders,records=read_set(folder)
    label=records[0]
    # Part IDs must refer to the very same solids across views.
    if any(any(r['camera'][k]!=label['camera'][k] for k in ('width','height')) or
           r['parts']!=label['parts'] for r in records):
        raise ValueError('Mismatched captures')
    items=[label['ingredients'][str(i+1)] for i in range(len(label['ingredients']))]
    parts=[label['parts'][str(i+1)] for i in range(len(label['parts']))]
    frames=[frame(p,r) for p,r in zip(folders,records)]
    here=Path(__file__).parent
    template=(here/'portion_review.html').read_text().replace('/* MATH */',(here/'portion_math.js').read_text())
    dest.parent.mkdir(parents=True,exist_ok=True)
    write(dest,template,dict(items=items,portions=label.get('portions',[]),seed=str(label['seed']),recipe=label['recipe'],frames=frames,
              width=label['camera']['width'],height=label['camera']['height'],
              key=[p['ingredient']-1 for p in parts],
              total=[p['volume_cc']*items[p['ingredient']-1]['density_g_cc'] for p in parts]))
    print('Packed',len(parts),'parts in',len(frames),'views at',dest)


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('folder',type=Path)
    p.add_argument('out',type=outside_repo)
    args=p.parse_args()
    if args.out.suffix!='.html': p.error('Use an .html destination')
    build(args.folder,args.out)
