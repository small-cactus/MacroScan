"""Compare counterfactual layouts or cameras without changing the simulated recipe."""
import json
import sys
from pathlib import Path
from validate import validate


def matched(left,right,verbose=True):
    a,b=[json.loads((Path(folder)/'scene.json').read_text()) for folder in (left,right)]
    for key in ('seed','recipe','ingredients','totals','vessel','lighting'):
        if a[key]!=b[key]: raise ValueError(f'{key} mismatch')
    if a['view']==b['view'] and a['camera']!=b['camera']: raise ValueError('different camera')
    if a.get('layout','grouped')==b.get('layout','grouped') and a['parts']!=b['parts']: raise ValueError('different poses')
    if a.get('layout','grouped')!=b.get('layout','grouped') and a['parts']==b['parts']: raise ValueError('unchanged poses')
    if verbose: print('Paired meal',a['seed'],a['totals'])


if __name__=='__main__':
    for p in sys.argv[1:]: print(validate(p))
    matched(*sys.argv[1:])
