import unittest

import numpy as np

from portions import index, consume
from validate import NAMES, check_portions


def fixture(recipe):
    totals={k:0. for k in ('grams',*NAMES)}
    def entry(name,vol,density,protein,target=True):
        per=dict.fromkeys(NAMES,0.)
        per.update(kcal=200,protein_g=protein)
        mass=vol*density
        nutrition=dict(grams=mass,**{n:mass*q/100 for n,q in per.items()})
        if target:
            for k,v in nutrition.items(): totals[k]+=v
        return dict(name=name,volume_cc=vol,density_g_cc=density,per_100g=per,
                    nutrition=nutrition,target=target)
    ingredients={'1':entry('Bread',50.,.5,8.),'2':entry('Cheese',90.,1.,19.),
                 '3':entry('Side',25.,.8,3.),'4':entry('Guest',90.,1.,24.,False)}
    parts={str(i):dict(ingredient=k,volume_cc=v) for i,(k,v) in enumerate([
        (1,40.),(2,50.),(1,10.),(2,40.),(3,25.),(4,90.)],1)}
    solver=dict(slices=[dict(id=1,pieces=[1,2],rim=1),dict(id=2,pieces=[3,4,5],rim=3)],
                burger_parts=[1,2,3,4],bun_parts=[1,3])
    label=dict(ingredients=ingredients,parts=parts,totals=totals,recipe=recipe,solver=solver)
    label['portions'],lut=index(label)
    def capture(keys):
        return dict(object_id=keys,portion_id=lut[keys],serving_id=np.where(keys==6,2,((keys>0)&(keys<=5)).astype(int)))
    return label,capture(np.array([[6,3,0,30000],[1,5,4,6]])),capture(np.array([[4,30001],[5,2]]))


class Meals(unittest.TestCase):
    def test_omissions(self):
        for recipe in ('pizza','burger','grill'):
            meal,gt,depth=fixture(recipe)
            check_portions(meal,gt,depth)
            self.assertEqual(consume(meal)['consumed'],meal['totals'])
            self.assertEqual(consume(meal,[])['remaining'],meal['totals'])
            self.assertEqual(consume(meal,exclude=[3])['consumed']['grams'],130.)
        label=fixture('pizza')[0]
        data=consume(label,[1],['crust'])
        self.assertEqual(data['parts'],[2])
        self.assertEqual(data['consumed']['protein_g'],9.5)
        for k,v in label['totals'].items():
            self.assertAlmostEqual(data['consumed'][k]+data['remaining'][k],v)
        self.assertEqual(consume(fixture('burger')[0],[1],['bun'])['parts'],[2,4])

    def test_egg_and_toast(self):
        label=fixture('grill')[0]
        label.update(recipe='toast',solver=dict(bread=dict(bread_id=1),egg=dict(yolk=2,albumen=3),
                                               avocado=None))
        label['portions']=index(label)[0]
        data=consume(label,leave=['yolk'])
        self.assertEqual(data['parts'],[1,3,5])
        self.assertEqual(data['remaining']['grams'],90.)
        self.assertEqual(consume(label,leave=['bread','yolk'])['parts'],[5])

    def test_invalid_edits(self):
        label=fixture('pizza')[0]
        for args in (([1,1],),([0],),([3],),([1],['bun']),([2],[],[1]),(None,[],[6])):
            with self.assertRaises(ValueError):
                consume(label,*args)

    def test_malformed_masks_and_groups(self):
        for camera in (1,2):
            case=fixture('pizza')
            case[camera]['portion_id'][0][0]=3
            with self.assertRaisesRegex(ValueError,'portion mask'):
                check_portions(*case)
        for parts in ([1,1,2],[1,2,6],[]):
            case=fixture('pizza')
            case[0]['portions'][0]['parts']=parts
            with self.assertRaisesRegex(ValueError,'portion assignments'):
                check_portions(*case)
