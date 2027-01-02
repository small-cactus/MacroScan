"""Independent invariants. Never silently accept a misregistered or incomplete training sample."""
import json
from pathlib import Path
from collections import defaultdict
import numpy as np
from PIL import Image
from sensor import rays

TABLE={row[0]:row[1:] for row in json.loads(
    (Path(__file__).resolve().parents[2]/'service/sr.json').read_text())}
NAMES=('kcal','protein_g','carbs_g','fat_g','fiber_g','sodium_mg')


def require(ok, message):
    if not ok: raise ValueError(message)


def nutrition_source(info,grams):
    """Recompute concentration from reported component weights and USDA."""
    if 'recipe' not in info:
        name,*per100=TABLE[info['fdc_id']]
        require(name==info['food'],'incorrect nutrient description')
        return per100
    r=info['recipe']
    parts=r['components']
    codes=[v['fdc_id'] for v in parts]
    require(r['method']=='homogeneous_water_loss_v1' and info['fdc_id'] is None
            and info['food']==info['name'] and len(set(codes))==len(parts)>=2,'mixture source')
    inputs=np.asarray([c['input_g'] for c in parts],float)
    retained=np.asarray([c['retained_g'] for c in parts],float)
    proportion=np.asarray([c['parts_by_mass'] for c in parts],float)
    lost=r['evaporated_g']
    require(np.isfinite(inputs).all() and np.isfinite(proportion).all() and
            np.all(inputs>0.) and np.all(proportion>0.) and np.all(retained>=-1.e-10)
            and lost>=0. and r['water_loss_parts']>=0.,'invalid batch masses')
    np.testing.assert_allclose(inputs/inputs.sum(),proportion/proportion.sum(),rtol=1.e-10)
    np.testing.assert_allclose(lost/inputs.sum(),r['water_loss_parts']/proportion.sum(),rtol=1.e-10)
    np.testing.assert_allclose(retained.sum(),grams,rtol=1.e-9)
    np.testing.assert_allclose(inputs.sum()-lost,grams,rtol=1.e-9)
    np.testing.assert_allclose(inputs-retained,lost*(np.asarray(codes)==174158),atol=1.e-10)
    src=[]
    for c in parts:
        desc,*values=TABLE[c['fdc_id']]
        require(desc==c['food'] and None not in values,'wrong recipe component')
        np.testing.assert_array_equal(values,[c['per_100g'][k] for k in NAMES])
        src.append(values)
    return inputs@np.asarray(src)/grams


def check_slices(label):
    """Every primary solid must belong to one slice and exactly one rim
    record per slice must refer to a real, separately removable crust."""
    baking=label['solver']
    groups=baking['slices']
    require(len(groups)==baking['served_count'] and
            0<len(groups)<=baking['whole_count'] and
            baking['whole_count'] in (6,8),'pizza cut count')
    seen=set()
    angle=0.
    for i,unit in enumerate(groups,1):
        ids=unit['pieces']
        rim=unit['rim']
        require(unit['id']==i and len(set(ids))==len(ids) and not seen.intersection(ids)
            and rim in ids and unit['angle_rad']>0.,'pizza slice references')
        angle+=unit['angle_rad']
        seen.update(ids)
        def mass(part):
            row=label['parts'][str(part)]
            return row['volume_cc']*label['ingredients'][str(row['ingredient'])]['density_g_cc']
        require(label['parts'][str(rim)]['mesh'].startswith('outer crust'),'pizza rim reference')
        np.testing.assert_allclose([unit['grams'],unit['rim_g']],[sum(map(mass,ids)),mass(rim)],rtol=1.e-10)
    target={int(i) for i,k in label['parts'].items() if label['ingredients'][str(k['ingredient'])]['target']}
    require(seen==target,'unassigned or extra pizza parts')
    if len(groups)==baking['whole_count']: np.testing.assert_allclose(angle,2.*np.pi)
    else: require(angle<2.*np.pi,'remaining pizza angle')


