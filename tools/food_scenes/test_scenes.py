"""CPU-only regression tests. No rendering, external calls or retained data."""
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np

from sensor import phone
from suite import plan
from catalog import FAMILIES
from validate import check_solids


class SceneTests(unittest.TestCase):
    def test_menu(self):
        from itertools import product
        from catalog import GRILL,menu
        for names in product(*GRILL.values()):
            m=menu(','.join(names),np.random.default_rng(1))
            self.assertEqual(tuple(m.values()),names)
        initial=menu(None,np.random.default_rng(170))
        custom=menu('any,wedges,any',np.random.default_rng(170))
        self.assertEqual(custom,{**initial,'starch':'wedges'})
        for wrong in ('potatoes','wedges,sweet,broccoli','salmon,any'):
            with self.assertRaises(ValueError): menu(wrong,np.random.default_rng(12))

    def test_splits(self):
        plans=[plan(i) for i in range(6000)]
        self.assertEqual(plans,[plan(i) for i in range(6000)])
        self.assertEqual(len({p['seed'] for p in plans}),len(plans))
        self.assertEqual(Counter(p['split'] for p in plans),dict(train=4800,dev=600,lockbox_test=600))
        for split in ('train','dev','lockbox_test'):
            counts=Counter(p['recipe'] for p in plans if p['split']==split)
            self.assertEqual(set(counts),set(FAMILIES))
            self.assertLessEqual(max(counts.values())-min(counts.values()),1)
        for p in plans:
            k=p['scene']%60
            self.assertEqual(p['split'],'train' if k<48 else 'dev' if k<54 else 'lockbox_test')
            self.assertIn(p['vessel'],FAMILIES[p['recipe']])

    def test_fruit_sections(self):
        from fruitcuts import strawberry,banana
        from gravity import solid
        from topology import self_intersections
        for seed in (8467,196):
            rng=np.random.default_rng(seed)
            for name,(geo,attr) in [('berry',strawberry(rng)),('banana',banana(rng,14.,.4))]:
                v,f,com=solid(geo)
                edges=f[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
                order=np.array([len(v),1])
                np.testing.assert_array_equal(np.sort(edges@order),np.sort(edges[:,::-1]@order))
                self.assertEqual(len(self_intersections(v,f)),0)
                for channel in attr.values():
                    self.assertEqual(channel.shape,(len(v),))
                    self.assertTrue(np.isfinite(channel).all())
                if name=='berry':
                    self.assertLess(com[2],-2.)
                    self.assertTrue(np.max(attr['achene'])>.75)
                    self.assertLess(np.max(attr['achene'][attr['face']>.9]),1.e-6)
                else:
                    self.assertGreater(np.ptp(v[:,2]),4.)
                    self.assertGreater(attr['ovule'].max(),.45)

    def test_servings(self):
        from sensor import servings
        from validate import check_servings,NAMES
        labels={str(i):dict(name='Toast',target=(i==1),
            nutrition={k:float(i)*2 for k in ('grams',*NAMES)}) for i in range(1,4)}
        label=dict(ingredients=labels,totals=labels['1']['nutrition'],
                   context=dict(props=dict(guest=dict(ingredients=[2]),fruit=dict(ingredients=[3]))))
        lut,groups=servings(label)
        self.assertEqual(groups['1']['totals']['grams'],2.)
        self.assertEqual(groups['2']['totals']['grams'],4.)
        self.assertEqual(groups['3']['totals']['grams'],6.)
        label['servings']=groups
        gt=dict(ingredient_id=np.array([1,0,2]),serving_id=lut[[1,0,2]],target=np.array([True,False,False]))
        grid=dict(ingredient_id=np.array([2,3]),serving_id=lut[[2,3]])
        check_servings(label,gt,grid)
        with self.assertRaises(ValueError): check_servings(label,gt,dict(grid,serving_id=np.array([1,3])))
        label['context']['props']['guest']['ingredients']=[1]
        with self.assertRaises(ValueError): servings(label)

    def test_photo_diagnostics(self):
        from study_images import measure
        field=np.zeros((240,320,3),dtype=np.uint8)
        field[:]=[160,110,77]
        result=measure(field,320)
        self.assertAlmostEqual(result['red_minus_blue'],83.)
        self.assertEqual(result['chroma_median'],83.)
        self.assertLess(result['local_rms'],.0001)
        a=np.random.default_rng(1).integers(10,250,(360,480,3),dtype=np.uint8)
        original,rotated=measure(a,384),measure(np.rot90(a),384)
        for key in original:
            self.assertAlmostEqual(original[key],rotated[key],delta=.001)
        with self.assertRaises(ValueError): measure(a,600)

    def test_camera_population(self):
        from optics import capture_profile
        r=np.random.default_rng(1234)
        lenses=set()
        for i in range(480):
            vessel,width=[('bowl',204),('plate',272),('board',334)][i%3]
            c=capture_profile(r,vessel,width,['sunlit','window','pendant','evening'][i%4])
            self.assertLess(c['readout_s']+c['exposure_s'],2/24)
            self.assertTrue(27<=np.rad2deg(c['angle'])<=73)
            self.assertAlmostEqual(c['sensor_height_mm']*c['digital_crop'],c['full_sensor_height_mm'])
            coverage=c['lens_mm']*width*.001/(.75*c['sensor_height_mm']*c['distance_m'])
            self.assertTrue(.63<=coverage<1.52)
            np.testing.assert_allclose(c['angular_residual_rad_s'],
                np.asarray(c['angular_input_rad_s'])*(1-c['stabilization']))
            lenses.add(c['lens_mm'])
        self.assertEqual(len(lenses),4)

    def test_tone(self):
        from sensor import develop
        ramp=np.broadcast_to(np.geomspace(.0001,4.,480,dtype='f')[None,:,None],(56,480,3)).copy()
        orig=ramp.copy()
        out,black,key=develop(ramp,0.,.26)
        self.assertTrue(0<black<.05 and .4<key<1.7)
        np.testing.assert_array_equal(orig,ramp)
        self.assertTrue(np.isfinite(out).all())
        self.assertLess(np.max(np.ptp(out,axis=2)),1.e-5)
        self.assertGreater(np.min(np.diff(out[28,3:-3,0])),-.002)
        dark=np.zeros((20,24,3),'f')
        np.testing.assert_array_equal(develop(dark,0.,.25)[0],dark)

    def test_neutral_exposure(self):
        # Bright neutral rice used to clip before white balance, turning pink.
        field=np.full((160,120,3),4.,dtype=np.float32)
        cam=dict(K=[[108,0,60],[0,108,80],[0,0,1]],exposure_s=.02,aperture=1.71)
        rgb,mosaic,meta=phone(field,cam,np.random.default_rng(10))
        self.assertLess(meta['clipped_fraction'],.001)
        self.assertLess(np.ptp(rgb.mean((0,1))),8)
        replay,raw,_=phone(field,cam,np.random.default_rng(10))
        np.testing.assert_array_equal(rgb,replay)
        np.testing.assert_array_equal(mosaic,raw)

    def test_photosite_channel_and_phase(self):
        # Deliberately put red radiance only on the red sites. Interpolation
        # from the final image resolution would destroy most of this signal.
        cam=dict(width=90,height=120,K=[[95,0,45],[0,95,60],[0,0,1]],sensor_height_mm=7.3,
                 exposure_s=.03,aperture=1.66)
        f=np.ones((240,180,3),dtype='f')*.36
        f[::2,::2,0]=3.
        rgb,m,profile=phone(f,cam,np.random.default_rng(23))
        self.assertEqual(rgb.shape,(120,90,3))
        self.assertEqual(m.shape,(240,180))
        self.assertEqual(profile['ray_grid'],'photosites')
        self.assertGreater(m[::2,::2].mean(),m[::2,1::2].mean()*4.)
        self.assertGreater(rgb[:,:,0].mean(),rgb[:,:,2].mean()+20.)
        self.assertAlmostEqual(profile['site_pitch_um'],7300/240)
        with self.assertRaises(ValueError):
            phone(f[1:],cam,np.random.default_rng(1))

    def test_quasistatic_contact(self):
        from contact import Bed
        from geometry import ellipsoid
        b=Bed(25,step=.25)
        b.cast(ellipsoid((7,4,2),32),xyz=(10.,-7.,5.))
        stamp=b.stamp(0,ellipsoid((2.,2.,4.),36),(0,0,0))
        self.assertIsNone(b.drop(stamp,[[0,0],[24,24]]))
        p=b.drop(stamp,[[10,-7]])
        q=b.drop(stamp,[[10,-7]])
        np.testing.assert_allclose(p,[10,-7,11],atol=1e-5)
        np.testing.assert_allclose(q,[10,-7,19],atol=1e-5)
        # A tilted support on one edge would leave this particle hovering.
        b.z.fill(0.)
        b.z[:,b.mid-6]=8.
        self.assertIsNone(b.drop(stamp,[0,0],balance=True))
        # The stability term can override the proximity term. An off-plate
        # candidate must be ignored without subtracting infinite heights.
        b.z[0:5,0:5]=-np.inf
        with np.errstate(invalid='raise'):
            pos=b.drop(stamp,[[0,0],[9,0],[-23,-23]],[0.,8.,0.],stable_center=(0.,0.))
        self.assertAlmostEqual(pos[0],9.)
        # A single high, nearly vertical rim contact is less stable than
        # a broad area under the part.
        b.z.fill(0.)
        b.z[b.mid,b.mid-7]=3.9
        pos=b.drop(stamp,[[0,0],[9,0]],[0.,5.],patch=True)
        self.assertAlmostEqual(pos[0],9.)
        # A flake can bridge a gap between the higher supports.
        b.z.fill(1.)
        b.z[:,b.mid-4]=8.
        b.z[:,b.mid+4]=8.
        pos=b.drop(stamp,[0,0],balance=True)
        self.assertTrue(11.3<pos[2]<11.6)

    def test_fixed_serving_across_interiors(self):
        from geometry import Scene
        from render import setup
        from room import kitchen,vessel
        from interiors import SETTINGS,LIGHTS
        def scene(setting=None,light=None):
            setup(724,96,1,None)
            s=Scene(724)
            cfg=kitchen(s,724,setting,light)
            vessel(s,'plate','salmon')
            self.assertIn('counter',s.background)
            self.assertIn('plate',s.background)
            return cfg,s.rng.integers(0,1<<60)
        cfg,stream=scene()
        self.assertEqual((cfg,stream),scene(cfg['setting'],cfg['illuminant']))
        for place,light in zip(SETTINGS,LIGHTS):
            data,random_value=scene(place,light)
            self.assertEqual(random_value,stream)
            self.assertEqual((data['setting'],data['illuminant']),(place,light))

    def test_placements(self):
        import bpy
        from tabletop import layout,furnish,CONTEXTS
        from geometry import Scene,save_solids,ellipsoid
        from render import setup
        for n in range(240):
            context=CONTEXTS[n%len(CONTEXTS)]
            kind=('plate','board','bowl')[(n//3)%3]
            coords=layout(np.random.default_rng(n),kind,context)
            if context=='shared':
                self.assertIn('guest',coords)
                from tabletop import Footprint
                guest=coords['guest']
                radius={'plate':136.,'board':185.,'bowl':102.}[kind]
                self.assertFalse(guest.overlaps(Footprint(0.,0.,radius,min(radius,142.),0.)))
                self.assertLess(guest.half_h+guest.y,430.)
            slots=list(coords.values())
            for idx,a in enumerate(slots):
                self.assertFalse(any(a.overlaps(b) for b in slots[idx+1:]))
        # The same solids can be fully occluded or fully visible without
        # changing which nutrients belong in the scan.
        for n in (18,61,711):
            setup(n,96,1,None)
            s=Scene(n)
            food=s.ingredient('Blueberries',171711,.985)
            s.mesh('berry',ellipsoid((7,7,8)),bpy.data.materials.new('food'),food=food)
            before=s.labels()['totals']
            ctx=furnish(s,n,'plate','berries',context='busy')
            self.assertEqual(before,s.labels()['totals'])
            side={i for x in ctx['props'].values() for i in x['ingredients']}
            self.assertTrue(side)
            self.assertEqual(side,{k for k,v in s.entries.items() if not v['target']})
            with TemporaryDirectory() as tmp: save_solids(s,Path(tmp))

    def test_incidental_portions(self):
        from accompaniments import citrus,dip,roll
        from tabletop import Footprint
        from render import setup
        from geometry import Scene,save_solids
        import json
        for seed in (152,373):
            setup(seed,96,1,None)
            s=Scene(seed)
            slot=Footprint(0.,0.,69.,69.,.44)
            citrus(s,slot,s.rng,lemon=seed==373)
            roll(s,slot,s.rng)
            dip(s,slot,s.rng,['jam','maple syrup'])
            with TemporaryDirectory() as tmp:
                root=Path(tmp)
                save_solids(s,root)
                label=json.loads(json.dumps(s.labels()))
                self.assertEqual(len(label['ingredients']),4)
                self.assertEqual(label['totals']['kcal'],0.)
                self.assertTrue(all(e['nutrition']['grams']>0 for e in label['ingredients'].values()))
                check_solids(root/'solids.npz',label)

    def test_film(self):
        from liquid import flow,sheet
        from topology import self_intersections
        c=np.arange(-25,26)
        x,y=np.meshgrid(c,c)
        # A tilted rigid plane should send the liquid downhill without
        # creating negative thickness or adding mass at a grid boundary.
        slope=x*.17
        heights=4.*np.exp(-(x*x+y*y)/26.)
        state=flow(slope,heights,84)
        self.assertGreaterEqual(state.min(),0.)
        self.assertAlmostEqual(float(state.sum()/heights.sum()),1.,places=5)
        self.assertLess((state*x).sum()/state.sum(),-1.)
        # A single high sample touching the threshold can collapse the
        # contour after conversion to metres, particularly far from zero.
        thickness=np.full((5,5),.158)
        thickness[2,2]=.158+1.e-10
        xyz,tri=sheet(np.arange(5)*.4+96,np.full((5,5),33.),thickness,.158)
        xyz=(xyz*.001).astype('f')*1000.
        self.assertEqual(len(np.unique(xyz,axis=0)),len(xyz))
        self.assertFalse(len(self_intersections(xyz,np.asarray(tri))))
        # A wet ring surrounds an open, dry center.
        h=np.where((x*x+y*y<196)&(x*x+y*y>36),.86,0.)
        v,faces=sheet(c,slope,h)
        f=np.array(faces)
        edges=np.sort(f[:,[[0,1],[1,2],[2,0]]].reshape(-1,2),axis=1)
        self.assertTrue((np.unique(edges,axis=0,return_counts=True)[1]==2).all())
        self.assertFalse(len(self_intersections(v,f)))
        self.assertGreater(np.linalg.norm(v[:,:2],axis=1).min(),5.)
        a,b,d=v[f].transpose(1,0,2)
        self.assertGreater(np.sum(a*np.cross(b,d)),0.)

    def test_coating(self):
        import bpy
        from geometry import Scene
        from liquid import sheet,glaze
        from shaders import Surface,material_passes
        bpy.ops.wm.read_factory_settings(use_empty=True)
        s=Scene(14)
        food=s.ingredient('oil',171413,.911)
        coord=np.arange(9,dtype=float)
        d=np.hypot(*np.meshgrid(coord-4,coord-4))
        mesh=sheet(coord,np.full_like(d,15.),np.clip(1.-d*.28,0.,1.))
        mat=Surface('test oil','ffefad',.15,transmission=1.)
        ob=glaze(s,'film',mesh,mat,food,(.05,.1,.2))
        half=len(mesh[0])//2
        t=np.empty(half*2,'f')
        ob.data.attributes['thickness_mm'].data.foreach_get('value',t)
        np.testing.assert_allclose(t[:half],mesh[0][half:,2]-mesh[0][:half,2])
        np.testing.assert_array_equal(t[:half],t[half:])
        for f in ob.data.polygons:
            self.assertEqual(f.use_smooth,min(f.vertices)>=half or max(f.vertices)<half)
        output=mat.tree.nodes['Material Output'].inputs['Surface']
        self.assertEqual(output.links[0].from_node.type,'MIX_SHADER')
        material_passes(bpy.context.scene.view_layers[0])
        self.assertEqual(output.links[0].from_node.type,'BSDF_PRINCIPLED')
        bpy.ops.wm.read_factory_settings(use_empty=True)

    def test_response(self):
        from depth_response import response
        z=np.full((256,192),116.,'f')
        unit=np.ones_like(z)
        z[:,96:]=480.
        z[42:57,13:55]=0
        def draw():
            return response(z,unit,unit,unit*0,np.random.default_rng(295))
        a,b=draw(),draw()
        valid=a['valid']
        self.assertGreater(valid.mean(),.98)
        self.assertFalse(valid[z==0].any())
        self.assertEqual(a['confidence'][z==0].max(),0)
        np.testing.assert_array_equal(a['sensor_mm'],b['sensor_mm'])
        self.assertLess(np.nanmedian(abs(a['sensor_mm']-z)),4.)
        self.assertGreater(np.nanmean(a['sensor_mm'][:,99:])-np.nanmean(a['sensor_mm'][:,:93]),350.)

    def test_displacement(self):
        from soft import SoftBed
        from geometry import ellipsoid
        def solve(density):
            bed=SoftBed(24.,.42,compliance=.5)
            x,y=np.meshgrid(bed.coords,bed.coords)
            floor=np.maximum(np.hypot(x,y)-15.,0.)*3.
            bed.fill(floor,np.full_like(x,10.),floor<8.)
            ball=bed.stamp(0,ellipsoid((6.,6.,6.),36),(0,0,0))
            bed.density=density
            first=bed.drop(ball,[[0.,0.]])
            second=bed.drop(ball,[[0.,0.]])
            self.assertAlmostEqual(second[2]-first[2],12.,places=4)
            z,qa=bed.finish()
            self.assertAlmostEqual(qa['initial_cc'],qa['solved_cc'],places=5)
            self.assertGreater(qa['lift_mm'],0.)
            self.assertLessEqual(z[bed.mid,bed.mid],first[2]-5.99)
            return first[2],qa['displaced_cc']
        light=solve(.47)
        heavy=solve(1.14)
        self.assertLess(heavy[0],light[0])
        self.assertGreater(heavy[1],light[1])

    def test_sampled_grain_mass(self):
        import rice
        from topology import self_intersections
        r=np.random.default_rng(890)
        for medium in (False,True):
            for moisture,mass in ((.25,112.),(.95,185.)):
                stock,indices=rice.portions(r,medium,moisture,mass,1.04)
                weights=np.array([rice.volume_mm3(g) for g in stock])*1.04e-3
                self.assertLess(abs(weights[indices].sum()-mass),weights.max()*.501)
                self.assertTrue((weights>0).all())
                for geo in stock: self.assertEqual(len(self_intersections(*geo)),0)

    def test_implicit_unions(self):
        from implicit import Solid
        from topology import self_intersections
        import math
        def measure(spacing,second):
            volume=Solid(((-16,-16,-16),(24,16,16)),spacing)
            for x in (0,second):
                volume.add((x,0,0),(x,0,0),10.,10.)
            v,f=volume.extract()
            self.assertEqual(len(self_intersections(v,f)),0)
            edges=np.sort(f[:,[[0,1],[1,2],[2,0]]].reshape(-1,2),axis=1)
            self.assertTrue((np.unique(edges,axis=0,return_counts=True)[1]==2).all())
            a,b,c=v[f].transpose(1,0,2)
            return np.sum(a*np.cross(b,c))/6
        sphere=math.pi*4000/3
        # Duplicate primitives contribute once. Two intersecting equal
        # spheres have a closed-form lens volume, independent of the mesher.
        actual=measure(.625,0.)
        self.assertLess(abs(actual-sphere)/sphere,.003)
        d=8.
        target=2*sphere-math.pi*(40+d)*(20-d)**2/12
        coarse,fine=measure(1.1,d),measure(.61,d)
        self.assertLess(abs(fine-target),abs(coarse-target))
        self.assertLess(abs(fine-target)/target,.003)

    def test_bent_sheet(self):
        from shapes import disk
        from topology import self_intersections
        q,t,angle,f=disk(70,23,7,paired_faces=True)
        x,y=q*np.cos(t),q*np.sin(t)
        z=.019*(1.-np.cos(angle))+1.6*np.sin(9*x+15*y)
        p=np.stack((x,y,z),axis=1)
        # Both faces of the film take the same diagonal through steep
        # corners. A shared-edge test alone cannot rule out intersections.
        self.assertEqual(len(self_intersections(p,f)),0)
        self.assertTrue(all(len(face)==3 for face in f))

    def test_avocado_order(self):
        import bpy
        from shapes import dish_bed
        from geometry import Scene
        from avocado import fan
        bpy.ops.wm.read_factory_settings(use_empty=True)
        s=Scene(30)
        bed=dish_bed('board',21.,.42)
        plan=fan(s,bed,(0.,0.),2.69)
        self.assertEqual(plan['count'],len(s.parts))
        self.assertLess(plan['peak_mm'],21.+42.)
        self.assertGreater(plan['peak_mm'],21.+16.)
        self.assertTrue(all(i['center_mm'][2]<31. for i in s.parts.values()))

    def test_mesh_folds(self):
        from topology import self_intersections
        from fruit import blueberry
        from salmon import cube
        from geometry import Scene, save_solids
        import bpy
        # Two disconnected, crossing triangles, with no common edge.
        points=[[0,0,0],[2,0,0],[0,2,0],[.2,.2,-1],[.3,.3,1],[1.5,1.5,1]]
        np.testing.assert_array_equal(self_intersections(points,[[0,1,2],[3,4,5]]),[[0,1]])
        bpy.ops.wm.read_factory_settings(use_empty=True)
        s=Scene(1)
        fruit=s.ingredient('Blueberries',171711,.985)
        fish=s.ingredient('Roasted salmon',171998,1.02)
        mat=bpy.data.materials.new("test")
        s.mesh('berry',blueberry(7),mat,food=fruit)
        for seed in range(8):
            s.mesh('fish',cube((12,10,7),seed),mat,(seed*44,30,10),food=fish)
        with TemporaryDirectory() as tmp:
            save_solids(s,Path(tmp))

    def test_integrity(self):
        # A tetrahedron of side lengths 10 mm on its three orthogonal axes.
        label={'parts':{'1':{'mesh':'t','center_mm':[0,0,0],'volume_cc':1/6}}}
        v=np.array([[0,0,0],[1,0,0],[0,1,0],[0,0,1]])*.01
        faces=np.array([[2,1,0],[0,1,3],[0,3,2],[1,2,3]])
        with TemporaryDirectory() as tmp:
            path=Path(tmp)/'solids.npz'
            def export(f,pose=np.eye(4)):
                np.savez(path,names=['t'],vertices_m=v,triangles=f,vertex_offsets=[0,4],
                         triangle_offsets=[0,len(f)],part_id=[1],local_to_world_m=[pose])
                check_solids(path,label)
            export(faces)
            for damaged in [faces[:-1],faces[[0,0,2,3]],faces[:,::-1]]:
                with self.assertRaises(ValueError):
                    export(damaged)
            with self.assertRaises(AssertionError):
                export(faces,np.diag([1,1.1,1,1]))
            label['parts']['1']['volume_cc']=1/5
            with self.assertRaises(AssertionError):
                export(faces)


if __name__=='__main__':
    unittest.main()
