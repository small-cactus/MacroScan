"""Dense, bidirectional pinhole motion and geometric occlusion.

Every input is a labeled frame of one static scene. Flow uses continuous
image coordinates. Visibility is a segment query at the projected endpoint,
not a comparison to the nearest sample of the second depth raster.
"""
import json
from pathlib import Path
import numpy as np

from visibility import reconstruct
from sensor import rays


CODES={'missing':0,'outside':1,'occluded':2,'visible':3,'ambiguous':4}
FIELDS=('width','height','K','cv_camera_to_world_m')
TOLERANCE_MM=.025


def lift(camera,z_mm):
    pose=np.array(camera['cv_camera_to_world_m'])
    return (rays(camera)@pose[:3,:3].T)*(z_mm[...,None]*.001)+pose[:3,3]


def project(camera,world):
    pose=np.array(camera['cv_camera_to_world_m'])
    local=(world-pose[:3,3])@np.linalg.inv(pose[:3,:3]).T
    h=local@np.asarray(camera['K']).T
    return h[...,:2]/np.maximum(h[...,2:],1.e-9),local[...,2]


def trace(origin,dest,z_mm,tree,world=None):
    if world is None: world=lift(origin,z_mm)
    uv,d=project(dest,world)
    valid=z_mm>0
    frustum=valid&(d>=.012)&(d<=10.)&(uv[...,0]>=0.)&(uv[...,0]<dest['width'])
    frustum&=(uv[...,1]>=0.)&(uv[...,1]<dest['height'])
    source=np.array(dest['cv_camera_to_world_m'])[:3,3]
    ratio,ids=tree.first(source,world[frustum],.012/d[frustum])
    diff_mm=(1.-ratio)*d[frustum]*1000.
    state=np.where(valid,CODES['outside'],CODES['missing']).astype(np.uint8)
    st=np.full(len(ids),CODES['ambiguous'],dtype=np.uint8)
    st[(ids!=0)&(diff_mm>TOLERANCE_MM)]=CODES['occluded']
    st[(ids!=0)&(np.abs(diff_mm)<=TOLERANCE_MM)]=CODES['visible']
    state[frustum]=st
    center=np.indices(d.shape)[::-1].transpose(1,2,0)+.5
    delta=np.zeros((*d.shape,2),dtype='f')
    delta[frustum]=(uv-center)[frustum]
    depth=np.zeros(d.shape,dtype='f')
    depth[frustum]=d[frustum]*1000.
    first=np.zeros(d.shape,dtype='f')
    first[frustum]=ratio*d[frustum]*1000.
    obj=np.zeros(d.shape,dtype=np.uint16)
    obj[frustum]=ids
    return dict(status=state,delta_px=delta,point_z_mm=depth,first_z_mm=first,first_object_id=obj)


def build(folders):
    labels=[json.loads((path/'scene.json').read_text()) for path in folders]
    if len(folders)<2: raise ValueError('Optical flow needs more than one camera')
    with reconstruct(folders[0],labels[0]) as tree:
        for i,(folder,label) in enumerate(zip(folders,labels)):
            links={}
            data={}
            with np.load(folder/'ground_truth.npz') as g:
                z=g['z_mm']
                meal=g['target']
                obj=g['object_id']
                world=g['position_world_m']
            # Preserve actual shader contact points near grazing edges.
            # Lifting from float depth loses enough precision to change
            # which side of a thin ingredient the camera sees.
            camera=label['camera']
            own=trace(camera,camera,z,tree,world)
            ok=(own['status']==CODES['visible'])&(own['first_object_id']==obj)
            self_rate=float(np.mean(ok[meal])) if meal.any() else 1.
            if self_rate<.996: raise ValueError(f'Visibility camera registration failed {self_rate}')
            del own
            data['source_consistent']=ok
            for key,other in [('prev',i-1),('next',i+1)]:
                if not 0<=other<len(folders): continue
                target=labels[other]
                to=target['camera']
                result=trace(camera,to,z,tree,world)
                result['status'][(~ok)&(result['status']>=2)]=CODES['ambiguous']
                record=dict(view=target['view'],**{name:to[name] for name in FIELDS})
                record['count']={k:int(np.sum(result['status']==code)) for k,code in CODES.items()}
                if 'sequence' in to:
                    record['interval_s']=to['sequence']['timestamp_s']-camera['sequence']['timestamp_s']
                links[key]=record
                data.update({key+'_'+name:value for name,value in result.items()})
            np.savez_compressed(folder/'flow.npz',**data)
            label['flow']=dict(method='world_segment_v1',source='position_world_m',codes=CODES,reference='central pinhole',
                               self_hit_rate=self_rate,tolerance_mm=TOLERANCE_MM,links=links,
                               environment='environment.npz')
            (folder/'scene.json').write_text(json.dumps(label,allow_nan=False,indent=1))


