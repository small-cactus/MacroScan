"""Rigid food settling. Work at 25x in a temporary Bullet world to keep solver
tolerances small relative to a bean. Scale gravity by the same factor."""
import bpy
from mathutils import Matrix
from mathutils.bvhtree import BVHTree
import numpy as np


def settle(scene,kind,frames=85):
    ctx=bpy.context
    sc=ctx.scene
    length=25.
    living=[ob for ob in sc.objects if ob.pass_index in scene.parts]
    support=next(ob for ob in sc.objects if ob.name==('plate' if kind=='plate' else 'end grain cutting board'))
    supports=[support]+[ob for ob in sc.objects if ob.name.startswith('board rim')]
    meshes={}
    for ob in [*supports,*living]:
        meshes[ob]=ob.data
        if ob is support and kind=='plate':
            # Fewer coplanar triangles for collision than the glossy render
            # model. Keep the support height, bevels and rim profile.
            from geometry import rings
            p=[(0,4),(70,4),(116,10),(134,16),(136,18),(135,20),(134,21),
               (126,19),(109,13),(93,10),(85,9),(0,9)]
            v,f=rings(p,52)
            mesh=bpy.data.meshes.new("plate collision")
            mesh.from_pydata((np.asarray(v)*.001).tolist(),[],f)
            ob.data=mesh
        else:
            ob.data=ob.data.copy()
        ob.data.transform(Matrix.Scale(length,4))
        ob.data.update()
        ob.location*=length
    ctx.view_layer.update()
    bpy.ops.object.select_all(action='DESELECT')
    for ob in supports: ob.select_set(True)
    ctx.view_layer.objects.active=support
    bpy.ops.rigidbody.objects_add(type='PASSIVE')
    for ob in supports:
        ob.rigid_body.collision_shape='MESH' if kind=='plate' else 'BOX'
        ob.rigid_body.friction=.78
        ob.rigid_body.use_margin=True
        ob.rigid_body.collision_margin=.0001
    bpy.ops.object.select_all(action='DESELECT')
    for ob in living: ob.select_set(True)
    ctx.view_layer.objects.active=living[0]
    bpy.ops.rigidbody.objects_add(type="ACTIVE")
    for ob in living:
        rb=ob.rigid_body
        part=scene.parts[ob.pass_index]
        # Common multiplier for inertial masses avoids very small solver values.
        rb.mass=part['volume_cc']*scene.entries[part['ingredient']]['density_g_cc']
        rb.collision_shape='SPHERE' if ob.name.split('.')[0] in ('chickpea','tomato','mozzarella') else 'CONVEX_HULL'
        rb.use_margin=True
        rb.collision_margin=.00025
        rb.restitution=.025
        rb.friction=.67
        rb.linear_damping=.9998
        rb.angular_damping=.99999
        rb.use_deactivation=True
    world=sc.rigidbody_world
    world.substeps_per_frame=6
    world.solver_iterations=20
    sc.gravity.z=-9.81*length
    for step in range(1,frames+1):
        sc.frame_set(step)
        if step==frames-4:
            before=[ob.matrix_world.translation.copy() for ob in living]
    poses=[ob.matrix_world.copy() for ob in living]
    motion=[(m.translation-start).length*1000/length for m,start in zip(poses,before)]
    bpy.ops.rigidbody.objects_remove()
    bpy.ops.object.select_all(action='DESELECT')
    for ob in supports: ob.select_set(True)
    ctx.view_layer.objects.active=support
    bpy.ops.rigidbody.objects_remove()
    bpy.ops.rigidbody.world_remove()
    sc.gravity.z=-9.81
    sc.frame_set(1)
    for ob,data in meshes.items():
        temp=ob.data
        ob.data=data
        bpy.data.meshes.remove(temp)
    for ob in supports:
        ob.location/=length
        ob.scale=(1,1,1)
    for ob,m in zip(living,poses):
        ob.scale=(1,1,1)
        ob.location=m.translation/length
        ob.rotation_euler=m.to_euler()
    ctx.view_layer.update()
    hulls=[]
    for ob in living:
        center=ob.location*1000
        if center.z<0 or center.length>196: raise ValueError(f'escaped food {ob.name} {center}')
        part=scene.parts[ob.pass_index]
        part.update(center_mm=list(center),euler_xyz_rad=list(ob.rotation_euler))
        xyz=[(ob.matrix_world@v.co)*1000 for v in ob.data.vertices]
        radius=max((p-center).length for p in xyz)
        tree=BVHTree.FromPolygons(xyz,[tuple(f.vertices) for f in ob.data.polygons])
        hulls.append((*center,radius,tree))
    scene.solver=dict(engine='Bullet',duration_s=(frames-1)/sc.render.fps,substeps=6,iterations=20,
        max_motion_last_4_frames_mm=float(max(motion)),median_motion_last_4_frames_mm=float(np.median(motion)))
    return hulls
