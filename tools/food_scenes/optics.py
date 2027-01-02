"""Sample a handheld 4:3 phone camera in SI units, using the long axis vertically.

The profiles span phone-like fields of view and apertures. They are not named
device models. Digital crops reduce field of view without changing the lens.
"""
import numpy as np


def capture_profile(r, vessel, diameter_mm, illuminant):
    lens, sensor, fstop = [
        (4.15,5.23,1.8), (5.70,7.32,1.6), (6.86,9.86,1.78), (6.,4.0,2.4)
    ][int(r.choice(4,p=[.22,.21,.485,.085]))]
    zoom=float(r.choice((1.,1.18,1.5,2.),p=[.68,.11,.15,.06])) if sensor>4. else 1.
    field=sensor/zoom
    focal=lens/field
    # Sample the subject's projected footprint, then solve for distance.
    # Allow edges to be cropped naturally. Keep the main meal in frame.
    size=r.triangular(.64,.94,1.32)
    if vessel=='board': size*=1.15
    distance=max(.165,focal*(diameter_mm*.001)/(.75*size))
    angle=np.deg2rad(r.triangular(27.,49.,73.))
    roll=r.normal(0,.073)
    yaw=r.uniform(-.68,.68)
    aim_noise=r.uniform(.02,.105)
    aim=np.clip(r.normal(0,aim_noise,2),-.169,.169)*diameter_mm*.001
    # Exposures lengthen under smaller, dimmer sources. Full integration and
    # top-to-bottom readout together fit inside two frame intervals at 24 Hz.
    exposure_limits={'sunlit':(1/730,1/102),'window':(1/220,1/32),
                     'pendant':(1/104,1/24),'evening':(1/44,1/16)}
    low,high=exposure_limits[illuminant]
    exposure=float(np.exp(r.uniform(np.log(low),np.log(high))))
    readout=r.uniform(.004,.012)
    # A short interval of handheld motion plus residual shake. Angular
    # stabilization corrects part of the rotational component.
    velocity=r.normal(0,1,3)
    velocity*=r.lognormal(np.log(.026),.53)/max(1e-8,np.linalg.norm(velocity))
    angular=r.normal(0,1,3)
    angular*=r.lognormal(np.log(.108),.63)/max(1e-8,np.linalg.norm(angular))
    stabilization=r.uniform(.57,.94)
    residual=angular*(1-stabilization)
    # Aiming induces correlated motion. Most translation tracks the subject
    # rather than sweeping it out of frame. Save the realized trajectory too.
    focus=distance+r.normal(0,r.choice([.004,.009,.026],p=[.59,.33,.08]))
    return dict(lens_mm=lens,sensor_height_mm=field,full_sensor_height_mm=sensor,
        digital_crop=zoom,aperture=fstop,focus_m=max(.13,focus),distance_m=distance,
        exposure_s=exposure,readout_s=readout,angle=angle,roll=roll,yaw=yaw,aim_xy_m=aim.tolist(),
        velocity_m_s=velocity.tolist(),angular_input_rad_s=angular.tolist(),stabilization=stabilization,
        angular_residual_rad_s=residual.tolist(),equivalent_35mm=lens*43.2666/(1.25*field))
