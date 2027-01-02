"""Offline integration exercise. Only opens the new scene files it generates."""
import argparse
from pathlib import Path
import json
import subprocess
import sys
from tempfile import TemporaryDirectory
import numpy as np

from check_pairs import matched
from provenance import HERE,verify
from validate import validate


def inspect(root):
    import bpy
    verify(root)
    data=json.loads((root/'scene.json').read_text())
    bpy.ops.wm.open_mainfile(filepath=str(root/'scene.blend'),load_ui=False,use_scripts=False)
    scene=bpy.context.scene
    scene.frame_set(1)
    cam=scene.camera
    matrix=np.asarray(cam.matrix_world)@np.diag([1,-1,-1,1])
    if (not scene.render.use_motion_blur or not cam.data.dof.use_dof or
            scene.cycles.rolling_shutter_type!='TOP'):
        raise ValueError('Missing archived camera setting')
    np.testing.assert_allclose(matrix,data['camera']['cv_camera_to_world_m'],atol=1.e-6)
    objects={ob.pass_index:ob for ob in scene.objects if 0<ob.pass_index<30000}
    if set(objects)!=set(map(int,data['parts'])): raise ValueError('Part ID mismatch')
    for k,ob in objects.items():
        label=data['ingredients'][str(ob['ingredient_id'])]
        if (ob['ingredient_id']!=data['parts'][str(k)]['ingredient'] or
                ob['fdc_id']!=(label['fdc_id'] or 0) or ob['target']!=label['target']):
            raise ValueError('Ingredient mismatch')
        if label.get('recipe') and list(ob['recipe_fdc_ids'])!=[p['fdc_id'] for p in label['recipe']['components']]:
            raise ValueError('Mixture source mismatch')
    grams=sum(ob['grams'] for ob in objects.values() if ob['target'])
    np.testing.assert_allclose(grams,data['totals']['grams'])
    print('Verified',cam.name,len(objects),'objects',round(grams,4),'g')
    rig=data['camera']['rig']
    def check_lamps(pulse):
        sc=bpy.context.scene
        lamps=[ob for ob in sc.objects if 'diode' in ob]
        assert len(lamps)==2
        for ob in lamps:
            spec=rig['emitters'][ob['diode']]
            assert ob.parent==sc.camera and ob.hide_render==(not pulse and rig['mode']!='torch')
            np.testing.assert_allclose(np.array(ob.location)*1000,spec['offset_mm'],atol=1e-5)
            np.testing.assert_allclose(ob.data.energy,spec['peak_watts'])
        if pulse:
            assert sc.cycles.rolling_shutter_type=='NONE' and sc.render.use_motion_blur
            np.testing.assert_allclose(sc.render.motion_blur_shutter/sc.render.fps,rig['pulse_s'])
            assert all(ob.hide_render for ob in sc.objects if ob.type=='LIGHT' and 'diode' not in ob)
            assert sc.world.node_tree.nodes['Background'].inputs['Strength'].default_value==0.
    check_lamps(False)
    if rig['mode']=='flash':
        bpy.ops.wm.open_mainfile(filepath=str(root/'flash.blend'),load_ui=False,use_scripts=False)
        check_lamps(True)


def run(gpu,recipe='berries',seed=578,menu=None,sequence_fps=0,device_light='auto'):
    with TemporaryDirectory() as tmp:
        root=Path(tmp)
        cmd=[sys.executable,str(HERE/'render.py'),'--recipe',recipe,'--seed',str(seed),*(['--menu',menu] if menu else []),
             '--device-light',device_light,'--sequence-fps',str(sequence_fps),'--width','144','--samples','2','--photosites','--gpu',gpu]
        subprocess.run(cmd+['--views','2','--out',str(root/'pair'),'--blend'],stdout=subprocess.DEVNULL,check=True)
        left,right=sorted((root/'pair').iterdir())
        matched(left,right)
        # Regenerate view 1 independently. The solver cannot read a previous
        # camera's transforms or consume its random-number stream.
        single=root/'single'
        subprocess.run(cmd+['--view','1','--out',str(single)],stdout=subprocess.DEVNULL,check=True)
        matched(right,single)
        for name,keys in [('ground_truth',('object_id','ingredient_id','z_mm','normal_face_world')),
                          ('depth',('clean_mm','confidence')),('mass',('grams',))]:
            with np.load(right/(name+'.npz')) as a,np.load(single/(name+'.npz')) as b:
                for key in keys: np.testing.assert_allclose(a[key],b[key],atol=2.e-5)
        for folder in (left,right):
            validate(folder)
            inspect(folder)


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--gpu',default='')
    p.add_argument('--recipe',default='berries')
    p.add_argument('--seed',type=int,default=578)
    p.add_argument('--menu')
    p.add_argument('--sequence-fps',type=int,default=0)
    p.add_argument('--device-light',default='auto')
    run(**vars(p.parse_args()))
