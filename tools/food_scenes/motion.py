"""A continuous handheld orbit, tremor and focus pull with sensor timestamps.

The scene is stationary. One draw fixes the phone, aim, exposure and path
parameters. Every frame, including a standalone replay, can query this path.
"""
import numpy as np
from optics import capture_profile


def sequence_camera(seed,fps,index,vessel,width_mm,illuminant):
    if not (1<=fps<=60 and index>=0): raise ValueError('Invalid capture rate or frame')
    r=np.random.default_rng([seed,781,8876])
    settings=capture_profile(r,vessel,width_mm,illuminant)
    # The shutter and row scan must finish within one frame interval.
    exposure=min(.95/fps-settings['readout_s'],settings['exposure_s'])
    t=index/fps
    p=r.uniform(-np.pi,np.pi,12)
    direction=r.choice([-1.,1.])
    swing=r.uniform(.198,.482)*direction
    center=np.clip(settings['angle'],np.deg2rad(32.),np.deg2rad(68.))
    drift=r.uniform(.37,.81)
    pitch=r.uniform(.026,.071)
    initial_error=settings['focus_m']-settings['distance_m']
    lens=settings['lens_mm']
    target=np.asarray(settings['aim_xy_m'])
    def sample(time):
        yaw=settings['yaw']+swing*np.sin(drift*time)+.0093*np.sin(4.6*time+p[0])
        angle=center+pitch*np.sin(.97*time+p[1])+.0045*np.sin(4.85*time+p[2])
        distance=settings['distance_m']*(1.+.081*np.sin(time*1.45+p[3])+.0081*np.sin(4.65*time+p[4]))
        distance=max(.152,distance)
        aim=target+.0055*np.sin(time*np.array([2.82,1.96])+p[5:7])
        roll=settings['roll']+.029*np.sin(time*1.89+p[7])
        # An optically damped, high-frequency error on top of the slower hand motion.
        shake=.0027*(1.-settings['stabilization'])*np.sin(time*np.array([47.,52.9,43.])+p[8:11])
        roll+=shake[2]
        d=np.array([np.sin(yaw)*np.cos(angle),-np.cos(yaw)*np.cos(angle),np.sin(angle)])
        pos=np.r_[aim,0.]+distance*d
        # Stabilization residual changes the pointing direction alone.
        aim+=distance*shake[:2]
        return dict(position_m=pos.tolist(),aim_xy_m=aim.tolist(),roll=roll,angle=angle,
                    yaw=yaw,distance_m=distance)
    poses=[sample(t+dt) for dt in (-1/24,0.,1/24)]
    state=poses[1]
    # First-order approximation to acquisition followed by a short AF lag.
    focus=max(.13,sample(t-.058)['distance_m']+initial_error*np.exp(-4.78*t)+.00131*np.sin(7.56*t+p[11]))
    # Thin-lens extension slightly changes the image scale during focus pull.
    actual=lens*focus/(focus-lens*.001)
    settings.update({k:v for k,v in state.items() if k!='position_m'})
    settings.update(lens_mm=actual,focus_m=focus,exposure_s=exposure,
                    equivalent_35mm=actual*43.2666/(1.25*settings['sensor_height_mm']))
    for key in ('velocity_m_s','angular_input_rad_s','angular_residual_rad_s'):
        del settings[key]
    settings['velocity_m_s']=((np.asarray(poses[-1]['position_m'])-poses[0]['position_m'])*12).tolist()
    settings['sequence']=dict(profile='handheld-v1',index=index,timestamp_s=t,fps=fps,
        nominal_lens_mm=lens,focus_lag_s=.058,first_open_s=t-.5*(settings['readout_s']+exposure),
        last_close_s=t+.5*(settings['readout_s']+exposure))
    return settings,poses
