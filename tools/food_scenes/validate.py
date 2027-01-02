"""Independent invariants. Never silently accept a misregistered or incomplete training sample."""
import json
from pathlib import Path
from collections import defaultdict
import numpy as np
from PIL import Image
from sensor import rays

TABLE={row[0]:row[1:] for row in json.loads(
    (Path(__file__).resolve().parents[2]/'service/sr.json').read_text())}
NAMES=('kcal','protein_g','carbs_g','fat_g','fiber_g','sodium_mg')


def require(ok, message):
    if not ok: raise ValueError(message)


def validate(path):
    folder=Path(path)
    label=json.loads((folder/'scene.json').read_text())
    cam=label['camera']
    w,h=cam['width'],cam['height']
    with Image.open(folder/'photo.jpg') as img:
        require(img.size==(w,h),'photo shape')
        img.verify()
    if label['isp'].get('mosaic')=='RGGB':
        with np.load(folder/'sensor.npz') as raw:
            bayer=raw['bayer12']
            require(bayer.shape==(2*h,2*w) and bayer.dtype==np.uint16 and bayer.max()<4096,"invalid sensor")
    mass=defaultdict(float)
    count=defaultdict(int)
    for p in label['parts'].values():
        key=str(p['ingredient'])
        require(key in label['ingredients'] and p['volume_cc']>0,'part')
        mass[key]+=p['volume_cc']*label['ingredients'][key]['density_g_cc']
        count[key]+=1
    totals=np.zeros(7)
    for key,info in label['ingredients'].items():
        desc,*per100=TABLE[info['fdc_id']]
        require(desc==info['food'] and count[key]==info['count']>0,'identity or count')
        amounts=np.array([100,*per100])*mass[key]*.01
        np.testing.assert_allclose(amounts,[info['nutrition'][i] for i in ('grams',*NAMES)],rtol=1e-9)
        if info['target']: totals+=amounts
    np.testing.assert_allclose(totals,[label['totals'][i] for i in ('grams',*NAMES)],rtol=1e-9)
    with np.load(folder/'ground_truth.npz') as gt, np.load(folder/'depth.npz') as depth:
        if 'trajectory' in cam:
            for key in ['roughness','metallic','coat','base_color']:
                field=gt[key]
                require(field.shape[:2]==(h,w) and np.isfinite(field).all() and field.min()>=-1e-5 and field.max()<=1.00001,'bad '+key)
        ids=gt['object_id']
        require(ids.shape==(h,w),'object index')
        require(set(np.unique(ids)) <= {0,*map(int,label['parts']),*label['background'].values()},'unknown object')
        z=gt['z_mm']
        require(z.shape==(h,w) and np.isfinite(z).all() and z.min()>=0,'Z')
        require(np.all(z[gt['target']]>0),'hole inside target')
        target_area=gt['target'].mean()
        require(.025<target_area<.93,'framing')
        counter=ids==label['background']['counter']
        pose=np.array(cam['cv_camera_to_world_m'])
        np.testing.assert_allclose(pose[:3,:3].T@pose[:3,:3],np.eye(3),atol=1e-5)
        # Reproject onto the known plane, excluding the bevel at the far edges.
        truth=rays(cam)
        world_z=(truth@pose[2,:3])*z+pose[2,3]*1000
        error=float(np.median(np.abs(world_z[counter]))) if counter.any() else None
        if error is not None: require(error<.04,'bad pinhole convention')
        require(depth['clean_mm'].shape==depth['sensor_mm'].shape==(256,192),'depth grid')
        require(set(np.unique(depth['confidence'])) <= {0,1,2},'confidence')
        require(np.array_equal(np.isfinite(depth['sensor_mm']),depth['valid']),'invalid pixels')
        np.testing.assert_allclose(np.diag([w/192,h/256,1])@depth['K'],cam['K'])
        ing=gt['ingredient_id']
        targets={int(k) for k,v in label['ingredients'].items() if v['target']}
        require(np.array_equal(gt['target'],np.isin(ing,list(targets))),'target mask')
        for k,info in label['ingredients'].items():
            np.testing.assert_allclose(gt['kcal_per_g'][ing==int(k)],info['per_100g']['kcal']/100,rtol=1e-6)
        return dict(target_fraction=float(target_area),counter_median_error_mm=error,
                    valid_depth_fraction=float(depth['valid'].mean()),target_grams=float(totals[0]))


if __name__=='__main__':
    import sys
    for arg in sys.argv[1:]: print(arg,validate(arg))
