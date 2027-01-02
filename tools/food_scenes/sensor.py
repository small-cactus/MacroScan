"""Forward phone sensor simulation. Noise parameters are hypotheses, not measured device calibration."""
import json
from pathlib import Path
import numpy as np
import cv2
import OpenEXR
from PIL import Image
from depth_response import response
from mass import dense_mass
import portions


def gaussian_filter(a, sigma):
    return cv2.GaussianBlur(a,(0,0),sigma)


def channel(data, name, channels):
    planes=[data['ViewLayer.'+name+'.'+c].pixels for c in channels]
    return np.stack(planes,-1) if len(planes)>1 else planes[0].copy()


def radiance(root,cam):
    """Exposure-average irradiance. Strobe is a separate, synchronous integral."""
    rig=cam.get('rig',{})
    def layer(name):
        with OpenEXR.File(str(root/name),separate_channels=True) as f:
            return channel(f.channels(),'Combined','RGB')
    linear=layer('rgb.exr')
    if rig.get('mode')=='flash':
        pulse=layer('flash.exr')
        if pulse.shape!=linear.shape: raise ValueError('Pulse resolution mismatch')
        linear+=pulse*rig['duty']
    return linear


def srgb(x):
    return np.where(x<.0031308,12.92*x,1.055*np.maximum(0,x)**(1/2.4)-.055)


