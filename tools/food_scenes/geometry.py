"""Geometry in millimetres. Scene transforms convert to Blender metres exactly once."""
from math import cos, sin, tau, pi
import json
from pathlib import Path
from topology import self_intersections

import bpy
from mathutils import Vector
import numpy as np

USDA = {row[0]: row[1:] for row in json.loads(
    (Path(__file__).resolve().parents[2] / 'service/sr.json').read_text())}
NUTRIENTS = ('kcal', 'protein_g', 'carbs_g', 'fat_g', 'fiber_g', 'sodium_mg')


def rings(profile, n=96, deform=None):
    """Surface of revolution. Walk profile from bottom axis around exterior to upper axis."""
    points, faces = [], []
    for r, z in profile:
        start = len(points)
        if r == 0:
            points.append((0, 0, z))
        else:
            for k in range(n):
                t = tau*k/n
                v = (r*cos(t), r*sin(t), z)
                points.append(deform(*v, t) if deform else v)
        if start:
            for k in range(n):
                i, j = k, (k+1) % n
                if r == 0:
                    faces.append((prev+i, prev+j, start))
                elif start-prev == 1:
                    faces.append((prev, start+j, start+i))
                else:
                    faces.append((prev+i, prev+j, start+j, start+i))
        prev = start
    return points, faces


