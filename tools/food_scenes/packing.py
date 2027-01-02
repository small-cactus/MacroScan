"""Measure voids and common space independently from the camera and placer."""
import ctypes
from functools import lru_cache
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import numpy as np


@lru_cache(maxsize=1)
def kernel():
    with TemporaryDirectory() as tmp:
        so=Path(tmp)/'packing.so'
        subprocess.run([os.environ.get('CXX','c++'),'-O3','-std=c++17','-shared','-fPIC',
                        str(Path(__file__).with_name('bed_columns.cpp')),'-o',str(so)],check=True)
        fn=ctypes.CDLL(str(so)).columns
        def arr(t,nd):
            return np.ctypeslib.ndpointer(t,ndim=nd,flags=('C_CONTIGUOUS','ALIGNED'))
        pts=arr(np.float64,2)
        idx=arr(np.int32,1)
        integer=ctypes.c_int
        fn.argtypes=[pts,arr(np.int32,2),integer,idx,idx,idx,integer,integer,
                     ctypes.c_double,pts,pts,arr(np.float64,1),pts,pts,integer,ctypes.c_double]
        fn.restype=integer
        return fn


@lru_cache(maxsize=1)
def triangle_kernel():
    with TemporaryDirectory() as tmp:
        so=Path(tmp)/'hull.so'
        subprocess.run([os.environ.get('CXX','c++'),'-O3','-std=c++17','-shared','-fPIC',
                        str(Path(__file__).with_name('contact_hull.cpp')),'-o',str(so)],check=True)
        fn=ctypes.CDLL(str(so)).contacts
        def arr(t,nd):
            return np.ctypeslib.ndpointer(t,ndim=nd,flags=('C_CONTIGUOUS','ALIGNED'))
        real=arr(np.float64,2)
        idx=arr(np.int32,1)
        integer=ctypes.c_int
        fn.argtypes=[real,arr(np.int32,2),integer,idx,arr(np.float64,1),idx,integer,ctypes.c_double,real]
        fn.restype=integer
        return fn


def contact_polygons(points,tri,ids,owner,rho,chosen):
    """Density-weighted center, vertex count and signed support hull margin."""
    selected=np.zeros(len(owner),np.int32)
    if (not np.isfinite(rho).all() or any(k<=0 or k>=len(owner) or owner[k]!=k or rho[k]<=0 for k in chosen)):
        raise ValueError('Invalid support check')
    selected[list(chosen)]=1
    result=np.zeros((len(owner),4))
    status=triangle_kernel()(points,tri,len(tri),owner[ids],rho[ids],selected,len(selected),.8,result)
    if status: raise ValueError('Failed to resolve contact hulls, status '+str(status))
    return result


