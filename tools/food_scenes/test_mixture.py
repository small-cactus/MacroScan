"""Ingredient and water budgets, including intentionally corrupted sources."""
from copy import deepcopy
import unittest
import numpy as np
from geometry import Scene,USDA
from validate import nutrition_source,NAMES


class MixtureTests(unittest.TestCase):
    def make(self,volume):
        scene=Scene(1)
        key=scene.mixture('Dough',{168896:100.,174158:67.,173468:2.,175043:1.,171413:2.},.375,
                          water_loss=22.)
        scene.entries[key]['volume_cc']=volume
        return scene,scene.labels()['ingredients'][key]

    def test_water_and_solids(self):
        scene,m=self.make(400.)
        self.assertEqual(m['nutrition']['grams'],150.)
        self.assertAlmostEqual(m['recipe']['evaporated_g'],22.)
        components=m['recipe']['components']
        self.assertEqual([p['retained_g'] for p in components],[100,45,2,1,2])
        self.assertAlmostEqual(m['nutrition']['kcal'],361+3.25+17.68)
        self.assertAlmostEqual(m['nutrition']['protein_g'],11.98+.4044)
        self.assertAlmostEqual(m['nutrition']['carbs_g'],72.53+.4122)
        self.assertAlmostEqual(m['nutrition']['sodium_mg'],sum(
                    USDA[p['fdc_id']][-1]*p['input_g']*.01 for p in components))
        np.testing.assert_allclose(nutrition_source(m,150.),[m['per_100g'][k] for k in NAMES])
        self.assertEqual(m,scene.labels()['ingredients'][1])
        _,small=self.make(120.)
        np.testing.assert_allclose(nutrition_source(small,45.),nutrition_source(m,150.))

    def test_reject_changed_labels(self):
        _,original=self.make(400.)
        for field in ('fdc_id','food','input_g','retained_g','parts_by_mass'):
            bad=deepcopy(original)
            bad['recipe']['components'][0][field]=174158
            with self.assertRaises((AssertionError,ValueError)):
                nutrition_source(bad,150.)
        bad=deepcopy(original)
        bad['recipe']['components'][1]['per_100g']['kcal']=2.3
        with self.assertRaises(AssertionError): nutrition_source(bad,150.)
        with self.assertRaises(AssertionError): nutrition_source(original,149.)

    def test_recipe_domain(self):
        for values,lost in [({168896:1.},0),({168896:1.,174158:1.},1.01),
                            ({168896:2.,174158:-.1},0.),({168896:1.,173468:2.},.01),
                            ({168896:np.nan,174158:2.},0.)]:
            with self.assertRaises(ValueError): Scene(3).mixture('Dough',values,.55,water_loss=lost)
