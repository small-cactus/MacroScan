"""Forward phone sensor simulation. Noise parameters are hypotheses, not measured device calibration."""
import json
from pathlib import Path
import numpy as np
import cv2
import OpenEXR
from PIL import Image
from depth_response import response
from mass import dense_mass


def gaussian_filter(a, sigma):
    return cv2.GaussianBlur(a,(0,0),sigma)


def channel(data, name, channels):
    planes=[data['ViewLayer.'+name+'.'+c].pixels for c in channels]
    return np.stack(planes,-1) if len(planes)>1 else planes[0].copy()


def srgb(x):
    return np.where(x<.0031308,12.92*x,1.055*np.maximum(0,x)**(1/2.4)-.055)


def phone(linear, cam, rng):
    # Incident radiance weighed by aperture, integration time and field angle.
    h,w=linear.shape[:2]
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
    burst=int(np.clip(np.ceil(gain*1.25),2,9))
    merged=np.zeros_like(linear)
    raw=np.empty((2*h,2*w),np.uint16)
    noise=np.random.default_rng(rng.integers(1<<62))
    for row,col,c in [(0,0,0),(0,1,1),(1,0,1),(1,1,2)]:
        plane=cv2.remap(linear[:,:,c],x+(col-.5)*.5,y+(row-.5)*.5,cv2.INTER_LINEAR,
                        borderMode=cv2.BORDER_REPLICATE)
        signal=np.clip(plane*efficiency[c]*falloff*photons_per_unit,0,full_well)
        def sample(count):
            return noise.poisson(signal*count).astype('f')+noise.normal(0,read_noise*np.sqrt(count),signal.shape).astype('f')
        first=np.clip(np.rint(sample(1)*4095/full_well),0,4095).astype(np.uint16)
        raw[row::2,col::2]=first
        # Sum independent Poisson counts and read variances analytically for
        # the registered exposures. This assumes static, perfectly aligned content.
        combined=first*(full_well/4095)+sample(burst-1)
        merged[:,:,c]+=(combined/burst).astype('f')*(.5 if c==1 else 1.)
    xlin=merged*gain/5200/efficiency/(falloff[...,None]**.86)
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
    luma=xlin@np.array([.213,.715,.072],'f')
    # Keep highlight texture even when the frame contains only a few
    # white objects. Limit changes in backlit and dark environments.
    mid,high=np.percentile(luma,[48,99.45])
    key=np.clip((.24/max(.01,mid))**.23*(1./max(.01,high))**.53,.4,1.23)
    key*=2**rng.normal(0,.122)
    xlin*=key
    luma*=key
    # Local contrast stretch and a slight black point with sensor noise.
    base=gaussian_filter(luma,max(1,w/27))
    xlin*=np.clip(((luma+.042)/(base+.042))**.145,.78,1.3)[...,None]
    black=min(.0105,.49*float(np.percentile(np.maximum(luma,0),2.5)))
    xlin=np.maximum(xlin-black,0.)
    xlin*=1./(1.-black)
    # A shoulder with nonzero slope above diffuse white.
    xlin=np.minimum(xlin,.48)+.52*(-np.expm1(-np.maximum(xlin-.48,0)/.52))
    xlin=srgb(xlin)
    lum=xlin@np.array([.213,.715,.072],'f')
    xlin=lum[...,None]+(xlin-lum[...,None])*.94
    smoothing=float(rng.uniform(.22,.44))
    xlin=gaussian_filter(xlin,smoothing)
    high=lum-gaussian_filter(lum,.92)
    medium=lum-gaussian_filter(lum,2.9)
    xlin+=np.clip(high*.57+medium*.16,-.086,.086)[...,None]
    quality=int(rng.integers(88,98))
    return np.clip(255*xlin+.5,0,255).astype('uint8'),raw,dict(
        black_level=float(black),tone_gain=float(key),mosaic="RGGB", white_balance=balance.tolist(), clipped_fraction=float((raw==4095).mean()), registered_exposures=burst, full_well_e=full_well, read_noise_e=read_noise, wb=wb, gain=float(gain),jpeg_quality=quality,
        electrons_per_unit=photons_per_unit, efficiency=efficiency.tolist(),smoothing_px=smoothing)


def rays(cam):
    h,w=cam['height'],cam['width']
    y,x=np.mgrid[0:h,0:w].astype('f')
    K=np.array(cam['K'])
    return np.dstack(((x+.5-K[0,2])/K[0,0],(y+.5-K[1,2])/K[1,1],np.ones_like(x))).astype('f')


def lidar(native, cam, rng):
    K=np.diag([192/cam['width'],256/cam['height'],1])@np.array(cam['K'])
    clean=channel(native,'Depth','Z')*1000.
    clean[clean>10000]=0
    normals=channel(native,'Normal','XYZ')
    objects=channel(native,'IndexOB','X').astype(np.uint16)
    albedo=channel(native,'Base','RGB').mean(2)
    specular=np.maximum(channel(native,'Metal','X'),.36*channel(native,'Coat','X'))
    v=rays(dict(width=192,height=256,K=K))@np.array(cam['cv_camera_to_world_m'])[:3,:3].T
    incidence=np.abs(np.sum(normals*v,axis=-1)/np.linalg.norm(v,axis=-1)).astype('f')
    degraded=response(clean,incidence,albedo,specular,rng)
    return dict(clean_mm=clean,K=K,object_id=objects,**degraded)


def process(folder):
    dest=Path(folder)
    label=json.loads((dest/'scene.json').read_text())
    cam=label['camera']
    rng=np.random.default_rng([label['seed'],label['view'],921])
    linear=channel(OpenEXR.File(str(dest/'rgb.exr'),separate_channels=True).channels(),'Combined','RGB')
    out,raw,isp=phone(linear,cam,rng)
    Image.fromarray(out).save(dest/'photo.jpg',quality=isp['jpeg_quality'],subsampling=0)
    np.savez_compressed(dest/'sensor.npz',bayer12=raw)
    gt=OpenEXR.File(str(dest/'truth.exr'),separate_channels=True).channels()
    depth=channel(gt,'Depth','Z')
    ids=channel(gt,'IndexOB','X').astype(np.uint16)
    normal=channel(gt,'Normal','XYZ')
    albedo=channel(gt,'DiffCol','RGB')
    pbr={}
    if 'ViewLayer.Base.R' in gt:
        pbr=dict(base_color=channel(gt,'Base','RGB'),metallic=channel(gt,'Metal','X'),
                 roughness=channel(gt,'Rough','X'),coat=channel(gt,'Coat','X'))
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
    np.savez_compressed(dest/'ground_truth.npz',z_mm=z,normal_world=normal,
        diffuse=albedo,object_id=ids,ingredient_id=ing,target=obj[ing],kcal_per_g=nutrients[ing],**pbr)
    native=OpenEXR.File(str(dest/'native.exr'),separate_channels=True).channels()
    grid=lidar(native,cam,np.random.default_rng([label['seed'],label['view'],9701]))
    np.savez_compressed(dest/'depth.npz',ingredient_id=parts[grid['object_id']],**grid)
    label['depth']=dict(profile='aligned-depth-v2',unit='mm',width=192,height=256,
                        clean='native pinhole',footprint_sigma_px=float(grid['footprint_sigma_px']))
    label['isp']=isp
    label['mass']=dense_mass(dest)
    (dest/'scene.json').write_text(json.dumps(label,indent=1,allow_nan=False))
    return label


if __name__=='__main__':
    import sys
    process(sys.argv[1])
