"""Regressions for shared pots, topology and ingredient transfers."""
import copy
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np

from check_transfer import composition,compare,shapes
from portions import index,nutrition


def fixture(vessel='skillet',served=0,serving=None):
    label=dict(recipe='pasta',vessel=vessel,seed=880,parts={},generator=dict(source='same'),
               ingredients={},totals=dict(grams=0.,kcal=0.,protein_g=0.))
    for i,(density,cal) in enumerate([(1.1,157.),(1.05,50.)],1):
        label['ingredients'][str(i)]=dict(name=str(i),target=True,fdc_id=i,density_g_cc=density,
                                        per_100g=dict(kcal=cal,protein_g=i))
    def part(i,v,key,n):
        j=len(label['parts'])+1
        label['parts'][str(j)]=dict(ingredient=i,volume_cc=v,mesh=key,
                                    center_mm=[n,16.,33.],euler_xyz_rad=[0.,0.,0.])
        return j
    units,inventory,liquid=[],[],[]
    for i in (1,2):
        row=dict(portion=i,id=i,die=0)
        inventory.append(row)
        if i<=served or (serving and i!=serving): continue
        n=i*(1. if vessel=='skillet' else 4.)
        liquid.append(dict(portion=i,part=part(2,i,'free',i),dose_cc=i,meshed_cc=i))
        units.append(dict(**row,core=part(1,2.,'tube',n),coat=part(2,.64,'coat',n)))
    label['solver']=dict(engine='extruded_pasta_v1',batch_size=2,served=served,serving=serving,
        pasta_id=1,sauce_id=2,units=units,pool=dict(portions=liquid),budget_cc={'1':1.,'2':2.},
        inventory=inventory,profiles=[{}],die=dict(cut='elbows'),style='cream')
    label['portions']=index(label)[0]
    label['totals']=nutrition(label,label['parts'])
    return label,dict(tube=1,coat=2,free=vessel)