def ellipsoid(size, n=28, deform=None):
    a, b, c = size
    def scale(x, y, z, t):
        v = (a*x, b*y, c*z)
        return deform(*v, t) if deform else v
    profile = [(0,-1)] + [(sin(pi*k/(n//2)), -cos(pi*k/(n//2))) for k in range(1,n//2)] + [(0,1)]
    points, faces = rings(profile, n, scale)
    # rings() takes axis points literally. Transform both poles in the
    # same coordinate system as their adjacent latitude rings.
    points[0] = scale(0, 0, -1, 0)
    points[-1] = scale(0, 0, 1, 0)
    return points, faces


def volume_cc(mesh):
    # Signed tetrahedra on the mesh actually passed to Cycles, before rigid pose.
    mesh.calc_loop_triangles()
    coords = np.empty(len(mesh.vertices)*3, np.float32)
    indices = np.empty(len(mesh.loop_triangles)*3, np.int32)
    mesh.vertices.foreach_get("co", coords)
    mesh.loop_triangles.foreach_get("vertices", indices)
    xyz = coords.reshape(-1, 3).astype(np.float64)[indices.reshape(-1, 3)]
    a,b,c = xyz.transpose(1,0,2)
    volume = np.einsum('ij,ij->', a, np.cross(b,c)) * 1e6 / 6
    if not np.isfinite(volume) or volume <= 0:
        raise ValueError(f"Invalid volume for {mesh.name}: {volume}")
    return volume


class Scene:
    def __init__(self, seed):
        self.seed = seed
        self.rng = np.random.default_rng(seed)
        self.entries = {}
        self.parts = {}
        self.mesh_cache = {}
        self.background = {}
        self.support = []
        self.secondary = []

    def ingredient(self, name, fdc, density, target=True):
        description, *facts = USDA[fdc]
        if any(x is None for x in facts):
            raise ValueError(f'Missing nutrients for {fdc}')
        i = len(self.entries)+1
        self.entries[i] = dict(name=name, fdc_id=fdc, food=description, target=target,
            density_g_cc=density, per_100g=dict(zip(NUTRIENTS, facts)), volume_cc=0., count=0)
        return i

    def mixture(self,name,inputs,density,*,water_loss=0.,target=True):
        """A homogeneous solid with a known recipe. All ratios are by mass.

        The loss term is water in the same units as the inputs. Only free
        water can be removed. Dissolved minerals remain in the final solid.
        """
        if (not np.isfinite([density,water_loss]).all() or density<=0 or
                not 0.<=water_loss<=inputs.get(174158,0.) or len(inputs)<2):
            raise ValueError('Invalid mixture or evaporation')
        parts=[]
        for code,amount in inputs.items():
            desc,*per100=USDA[code]
            if not np.isfinite(amount) or amount<=0. or any(v is None for v in per100):
                raise ValueError('Invalid component mass or nutrient values')
            parts.append(dict(fdc_id=code,food=desc,parts_by_mass=amount,
                              per_100g=dict(zip(NUTRIENTS,per100))))
        final=sum(inputs.values())-water_loss
        facts={k:sum(p['parts_by_mass']*p['per_100g'][k] for p in parts)/final for k in NUTRIENTS}
        recipe=dict(method='homogeneous_water_loss_v1',components=parts,water_loss_parts=water_loss)
        i=len(self.entries)+1
        self.entries[i]=dict(name=name,fdc_id=None,food=name,target=target,density_g_cc=density,
                             per_100g=facts,volume_cc=0.,count=0,recipe=recipe)
        return i

    def mesh(self, name, geo, material, xyz=(0,0,0), rotation=(0,0,0), food=0,
             smooth=True, cache=None):
        if cache is not None and cache in self.mesh_cache:
            mesh, volume = self.mesh_cache[cache]
        else:
            verts, faces = geo() if callable(geo) else geo
            mesh = bpy.data.meshes.new(name)
            mesh.from_pydata((np.asarray(verts)*.001).tolist(), [], faces)
            mesh.update()
            if smooth:
                mesh.polygons.foreach_set('use_smooth', np.ones(len(mesh.polygons),dtype=bool))
            mesh.materials.append(material)
            volume = volume_cc(mesh) if food else 0.
            if cache is not None:
                self.mesh_cache[cache] = mesh, volume
        ob = bpy.data.objects.new(name, mesh)
        bpy.context.scene.collection.objects.link(ob)
        ob.location = Vector(xyz)*.001
        ob.rotation_euler = rotation
        if food:
            if mesh.materials[0] != material:
                ob.material_slots[0].link = 'OBJECT'
                ob.material_slots[0].material = material
            label = self.entries[food]
            label["volume_cc"] += volume
            label["count"] += 1
            # Each component has a stable integer index. Parent ingredient
            # maps allow, e.g., individual grains to share a serving label.
            if len(self.parts)>=29999: raise ValueError('Part ID space exhausted')
            ob.pass_index = len(self.parts)+1
            ob['ingredient_id']=int(food)
            ob['food_name']=label['name']
            ob['fdc_id']=int(label['fdc_id'] or 0)
            if 'recipe' in label:
                ob['recipe_fdc_ids']=[component['fdc_id'] for component in label['recipe']['components']]
            ob['target']=bool(label['target'])
            ob['grams']=float(volume*label['density_g_cc'])
            self.parts[ob.pass_index] = dict(ingredient=food, volume_cc=volume,
                mesh=mesh.name, center_mm=list(xyz), euler_xyz_rad=list(rotation))
        else:
            if name not in self.background:
                if len(self.background)>=2768: raise ValueError('Background ID space exhausted')
                self.background[name] = 30000+len(self.background)
            ob.pass_index = self.background[name]
        return ob

    def block(self, name, size, xyz, mat, bevel=0, rotation=(0,0,0)):
        x,y,z = np.asarray(size)/2
        verts = [(a*x,b*y,c*z) for c in (-1,1) for a,b in ((-1,-1),(1,-1),(1,1),(-1,1))]
        faces = [(3,2,1,0),(4,5,6,7)]+[(i,(i+1)%4,(i+1)%4+4,i+4) for i in range(4)]
        ob = self.mesh(name,(verts,faces),mat,xyz,rotation,smooth=False)
        if bevel:
            modifier = ob.modifiers.new("edge","BEVEL")
            modifier.width = bevel*.001
            modifier.segments = 5
            modifier.harden_normals = True
        return ob

    def light(self, xyz, at, width, height, watts, rgb):
        lamp = bpy.data.lights.new("emitter","AREA")
        lamp.shape = 'RECTANGLE'
        lamp.size, lamp.size_y = width*.001, height*.001
        lamp.energy, lamp.color = watts, rgb
        ob = bpy.data.objects.new("emitter", lamp)
        bpy.context.scene.collection.objects.link(ob)
        ob.location=Vector(xyz)*.001
        ob.rotation_euler=(Vector(at)-Vector(xyz)).to_track_quat('-Z','Y').to_euler()
        return ob

    def labels(self):
        totals = {n:0. for n in (*NUTRIENTS,'grams')}
        for entry in self.entries.values():
            grams = entry["volume_cc"]*entry["density_g_cc"]
            entry["nutrition"] = dict(grams=grams, **{n:x*grams/100 for n,x in entry["per_100g"].items()})
            if 'recipe' in entry:
                recipe=entry['recipe']
                ingredients=recipe['components']
                net=sum(c['parts_by_mass'] for c in ingredients)-recipe['water_loss_parts']
                unit=grams/net
                recipe['evaporated_g']=recipe['water_loss_parts']*unit
                for c in ingredients:
                    c['input_g']=unit*c['parts_by_mass']
                    c['retained_g']=c['input_g']-(recipe['evaporated_g'] if c['fdc_id']==174158 else 0.)
            if entry["target"]:
                for k,x in entry["nutrition"].items():
                    totals[k] += x
        return dict(ingredients=self.entries, parts=self.parts, background=self.background, totals=totals)


def save_solids(scene, folder):
    """Keep original local triangle coordinates once per food mesh, plus every pose."""
    bpy.context.view_layer.update()
    meshes = {}
    poses = {}
    for ob in bpy.context.scene.objects:
        if ob.pass_index in scene.parts:
            meshes[ob.data.name] = ob.data
            poses[ob.pass_index] = np.array(ob.matrix_world, dtype=np.float32)
    if set(poses) != set(scene.parts):
        raise ValueError('Missing food pose')
    names, vertices, triangles = [], [], []
    vo, to = [0], [0]
    for name, mesh in sorted(meshes.items()):
        mesh.calc_loop_triangles()
        vs = np.empty(len(mesh.vertices)*3, np.float32)
        fs = np.empty(len(mesh.loop_triangles)*3, np.int32)
        mesh.vertices.foreach_get('co', vs)
        mesh.loop_triangles.foreach_get('vertices', fs)
        hits=self_intersections(vs.reshape(-1,3)*1000,fs.reshape(-1,3))
        if len(hits): raise ValueError(f"Fold in {name}, triangle pair {hits[0]}")
        names.append(name)
        vertices.append(vs.reshape(-1,3))
        triangles.append(fs.reshape(-1,3))
        vo.append(vo[-1]+len(mesh.vertices))
        to.append(to[-1]+len(mesh.loop_triangles))
    # Preserve the evaluated vessel surface too, including beveled boards.
    # Support meshes are stored in world space and never count as food.
    support={}
    for name,objects in [('support',scene.support),('guest',scene.secondary)]:
        if not objects: continue
        graph=bpy.context.evaluated_depsgraph_get()
        v,f=[],[]
        for src in objects:
            ob=src.evaluated_get(graph)
            mesh=ob.data
            mesh.calc_loop_triangles()
            x=np.array([tuple(p.co) for p in mesh.vertices])
            m=np.asarray(ob.matrix_world)
            f.append(np.array([tuple(t.vertices) for t in mesh.loop_triangles],np.int32)+sum(map(len,v)))
            v.append(x@m[:3,:3].T+m[:3,3])
        support[name+'_vertices_m']=np.concatenate(v)
        support[name+'_triangles']=np.concatenate(f)
    np.savez_compressed(folder/'solids.npz', **support, names=names, vertex_offsets=vo,
        triangle_offsets=to, vertices_m=np.concatenate(vertices), triangles=np.concatenate(triangles),
        part_id=sorted(poses), local_to_world_m=np.stack([poses[k] for k in sorted(poses)]))