def sample(parts,step=.32,*,balance=False,bonded=None,density=None,contact_ids=None):
    """Iterate (part, ingredient, world vertices mm, triangles), with support first."""
    verts,faces,ids=[],[],[]
    ingredients={}
    count=0
    for key,food,v,f in parts:
        v=np.asarray(v,dtype=np.float64)
        f=np.asarray(f,dtype=np.int32)
        if (v.ndim!=2 or f.ndim!=2 or v.shape[1]!=3 or f.shape[1]!=3 or not len(v) or not len(f)
                or not np.isfinite(v).all() or f.min()<0 or f.max()>=len(v)):
            raise ValueError('Invalid audit mesh')
        if not 0<=key<30000 or not 0<=food<1024 or key in ingredients or (key==0)!=(food==0):
            raise ValueError('Invalid support or part ID')
        ingredients[int(key)]=int(food)
        verts.append(v)
        faces.append(f+count)
        ids.append(np.full(len(f),key,dtype=np.int32))
        count+=len(v)
    if 0 not in ingredients or len(ingredients)<2:
        raise ValueError('Include both support and food geometry')
    points=np.ascontiguousarray(np.concatenate(verts))
    tri=np.ascontiguousarray(np.concatenate(faces),dtype=np.int32)
    extent=np.abs(points[:,:2]).max()
    if extent>420. or not .125<=step<=1.:
        raise ValueError('Geometry outside packing audit domain')
    n=int(np.ceil(extent/step)+2)*2
    if n>3200: raise ValueError('Audit grid exceeds memory bound')
    lookup=np.zeros(max(ingredients)+1,dtype=np.int32)
    for k,v in ingredients.items(): lookup[k]=v
    rows=np.zeros((len(lookup),4))
    rows[:,1]=np.inf
    pairs=np.zeros((int(lookup.max())+1,)*2)
    stats=np.zeros(2)
    angles=np.arange(32)*np.pi/16
    axes=np.column_stack((np.cos(angles),np.sin(angles)))
    bearing=np.zeros((len(lookup),3+len(axes)))
    bearing[:,3:]=-np.inf
    owner=np.arange(len(lookup),dtype=np.int32)
    for shell,core in (bonded or {}).items():
        if not (shell and core and shell in ingredients and core in ingredients and core not in bonded):
            raise ValueError('Bad bond between solids')
        owner[shell]=core
    ids=np.concatenate(ids)
    result=kernel()(points,tri,len(tri),ids,owner,lookup,len(pairs),n,step,rows,pairs,stats,
                    bearing,axes,len(axes),.8)
    if result: raise ValueError('Unbalanced solid ray event, status '+str(result))
    if bonded: rows[:,1]=rows[owner,1]
    if balance:
        # Worst separating plane through the projected load-bearing points.
        # Positive extends past the centroid. Negative indicates overhang.
        rho=np.array([(density[food] if density else 1.) if food else 0. for food in lookup],float)
        if not np.isfinite(rho).all() or (rho[lookup>0]<=0).any() or (bonded and not density):
            raise ValueError('Invalid density for contact audit')
        if bonded:
            masses=np.bincount(owner,rows[:,0]*rho,minlength=len(owner))
            xy=np.array([np.bincount(owner,m*rho,minlength=len(owner)) for m in bearing[:,:2].T]).T
            center=xy/np.maximum(masses[:,None],1.e-20)
        else:
            center=bearing[:,:2]/np.maximum(rows[:,0:1],1.e-20)
        margin=(bearing[:,3:]-center@axes.T).min(axis=1)
        values=rows,pairs,stats,margin[owner],bearing[owner,2]
        if contact_ids is not None:
            return (*values,contact_polygons(points,tri,ids,owner,rho,contact_ids))
        return values
    return rows,pairs,stats


def group(label,guest=False):
    if guest:
        keys=label['context']['props']['guest']['ingredients']
        entries={int(k):v for k,v in label['ingredients'].items()}
        if not keys or any(entries[k]['target'] for k in keys):
            raise ValueError('Missing or mislabeled neighboring meal')
        return set(keys)
    return {int(k) for k,v in label['ingredients'].items() if v['target']}


def world(solids,label,guest=False):
    """Audit each serving on its own substrate and local contact lattice."""
    mask=group(label,guest)
    support='guest' if guest else 'support'
    offset=np.zeros(3)
    if guest:
        slot=label['context']['props']['guest']
        offset[:2]=[slot['x'],slot['y']]
    yield 0,0,solids[support+'_vertices_m'].astype(float)*1000.-offset,solids[support+'_triangles']
    names=solids['names'].tolist()
    points=solids['vertices_m'].astype(float)
    faces=solids['triangles']
    vo,to=solids['vertex_offsets'],solids['triangle_offsets']
    meshes={name:(points[vo[i]:vo[i+1]],faces[to[i]:to[i+1]]) for i,name in enumerate(names)}
    for pose,key in zip(solids['local_to_world_m'],solids['part_id']):
        part=label['parts'][str(key)]
        food=part['ingredient']
        if food not in mask: continue
        v,f=meshes[part['mesh']]
        yield int(key),food,(v@pose[:3,:3].T+pose[:3,3])*1000.-offset,f