def check_portions(label,gt,depth):
    target={int(i) for i,p in label['parts'].items() if label['ingredients'][str(p['ingredient'])]['target']}
    mapping=np.zeros(32768,dtype='uint16')
    group_totals=np.zeros(7)
    for index,g in enumerate(label['portions'],1):
        ids=g['parts']
        require(g['id']==index and g['name'] and ids and len(set(ids))==len(ids) and
                set(ids)<=target and not mapping[ids].any(),'bad portion assignments')
        mapping[ids]=index
        for name,subset in g['removable'].items():
            require(name and subset and set(subset)<=set(ids) and len(set(subset))==len(subset),
                    'invalid removable pieces')
        if label['recipe']=='pizza':
            row=label['solver']['slices'][index-1]
            require(set(row['pieces'])==set(ids) and g['removable']==dict(crust=[row['rim']]),'wrong slice')
        if label['recipe']=='salad':
            solver=label['solver']
            keys=dict(solver['toppings'],dressing=solver['dressing']['food'])
            require(index==1 and set(ids)==target and set(g['removable'])==set(keys),'salad components')
            for name,key in keys.items():
                removed={i for i in ids if label['parts'][str(i)]['ingredient']==key}
                require(removed==set(g['removable'][name]),'salad omission')
        if label['recipe']=='toast':
            recipe=label['solver']
            expected={'bread':recipe['bread']['bread_id']}
            if recipe['egg']:
                egg=recipe['egg']
                expected['yolk']=egg['yolk']
                a,y=(label['ingredients'][str(egg[c])] for c in ('albumen','yolk'))
                require(a['target'] and y['target'] and y['fdc_id']==172184 and
                        {172183,171413}<={v['fdc_id'] for v in a['recipe']['components']},
                        'incorrect egg nutrients')
                np.testing.assert_allclose([a['volume_cc'],y['volume_cc']],
                                           [egg['albumen_cc'],egg['yolk_cc']],rtol=1.e-9)
            if recipe['avocado']: expected['avocado']=recipe['avocado']['ingredient']
            sides=set(recipe.get('greens',{}).get('ingredients',{}).values())
            if index==2: expected={}
            members={i for i in target if (label['parts'][str(i)]['ingredient'] in sides)==(index==2)}
            require(set(ids)==members and set(g['removable'])==set(expected),'toast components')
            for name,k in expected.items():
                must={i for i in ids if label['parts'][str(i)]['ingredient']==k}
                require(must==set(g['removable'][name]),'toast omission')
        if label['recipe']=='burger' and index==1:
            solver=label['solver']
            require(ids==solver['burger_parts'] and g['removable']==dict(bun=solver['bun_parts']),'wrong bun')
        amounts=np.zeros(7)
        for j in ids:
            p=label['parts'][str(j)]
            par=label['ingredients'][str(p['ingredient'])]
            share=p['volume_cc']/par['volume_cc']
            amounts+=np.array([par['nutrition'][n] for n in ('grams',*NAMES)])*share
        np.testing.assert_allclose(amounts,[g['totals'][n] for n in ('grams',*NAMES)],rtol=1.e-9)
        group_totals+=amounts
    require(set(np.flatnonzero(mapping))==target,'missing portion')
    np.testing.assert_allclose(group_totals,[label['totals'][n] for n in ('grams',*NAMES)],rtol=1.e-9)
    for data in (gt,depth):
        require(np.array_equal(data['portion_id'],mapping[data['object_id']]),'portion mask')
        require(np.array_equal(data['portion_id']>0,data['serving_id']==1),'wrong portion target')


