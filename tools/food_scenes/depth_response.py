"""Close-range depth response in mm. This is a spatial surrogate for an
aligned depth stream, not a physical calibration of Apple's proprietary ISP.
"""
import cv2
import numpy as np


def blur(a,sigma):
    return cv2.GaussianBlur(a, (0,0), sigma, borderType=cv2.BORDER_REPLICATE)


def temporal(seed,time,index,shape,rate):
    """Interpolate independent noise knots with unit expected variance."""
    q=time*rate
    k=int(np.floor(q))
    theta=.5*np.pi*(q-k)
    def field(t):
        return np.random.default_rng([seed,index,t,5843]).standard_normal(shape,dtype='f')
    return np.cos(theta)*field(k)+np.sin(theta)*field(k+1)


def response(clean, incidence, albedo, specular, rng,*,time_noise=None):
    # A finite, spatially smoothed footprint. Depth discontinuities largely
    # preserve the central return while integrating some of the opposite edge.
    valid=(clean>55)&(clean<5000)&np.isfinite(clean)
    z=np.where(valid,clean,0.).astype('f')
    mask=valid.astype('f')
    def integrate(q,s):
        return blur(q*mask,s)/np.maximum(.001,blur(mask,s))
    channel=0
    def field(s):
        nonlocal channel
        channel+=1
        white=(rng.standard_normal(z.shape,dtype='f') if time_noise is None else
               temporal(*time_noise,channel,z.shape,np.clip(13./s,1.6,24.)))
        n=blur(white,s)
        return (n-n.mean())/max(float(n.std()),1e-5)
    # Return power proxy uses material and range, independent of camera gain.
    # Broad-scale errors should survive averaging neighbouring pixels.
    falloff=(np.maximum(z,120)/300.)**2
    refl=np.sqrt(np.clip(albedo,.015,1.))
    strength=integrate(refl*(.25+.75*np.clip(incidence,0.,1.))*(1-.65*specular),2.3)
    risk=np.clip(np.log1p(falloff*.31/(.17+strength)),0,3.)
    spot=rng.uniform(1.63,2.57)
    center=integrate(z,spot)
    edge=np.abs(z-center)
    # Dilate high-contrast boundaries to avoid a seam at the range cutoff.
    separation=np.sqrt(np.maximum(0.,integrate(edge*edge,1.5)))
    blend=np.exp(-np.square(separation/(13+.014*z)))
    smooth=blend*center+(1-blend)*integrate(z,.61)
    # Residual registration drift is locally coherent, never independent
    # displacement of every pixel. Retain the ideal center-ray grid separately.
    h,w=z.shape
    y,x=np.mgrid[:h,:w].astype('f')
    dx=.18*field(7.)+rng.normal(0,.14)
    dy=.18*field(7.)+rng.normal(0,.14)
    coords=(x+dx.astype('f'),y+dy.astype('f'))
    den=cv2.remap(mask,*coords,cv2.INTER_LINEAR,borderMode=cv2.BORDER_REPLICATE)
    shifted=cv2.remap(smooth*mask,*coords,cv2.INTER_LINEAR,borderMode=cv2.BORDER_REPLICATE)
    smooth=np.where(den>.2,shifted/np.maximum(.2,den),smooth)
    multipath=np.clip(integrate(z,3.3)-z,-38,38)*rng.uniform(.014,.048)
    # Correlated bias, reconstructed sensor texture and a small readout floor.
    sigma=(.73+.78*risk)*rng.uniform(.72,1.41)
    delta=rng.normal(0,1.16)+sigma*(.87*field(6.)+.37*field(2.1)+.065*field(.68))
    measurement=(smooth+multipath+delta).astype('f')
    # Confidence loss and dropout are spatially correlated. Close surfaces
    # can still be measured, especially when the return is strong.
    visibility=1.34*risk+np.minimum(.63,separation*.031)+np.clip((200-z)*.008,0,.93)
    score=visibility+field(9.8)*.88+field(3.6)*.32
    conf=np.where(score>2.23,0,np.where(score>1.71,1,2)).astype('uint8')
    valid&=(score<5.4)&(measurement>0)
    measurement[~valid]=np.nan
    conf[~valid]=0
    return dict(sensor_mm=measurement,confidence=conf,valid=valid,
                registration_dx_px=dx.astype('f'),registration_dy_px=dy.astype('f'),
                footprint_sigma_px=np.float32(spot),noise_scale_mm=sigma.astype('f'))