def validate(folder,label):
    flow=label['flow']
    links=flow['links']
    if (not links or set(links)-{'prev','next'} or flow['method']!='world_segment_v1'
            or flow['codes']!=CODES or flow['source']!='position_world_m'
            or flow['tolerance_mm']!=TOLERANCE_MM or not .996<=flow['self_hit_rate']<=1.
            or not (Path(folder)/'environment.npz').is_file()):
        raise ValueError('Invalid flow metadata')
    camera=label['camera']
    with np.load(Path(folder)/'ground_truth.npz') as g:
        z=g['z_mm']
        valid=z>0
        target=g['target']
        world=lift(camera,z)
    center=np.indices(z.shape)[::-1].transpose(1,2,0)+.5
    with np.load(Path(folder)/'flow.npz') as data:
        ok=data['source_consistent']
        if ok.shape!=z.shape or ok.dtype!=np.bool_: raise ValueError('Visibility source mask')
        if target.any(): np.testing.assert_allclose(ok[target].mean(),flow['self_hit_rate'])
        for key,other in links.items():
            if other['view']!=label['view']+(-1 if key=='prev' else 1):
                raise ValueError('Wrong adjacent frame')
            if 'sequence' in camera:
                np.testing.assert_allclose(other['interval_s'],(other['view']-label['view'])/camera['sequence']['fps'])
            def channel(name): return data[key+'_'+name]
            st,uv=channel('status'),channel('delta_px')
            first,point=channel('first_z_mm'),channel('point_z_mm')
            ids=channel('first_object_id')
            if (st.shape!=z.shape or st.dtype!=np.uint8 or ids.shape!=z.shape or ids.dtype!=np.uint16
                    or uv.shape!=(*z.shape,2) or point.shape!=z.shape or first.shape!=z.shape
                    or not np.isfinite(uv).all() or not np.isfinite(first).all() or not np.isfinite(point).all()
                    or not np.array_equal(st!=0,valid) or st.max()>4):
                raise ValueError('Bad flow grid')
            counts={k:int(np.sum(st==code)) for k,code in CODES.items()}
            if other['count']!=counts: raise ValueError('Pixel inventory mismatch')
            visible=st==CODES['visible']
            blocked=st==CODES['occluded']
            traced=st>=2
            if (not set(np.unique(ids))<={0,*map(int,label['parts']),*label['background'].values()}
                    or np.any(first<0.) or np.any(point[traced]<11.999)
                    or np.any((~ok)&(blocked|visible)) or np.any(first[blocked]>point[blocked]-TOLERANCE_MM+.002)
                    or np.any(abs(first[visible]-point[visible])>TOLERANCE_MM+.002)
                    or np.any(ids[visible|blocked]==0) or np.any(uv[~traced]!=0)
                    or np.any(point[~traced]!=0) or np.any(first[~traced]!=0)):
                raise ValueError('Visibility classification mismatch')
            # Reconstruct renderer positions from the independently traced
            # axial depth and calibration. Check all target hits.
            dest,depth=project(other,world[target])
            mask=traced[target]
            np.testing.assert_allclose((center+uv)[target][mask],dest[mask],atol=.035,rtol=2.e-5)
            np.testing.assert_allclose(point[target][mask],depth[mask]*1000,atol=.03,rtol=.00006)
            if np.any((~mask)&(depth>.0121)&(depth<9.99)&(dest[:,0]>.06)&(dest[:,1]>.06)
                      &(dest[:,0]<other['width']-.06)&(dest[:,1]<other['height']-.06)):
                raise ValueError('In-frame point dropped')
