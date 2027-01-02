"""Seeded phone-body geometry, continuous light and row-synchronized flash.

The rig is in the animated camera's local coordinates (+Y up, -Z toward food).
Optical powers and case sizes are simulation parameters, not device measurements.
"""
from contextlib import contextmanager
import numpy as np

MODES=('auto','off','torch','flash')


def configure(settings,seed,view,illuminant,mode):
    if mode not in MODES: raise ValueError('Unsupported light')
    seq=settings.get('sequence')
    rg=np.random.default_rng([seed,0 if seq else view,428738])
    if mode=='auto':
        chance=dict(sunlit=.002,window=.017,pendant=.108,evening=.34)[illuminant]
        if rg.random()>=chance: mode='off'
        else: mode='torch' if seq or rg.random()<.27 else 'flash'
    prop=np.random.default_rng([seed,39998])
    width=prop.uniform(68.,78.)
    height=width*prop.uniform(2.04,2.17)
    offset=prop.uniform(14.,16.5)
    body=dict(size_mm=[width,height,prop.uniform(7.,9.)],
              center_xy_mm=[width/2-offset,-height/2+prop.uniform(14.,18.)],
              finish=str(prop.choice(['393837','343a43','46443e','e0dfd8','232229','9caab2'])))
    duration=0.
    if mode=='flash':
        # Cover every rolling row. The intersection of all row intervals is
        # exposure - readout at the central pose. Respect a high FPS budget.
        duration=rg.uniform(.0028,.0054)
        budget=.95/seq['fps'] if seq else 2/24
        readout=min(settings['readout_s'],.0058,.5*(budget-duration-.0007))
        exposure=min(budget-readout,readout+duration+rg.uniform(.00038,.0023))
        settings.update(readout_s=readout,exposure_s=exposure)
        if seq:
            dt=.5*(exposure+readout)
            seq.update(first_open_s=seq['timestamp_s']-dt,last_close_s=seq['timestamp_s']+dt)
    watts={'off':0.,'torch':rg.uniform(.28,.78),'flash':rg.uniform(3.6,7.4)}[mode]
    cool=rg.uniform(.39,.7)
    xy=[prop.uniform(12.9,16.),prop.uniform(1.6,4.3)]
    emitters=[dict(offset_mm=[xy[0]+dx,xy[1],0.],diameter_mm=1.886,
                   peak_watts=watts*fraction,rgb=rgb)
              for dx,fraction,rgb in [(-1.,cool,[.815,.927,1.]),(1.,1.-cool,[1.,.606,.29])]]
    rig=dict(model='case-dual-v1',mode=mode,body=body,emitters=emitters,
             duty=duration/settings['exposure_s'] if mode=='flash' else float(mode=='torch'),
             pulse_s=duration,center_s=0.)
    settings['rig']=rig
    return rig


@contextmanager
def mount(camera,rig):
    """Body contributes shadows and reflections, never a static scene ID."""
    import bpy
    from geometry import Scene
    from hardware import Fixture
    from shaders import Surface
    from tabletop import Footprint
    s=Scene(0)
    guide=Fixture(s,Footprint(0.,0.,0.,0.,0.),'camera')
    objects=[]
    materials=[]
    try:
        body=rig['body']
        def finish(*args,**kwargs):
            mat=Surface(*args,**kwargs).mat
            materials.append(mat)
            return mat
        case=finish('case',body['finish'],.374,metal=.23)
        trim=finish('lens mount','363532',.198,metal=.86)
        glass=finish('lens window','0b111c',.05,coat=.84)
        reflector=finish('LED diffuser','e2dbb1',.21,coat=.34)
        def attach(ob):
            objects.append(ob)
            ob.parent=camera
            ob.pass_index=0
            if ob.type=='MESH': ob.visible_camera=False
            return ob
        size=body['size_mm']
        attach(guide.block('case',size,(*body['center_xy_mm'],3.5+size[2]*.5),case,3.))
        for x,y in [(0.,0.),(0.,-16.),(14.,-8.)]:
            attach(guide.disc('collar',7.3,3.,trim,(x,y,.5),.55))
            attach(guide.disc('glass',6.21,.29,glass,(x,y,.21),.1))
        leds=rig['emitters']
        xy=np.mean([l['offset_mm'][:2] for l in leds],axis=0)
        attach(guide.disc('diffuser',2.294,3.28,reflector,(*xy,.22),.29))
        lamps=[]
        for i,spec in enumerate(leds):
            light=bpy.data.lights.new('phone LED','AREA')
            light.shape='DISK'
            light.size=spec['diameter_mm']*.001
            light.energy=spec['peak_watts']
            light.color=spec['rgb']
            ob=bpy.data.objects.new('phone LED',light)
            bpy.context.scene.collection.objects.link(ob)
            ob.location=np.asarray(spec['offset_mm'])*.001
            ob['diode']=i
            ob.hide_render=rig['mode']!='torch'
            lamps.append(attach(ob))
        yield lamps
    finally:
        for ob in objects:
            data=ob.data
            lib=bpy.data.lights if ob.type=='LIGHT' else bpy.data.meshes
            bpy.data.objects.remove(ob,do_unlink=True)
            if not data.users: lib.remove(data)
        for mat in materials:
            if not mat.users: bpy.data.materials.remove(mat)


@contextmanager
def pulse_only(sc,lamps,pulse_s):
    """A second integral containing *only* light from the flash.

    Switching off every other source retains indirect bounce from the LEDs
    without counting the sky, luminous indicators or room lighting twice.
    """
    import bpy
    originals=[]
    def change(obj,key,value):
        originals.append((obj,key,getattr(obj,key)))
        setattr(obj,key,value)
    try:
        for ob in sc.objects:
            if ob.type=='LIGHT': change(ob,'hide_render',ob not in lamps)
        for owner in [sc.world,*bpy.data.materials]:
            if not owner.use_nodes: continue
            for node in owner.node_tree.nodes:
                key={'BSDF_PRINCIPLED':'Emission Strength','EMISSION':'Strength','BACKGROUND':'Strength'}.get(node.type)
                if not key: continue
                socket=node.inputs[key]
                if socket.is_linked: raise ValueError('Flash needs explicit control of linked emission')
                if socket.default_value: change(socket,'default_value',0.)
        change(sc.cycles,'rolling_shutter_type','NONE')
        change(sc.render,'motion_blur_shutter',pulse_s*sc.render.fps)
        yield
    finally:
        for obj,key,value in reversed(originals): setattr(obj,key,value)