def develop(xlin,ev,smoothing):
    """Display-referred phone approximation. Leave the linear capture alone.

    Guide the local exposure by the log-luminance image itself. A plain
    Gaussian base bleeds over high-contrast plate edges and can leave
    strong bright outlines around dark subjects.
    """
    y3=np.array([.213,.715,.072],'f')
    w=xlin.shape[1]
    luma=xlin@y3
    black,mid,high=np.percentile(luma,[5.,48.,99.45])
    key=np.clip((.26/max(.01,mid))**.32*(1.1/max(.01,high))**.15,.45,1.65)
    key*=2**ev
    black=max(0.,min(.042,.71*black*key,.17*mid*key))
    xlin=xlin*key
    luma*=key
    log=np.log(np.maximum(luma,.003)+.035)
    width=(w//14)*2+1
    def box(x): return cv2.boxFilter(x,-1,(width,width))
    mu=box(log)
    var=np.maximum(0,box(log**2)-mu**2)
    weight=var/(var+.25)
    base=box(weight)*log+box((1-weight)*mu)
    # Limit the shadow lift near the noise floor. Apply a common toe to
    # all channels so that removing the black point preserves hue.
    stops=np.clip(np.log(.34)-base,-.93,.97)
    brighten=np.exp(.31*stops*np.clip(luma/.112,0.,1.))
    xx=np.maximum(luma,.0001)
    toe=np.minimum(xx/max(black*1.11,.0001),1.)
    xlin=np.maximum(xlin,0)*(brighten*(1.-toe*black/xx)/(1.-black))[...,None]
    xlin=np.minimum(xlin,.495)+.595*(-np.expm1(-np.maximum(xlin-.495,0)/.595))
    xlin=srgb(xlin)
    lum=xlin@y3
    # Reduce chroma gain for colors that are already vivid. Confine
    # sharpening to fine luminance structure with soft overshoot limits.
    amplitude=np.clip((np.ptp(xlin,axis=2)-.07)*2.,0,1)
    xlin=lum[...,None]+(xlin-lum[...,None])*(1.1-.17*amplitude[...,None])
    xlin=gaussian_filter(xlin,smoothing)
    high=lum-gaussian_filter(lum,.78)
    medium=lum-gaussian_filter(lum,2.9)
    xlin+=(.096*np.tanh((high*1.17-medium*.04)/.096))[...,None]
    return xlin,float(black),float(key)


def phone(linear, cam, rng, *, photons=None):
    # Incident radiance weighed by aperture, integration time and field angle.
    h,w=cam.get('height',linear.shape[0]),cam.get('width',linear.shape[1])
    native=linear.shape==(2*h,2*w,3)
    if not native and linear.shape!=(h,w,3): raise ValueError("Unexpected exposure dimensions")
    if not np.isfinite(linear).all(): raise ValueError("Invalid radiance")
    y,x=np.mgrid[0:h,0:w].astype('f')
    fx=cam['K'][0][0]
    frame=cam['exposure_s']/(cam['aperture']**2)
    # Cycles radiance is scene-relative. Calibrate throughput before clipping,
    # since lowering digital gain cannot recover a saturated color channel.
    photons_per_unit=1.5e5*frame
    highlights=max(.02,np.percentile(linear@np.array([.213,.715,.072],'f'),97.5))
    gain=np.clip(5200/(highlights*photons_per_unit),.05,36)
    r2=((x+.5-w/2)**2+(y+.5-h/2)**2)/fx**2
    falloff=(1+r2)**-2
    # Sensor channels, finite well capacity and photon shot/read noise.
    efficiency=np.asarray([.68,1.,.60],dtype='f')
    full_well=12500
    read_noise=float(rng.uniform(1.4,3.6))
    # A 2x2 RGGB block for each output sample. Keep frame one as a
    # genuine single-exposure mosaic even when the rendered JPEG is fused.
    burst=1 if cam.get('rig',{}).get('mode')=='flash' else int(np.clip(np.ceil(gain*1.25),2,9))
    merged=np.zeros((2*h,2*w),dtype=np.float32)
    # The pitch is relative to the selected render resolution, not the
    # hardware resolution of any particular phone. Use a Gaussian-equivalent
    # approximation to the diffraction core, then small transverse color error.
    pitch_um=cam.get('sensor_height_mm',7.1)*1000/(2*h)
    lateral=float(rng.uniform(-.19,.24)) if native else 0.
    psf=[]
    lens=cam['aperture']
    field_radius2=(w*w+h*h)*.25/fx**2
    raw=np.empty((2*h,2*w),np.uint16)
    noise=np.random.default_rng(rng.integers(1<<62)) if photons is None else photons
    for row,col,c in [(0,0,0),(0,1,1),(1,0,1),(1,1,2)]:
        if native:
            sigma=np.hypot(.16,.42*lens*(.63,.54,.46)[c]/pitch_um)
            psf.append(float(sigma))
            # The red and blue displacement is radial in the image plane.
            # Measure residual aberration after nominal lens correction.
            source=linear[...,c]
            if sigma>.23: source=gaussian_filter(source,sigma)
            if c==1:
                plane=source[row::2,col::2]
            else:
                factor=lateral*(1 if c==0 else -1)*r2/(field_radius2*np.hypot(w,h))
                plane=cv2.remap(source,2*x+col+(x+.5-.5*w)*2*factor,
                                2*y+row+(y+.5-.5*h)*2*factor,cv2.INTER_LINEAR,
                                borderMode=cv2.BORDER_REPLICATE)
        else:
            plane=cv2.remap(linear[:,:,c],x+(col-.5)*.5,y+(row-.5)*.5,cv2.INTER_LINEAR,
                            borderMode=cv2.BORDER_REPLICATE)
        site_falloff=(1.+((x+.25+.5*col-.5*w)**2+(y+.25+.5*row-.5*h)**2)/fx**2)**-2
        signal=np.clip(plane*efficiency[c]*site_falloff*photons_per_unit,0,full_well)
        def sample(count):
            return noise.poisson(signal*count).astype('f')+noise.normal(0,read_noise*np.sqrt(count),signal.shape).astype('f')
        first=np.clip(np.rint(sample(1)*4095/full_well),0,4095).astype(np.uint16)
        raw[row::2,col::2]=first
        # Sum independent Poisson counts and read variances analytically for
        # the registered exposures. This assumes static, perfectly aligned content.
        combined=first*(full_well/4095)+(sample(burst-1) if burst>1 else 0.)
        merged[row::2,col::2]=np.clip(combined/burst,0,full_well)
    # Demosaic after summing the registered exposures. Preserve the original
    # single-frame measurements separately so training can bypass this ISP.
    codes=np.rint(merged*(65535/full_well)).astype('uint16')
    rgb=cv2.demosaicing(codes,cv2.COLOR_BayerRGGB2RGB_EA)
    linear_rgb=cv2.resize(rgb,(w,h),interpolation=cv2.INTER_AREA).astype('f')*(full_well/65535.)
    xlin=linear_rgb*gain/5200/efficiency/(falloff[...,None]**.86)
    # Stronger chroma smoothing in low light and a weak local detail pass.
    y0=xlin@np.array([.213,.715,.072],'f')
    chroma=xlin-y0[...,None]
    xlin=gaussian_filter(chroma,.73+.058*gain)+y0[...,None]
    # Approximate local HDR tone reproduction using exposure-relative luminance.
    # A robust illuminant estimate blends bright neutrals with gray-edge
    # responses. Color correction precedes tone mapping.
    luma=xlin@np.array([.213,.715,.072],'f')
    near=(luma>.25)&(luma<1.6)&(np.ptp(xlin,axis=2)<.53*luma)
    patch=xlin[near]
    mid=np.median(patch,axis=0) if len(patch)>100 else np.ones(3,dtype='f')
    residual=np.abs(xlin-gaussian_filter(xlin,3.1))
    edge=np.mean(np.minimum(residual, .16)**2,axis=(0,1))**.5
    neutral=mid**.67*np.maximum(edge,.001)**.33
    balance=np.clip(neutral[1]/neutral,.76,1.36)**.77
    wb=rng.uniform(-.027,.027)
    xlin*=balance*np.array([1+wb,1.,1-wb],dtype='f')
    ev=float(rng.normal(0,.122))
    smoothing=float(rng.uniform(.198,.396))
    xlin,black,key=develop(xlin,ev,smoothing)
    quality=int(rng.integers(88,98))
    return np.clip(255*xlin+.5,0,255).astype('uint8'),raw,dict(
        ray_grid="photosites" if native else "output_pixels",site_pitch_um=pitch_um,
        psf_sigma_rggb_sites=psf,lateral_ca_sites=lateral,demosaic="edge_aware_rggb",
        tone_curve="guided-log-1",exposure_offset_ev=ev,black_level=black,tone_gain=key,
        mosaic="RGGB", white_balance=balance.tolist(), clipped_fraction=float((raw==4095).mean()), registered_exposures=burst, full_well_e=full_well, read_noise_e=read_noise, wb=wb, gain=float(gain),jpeg_quality=quality,
        electrons_per_unit=photons_per_unit, efficiency=efficiency.tolist(),smoothing_px=smoothing)


def rays(cam):
    h,w=cam['height'],cam['width']
    y,x=np.mgrid[0:h,0:w].astype('f')
    K=np.array(cam['K'])
    return np.dstack(((x+.5-K[0,2])/K[0,0],(y+.5-K[1,2])/K[1,1],np.ones_like(x))).astype('f')


def lidar(native, cam, rng, *, time_noise=None):
    K=np.diag([192/cam['width'],256/cam['height'],1])@np.array(cam['K'])
    clean=channel(native,'Depth','Z')*1000.
    clean[clean>10000]=0
    normals=channel(native,'Normal','XYZ')
    objects=channel(native,'IndexOB','X').astype(np.uint16)
    albedo=channel(native,'Base','RGB').mean(2)
    specular=np.maximum(channel(native,'Metal','X'),.36*channel(native,'Coat','X'))
    v=rays(dict(width=192,height=256,K=K))@np.array(cam['cv_camera_to_world_m'])[:3,:3].T
    incidence=np.abs(np.sum(normals*v,axis=-1)/np.linalg.norm(v,axis=-1)).astype('f')
    degraded=response(clean,incidence,albedo,specular,rng,time_noise=time_noise)
    return dict(clean_mm=clean,K=K,object_id=objects,**degraded)


def servings(label):
    """Map ingredient IDs, including identical foods on different plates,
    to the meal being logged or to their own independent place setting.
    """
    items=label['ingredients']
    lut=np.zeros(len(items)+1,dtype='uint16')
    primary=[int(k) for k,v in items.items() if v['target']]
    groups=[('meal',primary)]
    groups.extend((k,v['ingredients']) for k,v in label['context']['props'].items() if v['ingredients'])
    data={}
    for index,(role,keys) in enumerate(groups,1):
        if not keys or len(set(keys))!=len(keys) or np.any(lut[keys]):
            raise ValueError('Ambiguous serving')
        lut[keys]=index
        totals={k:sum(items[str(i)]['nutrition'][k] for i in keys) for k in label['totals']}
        data[str(index)]=dict(role=role,ingredients=keys,totals=totals)
    if lut[0]!=0 or not np.all(lut[1:]): raise ValueError('Incomplete serving labels')
    return lut,data


def process(folder):
    dest=Path(folder)
    label=json.loads((dest/'scene.json').read_text())
    cam=label['camera']
    sequence=cam.get('sequence')
    # Keep the optical and readout parameters fixed. Photon counts and read
    # noise are independent. Auto-exposure and neutral balance see each frame.
    index=0 if sequence else label['view']
    rng=np.random.default_rng([label['seed'],index,921])
    photons=np.random.default_rng([label['seed'],label['view'],922]) if sequence else None
    linear=radiance(dest,cam)
    out,raw,isp=phone(linear,cam,rng,photons=photons)
    Image.fromarray(out).save(dest/'photo.jpg',quality=isp['jpeg_quality'],subsampling=0)
    K=np.diag([2.,2.,1.])@np.asarray(cam['K'])
    row_times=((np.arange(len(raw))+.5)/len(raw)-.5)*cam.get('readout_s',0.)
    np.savez_compressed(dest/'sensor.npz',bayer12=raw,K=K,row_center_s=row_times)
    gt=OpenEXR.File(str(dest/'truth.exr'),separate_channels=True).channels()
    depth=channel(gt,'Depth','Z')
    ids=channel(gt,'IndexOB','X').astype(np.uint16)
    normal=channel(gt,'Normal','XYZ')
    albedo=channel(gt,'DiffCol','RGB')
    pbr={}
    if 'ViewLayer.Base.R' in gt:
        pbr=dict(base_color=channel(gt,'Base','RGB'),metallic=channel(gt,'Metal','X'),
                 roughness=channel(gt,'Rough','X'),coat=channel(gt,'Coat','X'))
    if 'ViewLayer.Location.R' in gt:
        pbr.update(ior=channel(gt,'PassIOR','X'),transmission=channel(gt,'PassTransmit','X'),
            subsurface_weight=channel(gt,'Scatter','X'),subsurface_scale_m=channel(gt,'ScatterScale','X'),
            normal_face_world=channel(gt,'Facet','RGB'),normal_smooth_world=channel(gt,'Smooth','RGB'),
            normal_detail_world=channel(gt,'Relief','RGB'),position_world_m=channel(gt,'Location','RGB'))
        label['material_passes']='geometry_and_shading_v2'
    z=depth*1000  # Cycles perspective Z is axial, verified by backprojection.
    z[depth>10]=0.
    parts=np.zeros(32768,dtype=np.uint16)
    nutrients=np.zeros(len(label['ingredients'])+1,dtype='f')
    obj=np.zeros_like(nutrients,dtype=bool)
    for i,part in label['parts'].items(): parts[int(i)]=part['ingredient']
    for i,entry in label['ingredients'].items():
        nutrients[int(i)]=entry['per_100g']['kcal']/100
        obj[int(i)]=entry['target']
    ing=parts[ids]
    group,label['servings']=servings(label)
    label['portions'],portion=portions.index(label)
    np.savez_compressed(dest/'ground_truth.npz',z_mm=z,normal_world=normal,serving_id=group[ing],portion_id=portion[ids],
        diffuse=albedo,object_id=ids,ingredient_id=ing,target=obj[ing],kcal_per_g=nutrients[ing],**pbr)
    native=OpenEXR.File(str(dest/'native.exr'),separate_channels=True).channels()
    shared=np.random.default_rng([label['seed'],index,9701])
    noise_state=(label['seed'],sequence['timestamp_s']) if sequence else None
    grid=lidar(native,cam,shared,time_noise=noise_state)
    native_ing=parts[grid['object_id']]
    np.savez_compressed(dest/'depth.npz',ingredient_id=native_ing,serving_id=group[native_ing],
                        portion_id=portion[grid['object_id']],**grid)
    label['depth']=dict(profile='aligned-depth-v2',unit='mm',width=192,height=256,
                        clean='native pinhole',footprint_sigma_px=float(grid['footprint_sigma_px']))
    if sequence:
        label['depth'].update(profile='aligned-depth-sequence-v1',timestamp_s=sequence['timestamp_s'],sensor_clock='synchronized')
    label['isp']=isp
    label['mass']=dense_mass(dest)
    (dest/'scene.json').write_text(json.dumps(label,indent=1,allow_nan=False))
    return label


if __name__=='__main__':
    import sys
    process(sys.argv[1])
