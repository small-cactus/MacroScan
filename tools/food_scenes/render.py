"""Cycles capture and independent pinhole truth for a handheld synthetic photo."""
from pathlib import Path
import argparse
import math
import json
import os
import sys
import subprocess
import numpy as np
import bpy
from mathutils import Vector, Euler
from geometry import Scene, save_solids
import packing
from provenance import outside_repo,versions,seal
from room import kitchen, vessel
from interiors import SETTINGS, LIGHTS
from tabletop import CONTEXTS,furnish
from shaders import material_passes
from recipes import RECIPES
from optics import capture_profile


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


def camera(sc, r, subject_z, vessel, width_mm, illuminant):
    cam=bpy.data.cameras.new('phone')
    ob=bpy.data.objects.new('phone',cam)
    sc.collection.objects.link(ob)
    sc.camera=ob
    settings=capture_profile(r,vessel,width_mm,illuminant)
    angle,yaw=settings['angle'],settings['yaw']
    aim=Vector((*settings['aim_xy_m'],subject_z*.001))
    direction=Vector((math.sin(yaw)*math.cos(angle),-math.cos(yaw)*math.cos(angle),math.sin(angle)))
    pos=aim+settings['distance_m']*direction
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
    angular=Vector(settings['angular_residual_rad_s'])
    tracking=r.uniform(.52,.92)
    trajectory=[]
    for frame in (0,1,2):
        t=(frame-1)/sc.render.fps
        ob.location=pos+t*velocity
        look=(pos+t*velocity*tracking-aim).to_track_quat('Z','Y')
        ob.rotation_quaternion=look@Euler((0,0,settings['roll'])).to_quaternion()@Euler(angular*t).to_quaternion()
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


def run(args):
    dest=outside_repo(args.out)
    dest.mkdir(parents=True,exist_ok=False)
    sc=setup(args.seed,args.width,args.samples,args.gpu)
    scene=Scene(args.seed)
    scene.layout=args.layout
    recipe,kinds=RECIPES[args.recipe]
    suggested=str(scene.rng.choice(kinds))
    kind=args.vessel or suggested
    if kind not in kinds: raise ValueError("Unsupported vessel")
    lighting=kitchen(scene,args.seed,args.setting,args.light)
    if args.layout=='mixed' and args.recipe!='salmon': raise ValueError("Layout not available for this recipe")
    z=recipe(scene,vessel(scene,kind,args.recipe),kind)
    context=furnish(scene,args.seed,kind,args.recipe,args.context)
    diameter={'bowl':204*getattr(scene,'bowl_scale',1.),'plate':272,'board':334}[kind]
    cam=camera(sc,np.random.default_rng([args.seed,args.view,5001]),z,kind,getattr(scene,"frame_width_mm",diameter),lighting['illuminant'])
    save_solids(scene,dest)
    label=dict(generator=versions(),backend=args.gpu or 'CPU',solids="solids.npz",samples=args.samples,engine=bpy.app.version_string,seed=args.seed,recipe=args.recipe,view=args.view,vessel=kind,layout=args.layout,
        camera=cam,lighting=lighting,context=context,solver=getattr(scene,"solver",None),**scene.labels())
    (dest/'scene.json').write_text(json.dumps(label,allow_nan=False,indent=1))
    label['packing']=packing.report(dest)
    packing.gate(label,label['packing'])
    (dest/'scene.json').write_text(json.dumps(label,allow_nan=False,indent=1))
    if args.photosites:
        # Each RGGB site sees its own ray bundle, finite aperture and row time.
        sc.render.resolution_percentage=200
    render(sc,dest/'rgb.exr')
    sc.render.resolution_percentage=100
    sc.render.use_motion_blur=False
    sc.cycles.rolling_shutter_type='NONE'
    sc.camera.data.dof.use_dof=False
    sc.cycles.use_denoising=False
    sc.cycles.samples=1
    sc.cycles.max_bounces=0
    sc.cycles.pixel_filter_type='BOX'
    layer=sc.view_layers[0]
    layer.use_pass_z=layer.use_pass_normal=layer.use_pass_diffuse_color=layer.use_pass_object_index=True
    material_passes(layer)
    render(sc,dest/'truth.exr')
    # Sample the actual LiDAR grid's rays, not a rounded nearest RGB pixel.
    sc.render.resolution_x=192
    sc.render.resolution_y=256
    render(sc,dest/'native.exr')


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--out',required=True)
    p.add_argument('--recipe',choices=list(RECIPES),default="berries")
    p.add_argument('--seed',type=int,default=10)
    p.add_argument('--view',type=int,default=0)
    p.add_argument('--vessel')
    p.add_argument('--context',choices=CONTEXTS)
    p.add_argument('--setting',choices=SETTINGS)
    p.add_argument('--light',choices=LIGHTS)
    p.add_argument('--layout',choices=['grouped','mixed'],default='grouped')
    p.add_argument('--width',type=int,default=768)
    p.add_argument('--samples',type=int,default=16)
    p.add_argument('--photosites',action='store_true')
    p.add_argument('--gpu',default=os.environ.get('CYCLES_DEVICE',''))
    p.add_argument('--count',type=int,default=1)
    p.add_argument('--views',type=int,default=1)
    args=p.parse_args()
    if args.width<96 or args.width%3 or min(args.samples,args.views,args.count)<1: p.error("Positive counts and 3:4 frame required")
    if min(args.seed,args.view)<0: p.error('Nonnegative seed and view required')
    seed0, view0, root=args.seed,args.view,outside_repo(args.out)
    for index in range(args.count):
        for view in range(args.views):
            args.seed=seed0+index
            args.view=view0+view
            args.out=root if args.views==args.count==1 else root/f"{args.seed:09d}_v{args.view:03d}"
            run(args)
            for script in ("sensor.py","validate.py"):
                subprocess.run([sys.executable,str(Path(__file__).with_name(script)),str(args.out)],check=True)
            seal(args.out)
