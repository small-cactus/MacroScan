"""Compare counterfactual layouts or cameras without changing the simulated recipe."""
import json
import sys
import numpy as np
from pathlib import Path
from validate import validate


def matched(left,right,verbose=True):
    a,b=[json.loads((Path(folder)/'scene.json').read_text()) for folder in (left,right)]
    for key in ('seed','recipe','ingredients','totals','vessel','lighting'):
        if a[key]!=b[key]: raise ValueError(f'{key} mismatch')
    if a.get('context')!=b.get('context') or a.get('servings')!=b.get('servings'):
        raise ValueError('Context mismatch')
    if a.get('solids') or b.get('solids'):
        def identity(manifest):
            return sorted((v['mesh'],v['ingredient'],v['volume_cc']) for v in manifest['parts'].values())
        if identity(a)!=identity(b):
            raise ValueError("Different ingredient-to-mesh mapping")
        with np.load(Path(left)/'solids.npz') as x,np.load(Path(right)/'solids.npz') as y:
            for field in ('names','vertex_offsets','triangle_offsets','vertices_m','triangles'):
                if not np.array_equal(x[field],y[field]):
                    raise ValueError(f'Different food solids ({field})')
            if 'packing' in a or 'packing' in b:
                for field in ('support_vertices_m','support_triangles'):
                    if not np.array_equal(x[field],y[field]):
                        raise ValueError(f'Different supports ({field})')
            for field in ('guest_vertices_m','guest_triangles'):
                if (field in x or field in y) and not (field in x and field in y and np.array_equal(x[field],y[field])):
                    raise ValueError('Different neighboring supports')
            if a.get('layout')==b.get('layout') and not np.array_equal(x['local_to_world_m'],y['local_to_world_m']):
                raise ValueError('Different transforms')
    if a['layout']==b['layout'] and abs(a['view']-b['view'])==1 and ('flow' in a or 'flow' in b):
        for source,target in ((a,b),(b,a)):
            direction='next' if target['view']>source['view'] else 'prev'
            link=source['flow']['links'][direction]
            if any(link[key]!=target['camera'][key] for key in ('width','height','K','cv_camera_to_world_m')):
                raise ValueError('Flow links to the wrong view')
    if 'sequence' in a['camera'] or 'sequence' in b['camera']:
        if a['camera'].get('rig')!=b['camera'].get('rig'): raise ValueError('Camera rig changed')
        for section,keys in [('camera',('sensor_height_mm','full_sensor_height_mm','digital_crop','readout_s',
                                        'exposure_s','aperture','stabilization')),
                             ('isp',('smoothing_px','lateral_ca_sites','read_noise_e','jpeg_quality','wb')),
                             ('depth',('footprint_sigma_px',))]:
            if any(a[section][key]!=b[section][key] for key in keys): raise ValueError('Sequence calibration changed')
        for key in ('profile','fps','nominal_lens_mm'):
            if a['camera']['sequence'][key]!=b['camera']['sequence'][key]: raise ValueError('Sequence mismatch')
    if a['view']==b['view'] and a['camera']!=b['camera']: raise ValueError('different camera')
    if a.get('layout','grouped')==b.get('layout','grouped') and a['parts']!=b['parts']: raise ValueError('different poses')
    if a.get('layout','grouped')!=b.get('layout','grouped') and a['parts']==b['parts']: raise ValueError('unchanged poses')
    if verbose: print('Paired meal',a['seed'],a['totals'])


if __name__=='__main__':
    for p in sys.argv[1:]: print(validate(p))
    matched(*sys.argv[1:])
