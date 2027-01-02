"""Optional browser math tests with Node, no server or npm dependencies."""
from pathlib import Path
import json
import shutil
import subprocess
import unittest

import numpy as np
from portion_review import packed


@unittest.skipUnless(shutil.which('node'), 'Node not installed')
class PortionTests(unittest.TestCase):
    def test_lasso_and_layer_masks(self):
        # 2x2, a piece behind another of the same ingredient and a completely
        # separate off-target cup. Sorted local addresses can have negative deltas.
        packet=dict(obj=packed([1,3,0,4],'<u2'),pixels=packed([0,1,-1,1,2],'<i4'),
                    ptr=packed([0,2,3,4,5],'<u4'),g=packed([2.5,1,4,9,6],'<f4'))
        js=Path(__file__).with_name('portion_math.js').read_text()
        js+='\nconst packet='+json.dumps(packet)+'\n'+r"""
const assert=require('node:assert/strict')
const foreground={target:true,per_100g:{kcal:300,protein_g:20}}
const data={items:[foreground,foreground,{...foreground,target:false}],key:[0,0,1,2]}
const left=regionMask(2,2,[[-1,-1],[1,-1],[1,3],[-1,3]])
const right=regionMask(2,2,[[1,3],[1,-1],[3,-1],[3,3]])
assert.deepEqual([...left],[1,0,1,0])
assert.deepEqual([...right],[0,1,0,1])
assert.deepEqual([...regionMask(2,2,[[0,0],[.5,0],[.5,2],[0,2]])],[0,0,0,0])
assert.deepEqual([...regionMask(2,2,[[.5,0],[5,0],[5,2],[.5,2]])],[1,1,1,1])
inflate(packet).then(raw=>{
  data.total=[8,4,9,6]
  data.portions=[{id:1,parts:[1,2],removable:{crust:[2]}},{id:2,parts:[3],removable:{}}]
  const allow=filterPieces(data,new Set([1]),new Set(['crust']))
  assert.deepEqual(allow,[true,false,false,true])
  assert.equal(measure(data,raw,null,-1,-1,'mass',allow).grams,8)
  assert.equal(measure(data,raw,right,-1,-1,'mass',allow).grams,1)
  assert.equal(measure(data,raw,null,0,-1,'mass',allow).grams,3.5)
  const whole=measure(data,raw,null,-1,-1,'covered')
  assert.equal(whole.grams,16.5)
  assert.equal(whole.covered,5)
  assert.deepEqual([...whole.map],[4,1,0,0])
  assert.equal(whole.kcal,49.5)
  const l=measure(data,raw,left,-1,-1,'mass')
  assert.equal(l.grams,6.5)
  assert.equal(l.protein,1.3)
  assert.equal(l.grams+measure(data,raw,right,-1,-1,'mass').grams,whole.grams)
  assert.equal(measure(data,raw,right,2,3,'mass').grams,6)
  assert.equal(measure(data,raw,null,0,1,'mass').grams,4)
  assert.ok(Math.abs(measure(data,raw,right,1,-1,'protein').map[1]-1.8)<.00001)
}).catch(e=>{console.error(e);process.exitCode=1})
"""
        subprocess.run(['node'],input=js,text=True,check=True)
