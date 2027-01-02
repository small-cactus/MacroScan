"""Cycles capture and independent pinhole truth for a handheld synthetic photo."""
from pathlib import Path
import argparse
import math
import json
import os
import sys
import shutil
import subprocess
import numpy as np
import bpy
from mathutils import Vector, Euler, Quaternion
from geometry import Scene, save_solids
import packing
from provenance import outside_repo,versions,seal
from room import kitchen, vessel
from interiors import SETTINGS, LIGHTS
from tabletop import CONTEXTS,furnish
from shaders import material_passes
from recipes import RECIPES
from catalog import OPTIONS
from optics import capture_profile
import device_light


def setup(seed, width, samples, gpu):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc=bpy.context.scene
    sc.render.engine='CYCLES'
    if gpu:
        p=bpy.context.preferences.addons['cycles'].preferences
        p.compute_device_type=gpu
        devices=p.get_devices_for_type(gpu)
        if not any(d.type==gpu for d in devices): raise RuntimeError("Requested GPU unavailable")
        for d in devices: d.use=d.type==gpu
        sc.cycles.device='GPU'
        # Limit peak GPU memory for supersampled mosaics and multi-pass truth.
        sc.cycles.use_auto_tile=True
        sc.cycles.tile_size=1024
    sc.world=bpy.data.worlds.new("ambient")
    sc.world.use_nodes=True
    sc.world.node_tree.nodes.get('Background').inputs[1].default_value=.16
    sc.cycles.samples=samples
    sc.cycles.seed=seed%2147483647
    # A glass of water can involve six interfaces before light reaches
    # the far side of the glass, in addition to the first diffuse bounce.
    sc.cycles.max_bounces=11
    sc.cycles.transmission_bounces=10
    sc.cycles.diffuse_bounces=3
    sc.cycles.use_denoising=True
    sc.cycles.sample_clamp_indirect=7
    sc.render.resolution_percentage=100
    sc.render.resolution_x=width
    sc.render.resolution_y=width*4//3
    sc.render.fps=30
    sc.render.image_settings.file_format='OPEN_EXR_MULTILAYER'
    sc.render.image_settings.color_depth='32'
    sc.render.image_settings.exr_codec='ZIP'
    sc.render.film_transparent=False
    return sc


def camera(sc, r, subject_z, vessel, width_mm, illuminant,sequence=None,*,seed=0,view=0,device_mode='off'):
    cam=bpy.data.cameras.new('phone')
    ob=bpy.data.objects.new('phone',cam)
    sc.collection.objects.link(ob)
    sc.camera=ob
    poses=None
    if sequence:
        from motion import sequence_camera
        settings,poses=sequence_camera(*sequence,vessel,width_mm,illuminant)
    else: settings=capture_profile(r,vessel,width_mm,illuminant)
    device_light.configure(settings,seed,view,illuminant,device_mode)
    angle,yaw=settings['angle'],settings['yaw']
    aim=Vector((*settings['aim_xy_m'],subject_z*.001))
    direction=Vector((math.sin(yaw)*math.cos(angle),-math.cos(yaw)*math.cos(angle),math.sin(angle)))
    pos=aim+float(settings['distance_m'])*direction
    cam.sensor_fit='VERTICAL'
    cam.sensor_height=settings['sensor_height_mm']
    cam.lens=settings['lens_mm']
    cam.clip_start=.012
    cam.dof.use_dof=True
    cam.dof.aperture_fstop=settings['aperture']
    cam.dof.focus_distance=settings['focus_m']
    cam.dof.aperture_blades=9
    exposure=settings['exposure_s']
    duration=exposure+settings['readout_s']
    sc.render.fps=24
    sc.render.use_motion_blur=True
    sc.render.motion_blur_shutter=duration*sc.render.fps
    sc.render.motion_blur_position='CENTER'
    sc.cycles.rolling_shutter_type='TOP'
    sc.cycles.rolling_shutter_duration=exposure/duration
    ob.rotation_mode='QUATERNION'
    velocity=Vector(settings['velocity_m_s'])
    angular=Vector(settings.get('angular_residual_rad_s',[0.,0.,0.]))
    tracking=1. if poses else r.uniform(.52,.92)
    trajectory=[]
    for frame in (0,1,2):
        t=(frame-1)/sc.render.fps
        if poses:
            sample=poses[frame]
            ob.location=Vector(sample['position_m'])+Vector((0.,0.,subject_z*.001))
            axis=ob.location-Vector((*sample['aim_xy_m'],subject_z*.001))
            ob.rotation_quaternion=axis.to_track_quat('Z','Y')@Euler((0,0,sample['roll'])).to_quaternion()
        else:
            ob.location=pos+t*velocity
            look=(pos+t*velocity*tracking-aim).to_track_quat('Z','Y')
            ob.rotation_quaternion=look@Euler((0,0,settings['roll'])).to_quaternion()@Euler(angular*t).to_quaternion()
        if trajectory and ob.rotation_quaternion.dot(Quaternion(trajectory[-1]['rotation_wxyz']))<0:
            ob.rotation_quaternion.negate()
        trajectory.append(dict(seconds=t,location_m=list(ob.location),rotation_wxyz=list(ob.rotation_quaternion)))
        for key in ('location','rotation_quaternion'): ob.keyframe_insert(data_path=key,frame=frame)
    # Avoid easing due to Blender's default Bezier handles.
    for curve in ob.animation_data.action.fcurves:
        for key in curve.keyframe_points: key.interpolation='LINEAR'
    sc.frame_set(1)
    w,h=sc.render.resolution_x,sc.render.resolution_y
    f=h*cam.lens/cam.sensor_height
    return dict(K=[[f,0,w*.5],[0,f,h*.5],[0,0,1]], width=w,height=h,
        cv_camera_to_world_m=(np.asarray(ob.matrix_world)@np.diag([1,-1,-1,1])).tolist(),
        tracking_fraction=tracking,shutter='top_to_bottom',trajectory=trajectory,
        elevation_deg=math.degrees(angle),**settings)