class Transfer(unittest.TestCase):
    def test_liquid_can_flow_but_solid_shapes_cannot_change(self):
        pan=fixture()
        a=fixture('bowl',serving=1)
        for rest in (fixture('skillet',1),fixture('plate',serving=2)):
            result=compare(pan,[a,rest])
            self.assertEqual(result['rigid_bodies_checked'],4)
            self.assertAlmostEqual(result['difference']['grams'],0.)
            rest[1]['coat']='changed'
            with self.assertRaisesRegex(ValueError,'Geometry'): compare(pan,[a,rest])
        with self.assertRaisesRegex(ValueError,'twice'): compare(pan,[a,a])
        with self.assertRaisesRegex(ValueError,'every serving'): compare(pan,[a])

    def test_piece_set_does_not_depend_on_local_part_numbers(self):
        from transfer_review import units
        pan=units(fixture()[0])
        second=units(fixture('bowl',serving=2)[0])
        self.assertEqual(set(second),{'tube/2','pool/2'})
        self.assertEqual(pan['tube/2'],dict(portion=2,parts=[5,6]))
        self.assertEqual(second['tube/2'],dict(portion=2,parts=[2,3]))

    def test_reject_mutations(self):
        for change in ('portion','mesh','dose','unbond','foreign','ids','roster'):
            f=copy.deepcopy(fixture()[0])
            p=f['solver']
            if change=='portion': p['units'][0]['portion']=2
            if change=='mesh': f['parts']['2']['mesh']='different'
            if change=='dose': p['pool']['portions'][0]['dose_cc']*=3
            if change=='unbond': f['parts']['3']['center_mm'][2]+=.05
            if change=='foreign': f['ingredients']['2']['target']=False
            if change=='ids': p['units'][0]['coat']=p['units'][0]['core']
            if change=='roster': f['portions'].reverse()
            with self.assertRaises(ValueError): composition(f)

    def test_mesh_digest_detects_topology_and_coordinate_changes(self):
        with TemporaryDirectory() as d:
            path=Path(d)/'solids.npz'
            def test(a,b):
                np.savez(path,vertices_m=[[0.,a,1.],[0.,1.,0.],[1.,0.,0.]],triangles=[[0,b,2]],
                         names=['mesh'],vertex_offsets=[0,3],triangle_offsets=[0,1])
                return shapes(path)['mesh']
            self.assertEqual(test(0.,1),test(0.,1))
            self.assertNotEqual(test(.0001,1),test(0.,1))
            self.assertNotEqual(test(0.,0),test(0.,1))

    def test_rotational_drag(self):
        import bpy
        from pasta import turn_travel
        from mathutils import Euler
        v=np.random.default_rng(11).normal(size=(168,3))*[18.,4.,3.]
        a,b=[np.asarray(Euler(x).to_matrix()) for x in [(1.8,-.3,1.1),(.8,.1,2.1)]]
        cov=v.T@v/len(v)
        expected=np.sqrt(np.mean(np.sum((v@a.T-v@b.T)[:,:2]**2,axis=1)))
        self.assertAlmostEqual(turn_travel(cov,a,b),expected)
        self.assertAlmostEqual(turn_travel(4.*cov,b,a),expected*2.)
        self.assertEqual(turn_travel(cov,a,a),0.)

    def test_bore_lips_and_sauce_do_not_fold(self):
        import bpy
        from pasta import stock,make_pair,SAUCES,SHAPES
        from topology import self_intersections
        for k,cut in enumerate(SHAPES):
            for j,style in enumerate(SAUCES):
                r=np.random.default_rng([k,j,321])
                pair=make_pair(r,stock(r,cut,style),SAUCES[style][2])
                v,t,center=pair.body
                self.assertTrue((pair.layer>0).all())
                self.assertEqual(len(pair.grooves),len(pair.film[0]))
                a,b=np.split(pair.grooves,2)
                np.testing.assert_array_equal(a,b)
                self.assertTrue(np.all((a>=0.) & (a<=1.)))
                if cut=='elbows':
                    self.assertFalse(a.any())
                else:
                    # Ridges are present on the outside only. The four
                    # support rows in each bore and four bevel rows are flat.
                    n=pair.profile['ribs']*4
                    outer=a.reshape(-1,n)
                    self.assertFalse(outer[:8].any() or outer[-8:].any())
                    self.assertTrue(np.all(outer[8:-8].max(axis=1)>.953))
                self.assertTrue(0.<pair.grams<12.)
                self.assertFalse(len(self_intersections(v,t)))
                self.assertTrue((abs(center)<10.).all())
                edges=t[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
                np.testing.assert_array_equal(np.sort(edges@[len(v),1]),np.sort(edges@[1,len(v)]))

    def test_fragment_inventory_and_weights(self):
        import bpy
        from topology import self_intersections
        from pasta_extras import INGREDIENTS,batch,fragment
        r=np.random.default_rng(98765)
        for k,(_,_,rho) in INGREDIENTS.items():
            for _ in range(4):
                (v,f,_),grams=fragment(k,r)
                self.assertFalse(len(self_intersections(v,f)))
                a,b,c=v[f].transpose(1,0,2)
                volume=(np.cross(b-a,c-a)*(a+b+c)/3.).sum()/6000.
                self.assertAlmostEqual(volume*rho,grams)
        lib,first=batch(512,'ragu',3)
        lib2,second=batch(512,'ragu',3)
        self.assertEqual(first,second)
        self.assertEqual({q['id'] for q in first},set(range(1,len(first)+1)))
        for n in range(1,4):
            kinds={item['kind'] for item in first if item['portion']==n}
            self.assertTrue({'tomato','mince','onion'}<=kinds)
            self.assertTrue(kinds<=INGREDIENTS.keys())
        for k in lib:
            for a,b in zip(lib[k],lib2[k]):
                np.testing.assert_array_equal(a[0][0],b[0][0])

    def test_kitchen_staging(self):
        import bpy
        from cookware import settings,INNER,well
        from tabletop import Footprint
        x,z=np.array(INNER).T
        np.testing.assert_allclose(well(x),z)
        for i in range(120):
            r=np.random.default_rng(i)
            sign=r.choice([-1,1])
            bounds=[-153*sign,106.,650.,581.]
            config=dict(side=sign,hob_bounds_mm=bounds,active=i%3>0)
            avoid=[Footprint(0.,0.,142.,142.,0.),Footprint(sign*227.,-46.,101.,85.,0.)]
            if config['active']: avoid.append(Footprint(-153*sign,106.,325.,290.5,0.))
            density=['clear','busy','place','shared'][i%4]
            slots=settings(r,config,density)
            if density=='shared': self.assertIn('guest',slots)
            if density=='clear': self.assertFalse(slots)
            for item in slots.values():
                self.assertFalse(any(item.overlaps(other) for other in avoid))
                self.assertLess(item.y+item.extent(np.eye(2))[1],402.)
                avoid.append(item)