def check_servings(label,gt,depth):
    records=label['ingredients']
    props=label['context']['props']
    allowed={'meal',*(k for k,v in props.items() if v['ingredients'])}
    seen=set()
    lookup=np.zeros(len(records)+1,dtype=int)
    for key,row in label['servings'].items():
        role=row['role']
        require(role in allowed and role not in seen and int(key)>0,'unknown serving')
        require((key=='1')==(role=='meal'),'wrong main plate')
        seen.add(role)
        want=([int(i) for i,v in records.items() if v['target']] if key=='1' else props[role]['ingredients'])
        require(row['ingredients']==want and bool(want) and all(lookup[i]==0 for i in want),'serving references')
        lookup[want]=int(key)
        for name in ('grams',*NAMES):
            expected=sum(records[str(i)]['nutrition'][name] for i in want)
            np.testing.assert_allclose(row['totals'][name],expected,rtol=1.e-9)
    require(seen==allowed and np.all(lookup[1:]>0),'missing serving')
    for data in (gt,depth):
        require(np.array_equal(data['serving_id'],lookup[data['ingredient_id']]),'serving mask')
    require(np.array_equal(gt['target'],gt['serving_id']==1),'primary serving')


def check_leaf_coatings(label,vertices,poses):
    """Check each dose against its own solid and original support vertices."""
    dressing=label['solver']['dressing']
    rows=dressing['patches']
    parts=label['parts']
    leaves=set(dressing['leaf_ingredients'].values())
    ingredient=dressing['food']
    actual={int(i) for i,p in parts.items() if p['ingredient']==ingredient}
    require(dressing['method']=='tossed_v1' and rows and
            len(rows)==len(actual)==len(set(item['leaf'] for item in rows)) and
            {row['coat'] for row in rows}==actual,'missing or repeated salad film')
    for row in rows:
        leaf=parts[str(row['leaf'])]
        shell=parts[str(row['coat'])]
        require(leaf['ingredient'] in leaves and leaf['ingredient']!=ingredient,'attached to wrong ingredient')
        require(np.array_equal(poses[row['leaf']-1],poses[row['coat']-1]),'detached dressing')
        np.testing.assert_allclose(row['dose_cc'],shell['volume_cc'],rtol=.00025,atol=1.e-6)
        v=vertices(leaf['mesh'])
        coat=vertices(shell['mesh'])
        n=len(coat)//2
        require(n*2==len(coat) and np.array_equal(coat[:n,:2],coat[n:,:2]) and
                (coat[:n,2]<coat[n:,2]).all(),'inverted dressing')
        # Whole wet vertices remain first in vertex-index order. Extra
        # contour vertices interpolate along leaf edges at the wet boundary.
        anchors=v[len(v)//2:]
        xy=np.flatnonzero((anchors[:,:2]==coat[0,:2]).all(1))
        require(len(xy)==1 and abs(coat[0,2]-anchors[xy[0],2]-.000008)<3.e-8,
                'wrong leaf under dressing')


def check_solids(path,label):
    """Check topology, orientation, volumes and pose correspondence without Blender."""
    with np.load(path) as data:
        names=data['names'].tolist()
        vo,to=data['vertex_offsets'],data['triangle_offsets']
        verts,faces=data['vertices_m'],data['triangles']
        require(len(vo)==len(to)==len(names)+1 and vo[0]==to[0]==0 and
                vo[-1]==len(verts) and to[-1]==len(faces),'geometry offsets')
        require(len(set(names))==len(names) and set(names)=={p['mesh'] for p in label['parts'].values()},'mesh inventory')
        coatings={p['mesh']:p['coating'] for p in label['parts'].values() if 'coating' in p}
        volumes={}
        for j,name in enumerate(names):
            v=verts[vo[j]:vo[j+1]].astype(np.float64)
            f=faces[to[j]:to[j+1]]
            require(np.isfinite(v).all() and f.min()>=0 and f.max()<len(v),'mesh bounds')
            # A consistently wound closed surface has each directed edge once
            # and its reverse once. Encode a pair of indices with 64-bit math.
            a=f.astype(np.int64).ravel()
            b=f[:,[1,2,0]].ravel().astype(np.int64)
            forward=np.sort(a*len(v)+b)
            require((np.diff(forward)>0).all() and np.array_equal(forward,np.sort(b*len(v)+a)),
                    'mesh is open or inconsistently wound: '+name)
            p,q,r=v[f].transpose(1,0,2)
            normal=np.cross(q-p,r-p)
            vol=np.sum(normal*(p+q+r)/3)*1e6/6
            require(vol>0,'mesh volume')
            volumes[name]=vol
            if name in coatings:
                film=coatings[name]
                n=len(v)//2
                absorption=np.asarray(film['attenuation_rgb_per_mm'])
                require(film['model']=='single_interface' and 1.<film['ior']<2.
                        and absorption.shape==(3,) and np.all(np.isfinite(absorption))
                        and np.all(absorption>=0.),'film optics')
                require(len(v)==n*2 and np.array_equal(v[:n,:2],v[n:,:2]),'film faces')
                thickness=(v[n:,2]-v[:n,2])*1000.
                require((thickness>0.).all(),'inverted coating')
                np.testing.assert_allclose([thickness.min(),thickness.max()],film['thickness_mm'],atol=2.e-5)
        poses=data['local_to_world_m']
        ids=data['part_id'].tolist()
        require(ids==sorted(map(int,label['parts'])) and poses.shape==(len(ids),4,4),'pose IDs')
        if label.get('recipe')=='salad':
            lookup={name:i for i,name in enumerate(names)}
            def vertices(name):
                j=lookup[name]
                return verts[vo[j]:vo[j+1]]
            check_leaf_coatings(label,vertices,poses)
        R=poses[:,:3,:3]
        np.testing.assert_allclose(np.linalg.det(R),1.,atol=2e-6)
        np.testing.assert_allclose(R.transpose(0,2,1)@R,np.broadcast_to(np.eye(3),R.shape),atol=2e-6)
        np.testing.assert_allclose(poses[:,3,:],np.broadcast_to([0,0,0,1],(len(ids),4)))
        if 'packing' in label:
            from packing import gate
            base,shell=data['support_vertices_m'],data['support_triangles']
            require(base.ndim==shell.ndim==2 and shell.shape[1]==base.shape[1]==3 and
                    np.isfinite(base).all() and shell.min()>=0 and shell.max()<len(base),'invalid support')
            gate(label,label['packing'])
            if 'guest' in label.get('context',{}).get('props',{}):
                require('guest_packing' in label,'Missing neighboring meal audit')
                shell=data['guest_vertices_m']
                tri=data['guest_triangles']
                require(shell.ndim==tri.ndim==2 and shell.shape[1]==tri.shape[1]==3 and
                        np.isfinite(shell).all() and tri.min()>=0 and tri.max()<len(shell),'neighboring support')
                gate(label,label['guest_packing'],guest=True)
        parts=[label['parts'][str(k)] for k in ids]
        if all('euler_xyz_rad' in p for p in parts):
            e=np.asarray([p['euler_xyz_rad'] for p in parts]).T
            x,y,z=np.cos(e)
            a,b,c=np.sin(e)
            expected=np.array([[z*y,z*b*a-c*x,z*b*x+c*a],
                               [c*y,c*b*a+z*x,c*b*x-z*a],[-b,y*a,y*x]]).transpose(2,0,1)
            np.testing.assert_allclose(R,expected,atol=2.e-6)
        np.testing.assert_allclose(poses[:,:3,3]*1000,[p['center_mm'] for p in parts],atol=.0002)
        np.testing.assert_allclose([volumes[p['mesh']] for p in parts],[p['volume_cc'] for p in parts],rtol=1e-8)


def check_part_mass(data,label,grams,objects):
    """Reconstruct the ingredient channels from independent part rows."""
    parts=label['parts']
    count=len(parts)
    _,h,w=grams.shape
    require(label['mass']['parts']=='row_major_sparse_v1','unknown mass rows')
    np.testing.assert_array_equal(data['part_id'],np.arange(1,count+1))
    np.testing.assert_array_equal(data['part_visible_pixels'],
        np.bincount(objects.ravel(),minlength=count+1)[1:count+1])
    keys=data['part_ingredient_id']
    np.testing.assert_array_equal(keys,[parts[str(i+1)]['ingredient'] for i in range(count)])
    start=data['part_offsets']
    px=data['part_pixels']
    g=data['part_grams']
    require(start.shape==(count+1,) and px.ndim==1 and g.ndim==1 and start.dtype.kind=='i'
            and px.dtype.kind=='i' and len(g)==len(px)==start[-1] and start[0]==0
            and np.all(np.diff(start)>=0) and np.all((px>=0)&(px<w*h))
            and np.isfinite(g).all() and np.all(g>0),'invalid sparse part mass')
    cropped=data['part_outside_g']
    within=data['part_in_frame_g']
    require(cropped.shape==within.shape==(count,) and np.all(cropped>=0.) and np.all(within>=0.),
            'invalid part totals')
    total=np.zeros(count)
    expected=np.empty(count)
    for key,channel in enumerate(grams,1):
        density=label['ingredients'][str(key)]['density_g_cc']
        field=np.zeros(h*w,'d')
        for i in np.flatnonzero(keys==key):
            a,b=start[i:i+2]
            idx=px[a:b]
            require(np.all(idx[1:]>idx[:-1]),'unordered or duplicated part pixel')
            field[idx]+=g[a:b]
            total[i]=g[a:b].sum(dtype=float)
            expected[i]=density*parts[str(i+1)]['volume_cc']
        np.testing.assert_allclose(field,channel.ravel(),atol=1.e-10,rtol=3.e-6)
    np.testing.assert_allclose(total,within,rtol=1.e-6,atol=1.e-8)
    np.testing.assert_allclose(total+cropped,expected,rtol=2.e-6,atol=1.e-7)


def check_mass(folder,label,front,objects):
    h,w=front.shape
    records=label['ingredients']
    n=len(records)
    with np.load(folder/'mass.npz') as data:
        np.testing.assert_array_equal(data['ingredient_id'],np.arange(1,n+1))
        np.testing.assert_array_equal(data['K'],label['camera']['K'])
        grams=data['grams']
        if 'parts' in label['mass']: check_part_mass(data,label,grams,objects)
        require(grams.shape==(n,h,w) and np.isfinite(grams).all() and grams.min()>=0.,'invalid dense mass')
        require(np.all(data['outside_g']>=0),'negative cropped mass')
        reconstructed=grams.sum(axis=(1,2),dtype=np.float64)
        np.testing.assert_allclose(reconstructed,data['in_frame_g'],atol=1.e-7,rtol=2.e-6)
        expected=[records[str(k+1)]['nutrition']['grams'] for k in range(n)]
        np.testing.assert_allclose(reconstructed+data['outside_g'],expected,atol=1e-5,rtol=2.e-6)
        for i,g in enumerate(grams):
            covered=g[(front!=0)&(front!=i+1)].sum(dtype=np.float64)
            np.testing.assert_allclose(covered,data['behind_other_food_center_g'][i],atol=1e-7,rtol=2.e-6)
            # A frontmost solid seen at a pixel center must contribute
            # positive integrated mass to that pixel. Allow tiny edge hits.
            visible=g[front==i+1]
            require(np.count_nonzero(visible==0)<=max(1,len(visible)*.0002),'mass registration')


def check_device(folder,label):
    cam=label['camera']
    rig=cam.get('rig',{})
    strobe=rig.get('mode')=='flash'
    require((folder/'flash.exr').is_file()==strobe,'missing or stray pulse exposure')
    require((folder/'flash.blend').is_file()==(strobe and 'editable' in label),'flash archive')
    require(label.get('editable_pulse')==('flash.blend' if strobe and 'editable' in label else None),
            'pulse archive key')
    if not rig: return
    require(rig['model']=='case-dual-v1' and rig['mode'] in ('torch','flash','off'),'device light')
    require(len(rig['emitters'])==2,'LED pair')
    for led in rig['emitters']:
        require(0<led['diameter_mm']<3 and 0<=led['peak_watts']<10 and
                (led['peak_watts']==0)==(rig['mode']=='off'),'LED power')
        require(np.isfinite(led['offset_mm']).all() and all(0<c<=1 for c in led['rgb']),'LEDs')
    if strobe:
        # The opening of the last row and the closing of the first row bound
        # the common exposure interval. Test both pulse edges against it.
        margin=(cam['exposure_s']-cam['readout_s'])/2
        require(rig['pulse_s']>0 and abs(rig['center_s'])+rig['pulse_s']/2<margin,'row banding')
        np.testing.assert_allclose(rig['duty']*cam['exposure_s'],rig['pulse_s'])
        require(label['isp']['registered_exposures']==1,'flash fusion')
    else:
        require(rig['duty']==float(rig['mode']=='torch') and rig['pulse_s']==0,'continuous light')


def validate(path):
    folder=Path(path)
    label=json.loads((folder/'scene.json').read_text())
    if label.get('recipe')=='pizza': check_slices(label)
    if label.get('recipe')=='pasta':
        from check_transfer import composition
        composition(label)
    if 'editable' in label:
        require(label['editable']=='scene.blend' and (folder/'scene.blend').is_file(),'missing editable scene')
    if 'solids' in label: check_solids(folder/'solids.npz',label)
    if 'flow' in label:
        import flow
        flow.validate(folder,label)
    check_device(folder,label)
    cam=label['camera']
    w,h=cam['width'],cam['height']
    if cam.get("shutter")=='top_to_bottom':
        require(0.<cam['exposure_s']<cam['exposure_s']+cam['readout_s']<2/24,'shutter sampling')
        require(27.<=cam['elevation_deg']<=73.,'elevation')
        f=h*cam['lens_mm']*cam['digital_crop']/cam['full_sensor_height_mm']
        np.testing.assert_allclose(cam['K'],[[f,0,w*.5],[0,f,h*.5],[0,0,1]],rtol=2e-6)
        if 'sequence' in cam:
            seq=cam['sequence']
            i,fps=seq['index'],seq['fps']
            require(i==label['view'] and i>=0 and 1<=fps<=60,'invalid clock')
            t=i/fps
            dt=cam['exposure_s']+cam['readout_s']
            require(dt<1/fps and seq['profile']=='handheld-v1','exposure interval')
            np.testing.assert_allclose([seq['timestamp_s'],seq['first_open_s'],seq['last_close_s'],
                                        label['depth']['timestamp_s']],[t,t-dt/2,t+dt/2,t],atol=1.e-9)
            nominal=seq['nominal_lens_mm']
            np.testing.assert_allclose(cam['lens_mm'],nominal/(1.-nominal*.001/cam['focus_m']))
        trajectory=cam['trajectory']
        np.testing.assert_allclose([sample['seconds'] for sample in trajectory],[-1/24,0,1/24])
        xyz=np.asarray([sample['location_m'] for sample in trajectory])
        np.testing.assert_allclose(xyz[1],np.array(cam['cv_camera_to_world_m'])[:3,3],atol=1e-6)
        np.testing.assert_allclose((xyz[2]-xyz[0])*12,cam['velocity_m_s'],atol=3e-6)
        np.testing.assert_allclose(np.linalg.norm([s['rotation_wxyz'] for s in trajectory],axis=1),1,atol=2e-6)
    with Image.open(folder/'photo.jpg') as img:
        require(img.size==(w,h),'photo shape')
        img.verify()
    if label['isp'].get('mosaic')=='RGGB':
        with np.load(folder/'sensor.npz') as raw:
            bayer=raw['bayer12']
            require(bayer.shape==(2*h,2*w) and bayer.dtype==np.uint16 and bayer.max()<4096,"invalid sensor")
            if 'ray_grid' in label['isp']:
                np.testing.assert_allclose(raw['K'],np.diag([2,2,1])@cam['K'])
                expected=((np.arange(2*h)+.5)/(2*h)-.5)*cam['readout_s']
                np.testing.assert_allclose(raw['row_center_s'],expected)
                site=label['isp']['ray_grid']=='photosites'
                import OpenEXR
                for path in [folder/'rgb.exr',*folder.glob('flash.exr')]:
                    with OpenEXR.File(str(path),header_only=True) as file:
                        lo,hi=file.header()['dataWindow']
                        require(tuple(hi-lo+1)==((2*w,2*h) if site else (w,h)),'ray grid')
                require(len(label['isp']['psf_sigma_rggb_sites'])==(4 if site else 0),'optical sampling')
    mass=defaultdict(float)
    count=defaultdict(int)
    for p in label['parts'].values():
        key=str(p['ingredient'])
        require(key in label['ingredients'] and p['volume_cc']>0,'part')
        mass[key]+=p['volume_cc']*label['ingredients'][key]['density_g_cc']
        count[key]+=1
    if 'props' in label.get('context',{}) and all('ingredients' in prop for prop in label['context']['props'].values()):
        refs=[k for val in label['context']['props'].values() for k in val['ingredients']]
        expected={int(i) for i,item in label['ingredients'].items() if not item['target']}
        require(len(refs)==len(expected) and set(refs)==expected,'context references')
    totals=np.zeros(7)
    for key,info in label['ingredients'].items():
        require(count[key]==info['count']>0,'ingredient count')
        per100=nutrition_source(info,mass[key])
        require(info['density_g_cc']>0 and info['volume_cc']>0,'invalid material')
        np.testing.assert_allclose(info['volume_cc']*info['density_g_cc'],mass[key],rtol=1e-9)
        np.testing.assert_allclose([info['per_100g'][n] for n in NAMES],per100)
        amounts=np.array([100,*per100])*mass[key]*.01
        np.testing.assert_allclose(amounts,[info['nutrition'][i] for i in ('grams',*NAMES)],rtol=1e-9)
        if info['target']: totals+=amounts
    np.testing.assert_allclose(totals,[label['totals'][i] for i in ('grams',*NAMES)],rtol=1e-9)
    with np.load(folder/'ground_truth.npz') as gt, np.load(folder/'depth.npz') as depth:
        if 'trajectory' in cam:
            for key in ['roughness','metallic','coat','base_color']:
                field=gt[key]
                require(field.shape[:2]==(h,w) and np.isfinite(field).all() and field.min()>=-1e-5 and field.max()<=1.00001,'bad '+key)
        ids=gt['object_id']
        require(ids.shape==(h,w),'object index')
        require(set(np.unique(ids)) <= {0,*map(int,label['parts']),*label['background'].values()},'unknown object')
        z=gt['z_mm']
        require(z.shape==(h,w) and np.isfinite(z).all() and z.min()>=0,'Z')
        require(np.all(z[gt['target']]>0),'hole inside target')
        if 'material_passes' in label:
            mask=gt['target']
            require(mask.shape==(h,w) and mask.dtype==np.bool_,'target extent')
            for key in ('transmission','subsurface_weight','ior','subsurface_scale_m'):
                v=gt[key]
                maximum=4. if key=='ior' else 1.
                require(v.shape==(h,w) and np.isfinite(v).all() and v.min()>=0 and
                        v.max()<=maximum+1.e-5,'material '+key)
            require(np.all(gt['ior'][mask]>=1.),'material IOR')
            for key in ('normal_world','normal_face_world','normal_smooth_world','normal_detail_world'):
                v=gt[key]
                require(v.shape==(h,w,3) and np.isfinite(v).all(),'normal '+key)
                require(np.all(np.abs(np.linalg.norm(v[mask],axis=1)-1.)<.002),'normalization '+key)
            # The shader provides the hit position independently of depth.
            # Confirm all target pixels refer to the same physical surface.
            pose=np.asarray(cam['cv_camera_to_world_m'])
            pts=gt['position_world_m']
            require(pts.shape==(h,w,3) and np.isfinite(pts).all(),'invalid position map')
            expected=(rays(cam)[mask]*z[mask,None]*.001)@pose[:3,:3].T+pose[:3,3]
            error_mm=np.linalg.norm(pts[mask]-expected,axis=1)*1000
            require(np.all(error_mm<.02+.00006*z[mask]),'geometric registration')
        target_area=gt['target'].mean()
        require(.025<target_area<.93,'framing')
        counter=ids==label['background']['counter']
        pose=np.array(cam['cv_camera_to_world_m'])
        np.testing.assert_allclose(pose[:3,:3].T@pose[:3,:3],np.eye(3),atol=1e-5)
        # Reproject onto the known plane, excluding the bevel at the far edges.
        truth=rays(cam)
        world_z=(truth@pose[2,:3])*z+pose[2,3]*1000
        error=float(np.median(np.abs(world_z[counter]))) if counter.any() else None
        if error is not None: require(error<.04,'bad pinhole convention')
        require(depth['clean_mm'].shape==depth['sensor_mm'].shape==(256,192),'depth grid')
        require(set(np.unique(depth['confidence'])) <= {0,1,2},'confidence')
        require(np.array_equal(np.isfinite(depth['sensor_mm']),depth['valid']),'invalid pixels')
        np.testing.assert_allclose(np.diag([w/192,h/256,1])@depth['K'],cam['K'])
        ing=gt['ingredient_id']
        if 'mass' in label: check_mass(folder,label,ing,ids)
        mapping=np.zeros(65536,dtype=np.uint16)
        for k,p in label['parts'].items(): mapping[int(k)]=p['ingredient']
        if 'depth' in label:
            require((folder/'native.exr').is_file(),'missing native rays')
            native_ids=depth['object_id']
            require(set(np.unique(native_ids)) <= {0,*map(int,label['parts']),*label['background'].values()},'native object')
            require(np.array_equal(depth['ingredient_id'],mapping[native_ids]),'native ingredient')
            clean=depth['clean_mm']
            require(np.all((clean>=0)&np.isfinite(clean)),'native depth')
            require(np.all(depth['confidence'][~depth['valid']]==0),'invalid confidence')
            require(np.all(depth['sensor_mm'][depth['valid']]>0),'negative depth')
            for key in ['registration_dx_px','registration_dy_px','noise_scale_mm']:
                require(depth[key].shape==clean.shape and np.isfinite(depth[key]).all(),key)
            native_counter=native_ids==label['background']['counter']
            if native_counter.any():
                rays_native=rays(dict(width=192,height=256,K=depth['K']))
                height=(rays_native@pose[2,:3])*clean+pose[2,3]*1000
                require(np.median(np.abs(height[native_counter]))<.04,'native backprojection')
        require(np.array_equal(ing,mapping[ids]),'ingredient provenance')
        if 'servings' in label or 'serving_id' in gt or 'serving_id' in depth:
            check_servings(label,gt,depth)
        if 'portions' in label or 'portion_id' in gt or 'portion_id' in depth:
            check_portions(label,gt,depth)
        require(np.all(gt['kcal_per_g'][ing==0]==0),'background calories')
        targets={int(k) for k,v in label['ingredients'].items() if v['target']}
        require(np.array_equal(gt['target'],np.isin(ing,list(targets))),'target mask')
        for k,info in label['ingredients'].items():
            np.testing.assert_allclose(gt['kcal_per_g'][ing==int(k)],info['per_100g']['kcal']/100,rtol=1e-6)
        return dict(target_fraction=float(target_area),counter_median_error_mm=error,
                    valid_depth_fraction=float(depth['valid'].mean()),target_grams=float(totals[0]))


if __name__=='__main__':
    import sys
    for arg in sys.argv[1:]: print(arg,validate(arg))