def render(sc, file):
    sc.render.filepath=str(file)
    bpy.ops.render.render(write_still=True)


def cook(seed,family,requested=None,layout='grouped',menu=None,setting=None,light=None,cut=None,serving=None,served=0):
    """Common construction path for camera runs and geometry-only audits."""
    scene=Scene(seed)
    scene.layout=layout
    scene.menu=menu
    scene.cut,scene.serving,scene.served=cut,serving,served
    recipe,kinds=RECIPES[family]
    suggested=str(scene.rng.choice(kinds))
    kind=requested or suggested
    if kind not in kinds: raise ValueError("Unsupported vessel")
    if family in OPTIONS:
        choices=OPTIONS[family]
        if menu and menu not in choices: raise ValueError(f'Choose one of {choices}')
        scene.menu=menu or str(np.random.default_rng([seed,4456]).choice(choices))
    elif menu and family!='grill': raise ValueError(f"No menu available for {family}")
    if layout=='mixed' and family!='salmon': raise ValueError("Layout not available for this recipe")
    lighting=kitchen(scene,seed,setting,light,hob=kind=='skillet')
    z=recipe(scene,vessel(scene,kind,family),kind)
    return scene,kind,z,lighting


def run(args,destinations):
    """Build the food once. Each view receives the exact same poses and shapes."""
    for dest in destinations:
        dest.mkdir(parents=True,exist_ok=False)
    dest=destinations[0]
    sc=setup(args.seed,args.width,args.samples,args.gpu)
    scene,kind,z,lighting=cook(args.seed,args.recipe,args.vessel,args.layout,args.menu,args.setting,args.light,
                                args.cut,args.serving,args.served)
    context=furnish(scene,args.seed,kind,args.recipe,args.context)
    diameter={'bowl':204*getattr(scene,'bowl_scale',1.),'plate':272,'board':334,'skillet':284}[kind]
    save_solids(scene,dest)
    if args.flow:
        from visibility import export_environment
        export_environment(dest)
    common=dict(generator=versions(),backend=args.gpu or 'CPU',solids="solids.npz",samples=args.samples,
        engine=bpy.app.version_string,seed=args.seed,recipe=args.recipe,vessel=kind,layout=args.layout,
        lighting=lighting,context=context,solver=getattr(scene,"solver",None),**scene.labels())
    (dest/'scene.json').write_text(json.dumps(common,allow_nan=False,indent=1))
    common['packing']=packing.report(dest)
    packing.gate(common,common['packing'])
    if scene.secondary:
        common['guest_packing']=packing.report(dest,guest=True)
        packing.gate(common,common['guest_packing'],guest=True)
    optics=[]
    for i,folder in enumerate(destinations):
        view=args.view+i
        cam=camera(sc,np.random.default_rng([args.seed,view,5001]),z,kind,
                   getattr(scene,"frame_width_mm",diameter),lighting['illuminant'],
                   (args.seed,args.sequence_fps,view) if args.sequence_fps else None,
                   seed=args.seed,view=view,device_mode=args.device_light)
        sc.camera.name=f'capture {view}'
        sc.camera.data.name=sc.camera.name
        optics.append(sc.camera)
        if i:
            shutil.copyfile(dest/'solids.npz',folder/'solids.npz')
            if args.flow: shutil.copyfile(dest/'environment.npz',folder/'environment.npz')
        label=dict(common,camera=cam,view=view)
        if args.photosites:
            # Each RGGB site sees its own ray bundle and rolling row time.
            sc.render.resolution_percentage=200
        def expose(name):
            if args.blend:
                sc.render.filepath='//'+name+'-'
                status=bpy.ops.wm.save_as_mainfile(filepath=str(folder/(name+'.blend')),compress=True,copy=True)
                if 'FINISHED' not in status: raise RuntimeError('Failed to write editable scene')
            render(sc,folder/('rgb.exr' if name=='scene' else 'flash.exr'))
        if args.blend: label['editable']='scene.blend'
        with device_light.mount(sc.camera,cam['rig']) as lamps:
            expose('scene')
            if cam['rig']['mode']=='flash':
                if args.blend: label['editable_pulse']='flash.blend'
                with device_light.pulse_only(sc,lamps,cam['rig']['pulse_s']):
                    expose('flash')
        (folder/'scene.json').write_text(json.dumps(label,allow_nan=False,indent=1))
        sc.render.resolution_percentage=100
    sc.render.use_motion_blur=False
    sc.cycles.rolling_shutter_type='NONE'
    sc.cycles.use_denoising=False
    sc.cycles.samples=1
    sc.cycles.max_bounces=0
    sc.cycles.pixel_filter_type='BOX'
    layer=sc.view_layers[0]
    layer.use_pass_z=layer.use_pass_normal=layer.use_pass_diffuse_color=layer.use_pass_object_index=True
    material_passes(layer)
    for cam,folder in zip(optics,destinations):
        sc.camera=cam
        sc.camera.data.dof.use_dof=False
        sc.render.resolution_x=args.width
        sc.render.resolution_y=args.width*4//3
        render(sc,folder/'truth.exr')
        # Sample the actual native grid's rays, not rounded RGB pixels.
        sc.render.resolution_x=192
        sc.render.resolution_y=256
        render(sc,folder/'native.exr')


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--out',required=True)
    p.add_argument('--recipe',choices=list(RECIPES),default="berries")
    p.add_argument('--menu',help='Grill, e.g. chicken,wedges,any or an option from '+str(OPTIONS))
    p.add_argument('--seed',type=int,default=10)
    p.add_argument('--flow',action='store_true',help='Add exact surface motion, geometric visibility and environment meshes')
    p.add_argument('--sequence-fps',type=int,default=0,help='Sample one handheld move at 1–60 frames/s')
    p.add_argument('--view',type=int,default=0)
    p.add_argument('--vessel')
    p.add_argument('--cut',choices=('rigatoni','penne','elbows'))
    p.add_argument('--serving',type=int,help='One-based pasta portion on a plate or in a bowl')
    p.add_argument('--served',type=int,default=0,help='Bowlfuls already removed from a skillet')
    p.add_argument('--context',choices=CONTEXTS)
    p.add_argument('--setting',choices=SETTINGS)
    p.add_argument('--light',choices=LIGHTS)
    p.add_argument('--device-light',choices=device_light.MODES,default='auto')
    p.add_argument('--layout',choices=['grouped','mixed'],default='grouped')
    p.add_argument('--width',type=int,default=768)
    p.add_argument('--samples',type=int,default=16)
    p.add_argument('--photosites',action='store_true')
    p.add_argument('--blend',action='store_true',help='Keep an editable, compressed Cycles scene per view')
    p.add_argument('--gpu',default=os.environ.get('CYCLES_DEVICE',''))
    p.add_argument('--count',type=int,default=1)
    p.add_argument('--views',type=int,default=1)
    args=p.parse_args()
    if (args.cut or args.serving is not None or args.served) and args.recipe!='pasta':
        p.error('Cut and serving options require pasta')
    if args.menu and args.recipe not in ('grill',*OPTIONS): p.error(f'No menu for {args.recipe}')
    if args.width<96 or args.width%3 or min(args.samples,args.views,args.count)<1: p.error("Positive counts and 3:4 frame required")
    if args.flow and args.views<2: p.error('--flow requires at least two views')
    if not 0<=args.sequence_fps<=60: p.error('Sequence rate must be in [1,60], or 0 for independent views')
    if min(args.seed,args.view)<0: p.error('Nonnegative seed and view required')
    seed0, view0, root=args.seed,args.view,outside_repo(args.out)
    for index in range(args.count):
        args.seed=seed0+index
        destinations=[root] if args.views==args.count==1 else [
            outside_repo(root/f"{args.seed:09d}_v{view:03d}") for view in range(view0,view0+args.views)]
        run(args,destinations)
        for folder in destinations:
            subprocess.run([sys.executable,str(Path(__file__).with_name("sensor.py")),str(folder)],check=True)
        if args.flow:
            import flow
            flow.build(destinations)
        for folder in destinations:
            subprocess.run([sys.executable,str(Path(__file__).with_name("validate.py")),str(folder)],check=True)
            seal(folder)