def report(path,step=.32,guest=False):
    root=Path(path)
    label=json.loads((root/'scene.json').read_text())
    bonded={}
    if not guest and label.get('recipe')=='pasta':
        bonded={item['coat']:item['core'] for item in label['solver']['units']}
    if not guest and label.get('recipe')=='salad':
        bonded={item['coat']:item['leaf'] for item in label['solver']['dressing']['patches']}
    density={int(k):v['density_g_cc'] for k,v in label['ingredients'].items()}
    mask=group(label,guest)
    target=[int(k) for k,p in label['parts'].items() if p['ingredient'] in mask]
    volume=np.array([label['parts'][str(k)]['volume_cc'] for k in target])
    body={}
    for k in target:
        i=bonded.get(k,k)
        body[i]=body.get(i,0.)+label['parts'][str(k)]['volume_cc']
    large=[k for k in body if body[k]>.25]
    with np.load(root/'solids.npz') as solids:
        rows,pairs,stats,margin,area,support=sample(world(solids,label,guest),step,balance=True,
                                            bonded=bonded,density=density,contact_ids=large)
    sampled=rows[:,0].sum()
    if sampled<=0: raise ValueError('No measurable food on the support')
    def details(k):
        p=label['parts'][str(k)]
        return dict(part=k,mesh=p['mesh'],cc=p['volume_cc'],gap_mm=float(rows[k,1]) if np.isfinite(rows[k,1]) else None,
                    balance_mm=float(margin[k]) if np.isfinite(margin[k]) else None,support_mm2=area[k],
                    contact_overlap_cc=rows[k,2]*.001,inside_vessel_cc=rows[k,3]*.001)
    gaps=[k for k in target if rows[k,1]>1. and label['parts'][str(k)]['volume_cc']>.025]
    gaps.sort(key=lambda k:-label['parts'][str(k)]['volume_cc'])
    collisions=[k for k in target if rows[k,2]+rows[k,3]>.1]
    collisions.sort(key=lambda k:-rows[k,2]-rows[k,3])
    tips=sorted((k for k in large if support[k,3]<-1.),key=lambda k:support[k,3])
    grid=sorted((k for k in large if margin[k]<-1.),key=lambda k:margin[k])
    def load(k):
        value=support[k,3]
        return dict(details(k),grid_balance_mm=float(margin[k]) if np.isfinite(margin[k]) else None,
                    balance_mm=float(value) if np.isfinite(value) else None,
                    load_center_mm=support[k,:2].tolist(),hull_vertices=int(support[k,2]))
    disagreements=sorted(set(tips)^set(grid))
    balance=dict(test='contact_polygons_v2',tolerance_mm=.8,margin_threshold_mm=-1.,
                 pieces=len(large),overhangs=len(tips),largest=[load(k) for k in tips[:10]],
                 overhang_cc=sum(body[k] for k in tips),bonds=len(bonded),
                 grid=dict(overhangs=len(grid),directions=32,disagreements=len(disagreements),
                           examples=[load(k) for k in disagreements[:10]]))
    return dict(balance=balance,method='orthographic_columns_v1',step_mm=step,parts=len(target),
        sampled_cc=sampled*.001,exact_cc=volume.sum(),union_cc=stats[0]*.001,
        relative_volume_error=abs(sampled*.001/volume.sum()-1.),
        shared_fraction=max(0.,(sampled-stats[0])/sampled),inside_vessel_fraction=stats[1]/sampled,
        pair_intersections_cc={f'{i},{j}':pairs[i,j]*.001 for i,j in zip(*np.where(pairs>0.))},
        large_gaps=len(gaps),gap_cc=sum(label['parts'][str(k)]['volume_cc'] for k in gaps),
        largest_gaps=[details(k) for k in gaps[:10]],largest_contacts=[details(k) for k in collisions[:10]])


def gate(label,qa,guest=False):
    """Reject gross collisions or levitation. Small soft contacts are retained."""
    mask=group(label,guest)
    target=[v for k,v in label['ingredients'].items() if int(k) in mask]
    exact=sum(i['volume_cc'] for i in target)
    n=sum(i['count'] for i in target)
    if (qa['method']!='orthographic_columns_v1' or qa['parts']!=n or
            abs(qa['exact_cc']-exact)>1.e-7 or not .125<=qa['step_mm']<=.32):
        raise ValueError('Wrong support audit')
    if not np.isfinite([qa[k] for k in ('exact_cc','sampled_cc','union_cc','gap_cc')]).all():
        raise ValueError('Missing physical audit')
    sampled=qa['sampled_cc']
    if not sampled>0. or qa['gap_cc']<0. or qa['gap_cc']>exact*.01:
        raise ValueError('Excessive unsupported food volume')
    if not (0.<=qa['relative_volume_error']<=.0025 and
            0.<=qa['shared_fraction']<=.003 and
            0.<=qa['inside_vessel_fraction']<=.0015):
        raise ValueError('Excessive common space or volume integration error')
    np.testing.assert_allclose(qa['shared_fraction'],1.-qa['union_cc']/sampled,atol=1.e-9)
    np.testing.assert_allclose(qa['relative_volume_error'],abs(1.-sampled/exact),atol=1.e-9)


if __name__=='__main__':
    import argparse
    p=argparse.ArgumentParser()
    p.add_argument('roots',nargs='+',type=Path)
    p.add_argument('--step',type=float,default=.32)
    p.add_argument('--guest',action='store_true')
    args=p.parse_args()
    for root in args.roots: print(root,json.dumps(report(root,args.step,args.guest),indent=1,allow_nan=False))
