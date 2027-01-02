"""Pressure response of a yielding food surface under many solid toppings."""
import cv2
import numpy as np
from contact import Bed
from liquid import sheet


class SoftBed(Bed):
    """A quasi-static height field with a conserved volume and a rigid floor.

    The pressure proxy is proportional to average column height times
    density. Toppings can depress the base, but never the supporting vessel
    or previously deposited solids. The final volume constraint redistributes
    displaced food to free regions, with smooth transitions at contacts.
    """
    def __init__(self,radius,step=.5,compliance=.34):
        super().__init__(radius,step)
        self.compliance=compliance
        self.density=1.
        self.occupied=np.full_like(self.z,-np.inf)
        self.limit=np.full_like(self.z,np.inf)

    def fill(self,floor,free,allowed):
        if not (self.z.shape==floor.shape==free.shape==allowed.shape):
            raise ValueError('Height grid mismatch')
        if not (np.isfinite(floor).all() and np.isfinite(free).all()):
            raise ValueError('Nonfinite height')
        self.floor=floor.astype(float)
        self.free=free.astype(float)
        self.allowed=allowed
        self.z[:]=np.where(allowed,free,-np.inf)
        self.initial=float(np.maximum(0.,self.free-self.floor).sum())*self.step**2
        if self.initial<=0.: raise ValueError('Empty bed')

    def support(self,y,x,stamp):
        load=np.mean(stamp.top-stamp.bottom)*self.density
        press=np.clip(self.compliance*load,0.,6.5)
        floor=np.maximum(self.floor[y,x]+.26,self.occupied[y,x])
        return np.where(self.allowed[y,x],np.maximum(self.free[y,x]-press,floor),-np.inf)

    def load_surface(self,stamp):
        # The same compression model used by support(), including every
        # previously deposited solid, for the rigid slice tilt solve.
        return self.support(slice(None),slice(None),stamp)

    def land(self,y,x,stamp,height):
        self.occupied[y,x]=np.maximum(self.occupied[y,x],stamp.top+height)
        self.limit[y,x]=np.minimum(self.limit[y,x],stamp.bottom+height)
        self.z[y,x]=np.maximum(self.free[y,x],self.occupied[y,x])

    def finish(self):
        # The small separation accounts for linear interpolation between
        # pressure samples. The independent triangle audit measures any
        # remaining shared volume.
        ceiling=self.limit.astype(float)-.017
        lost=np.maximum(0.,self.free-ceiling)
        relax=cv2.GaussianBlur(lost,(0,0),1.06/self.step)
        base=self.free-1.085*relax
        cap=np.minimum(base,ceiling)
        lower=0.
        upper=24.
        def level(delta):
            return np.minimum(ceiling,base+delta)
        def volume(z):
            return float(np.maximum(0.,z-self.floor).sum())*self.step**2
        if volume(level(upper))<self.initial:
            raise ValueError('Insufficient room for displacement')
        for i in range(29):
            d=(lower+upper)*.5
            if volume(level(d))<self.initial: lower=d
            else: upper=d
        z=level(upper)
        if abs(volume(z)-self.initial)>max(.01,self.initial*1.e-6):
            raise ValueError('Soft food volume drift')
        audit=dict(engine='yielding height field',compliance=self.compliance,step_mm=self.step,
                   initial_cc=self.initial*.001,displaced_cc=(self.initial-volume(cap))*.001,
                   solved_cc=volume(z)*.001,lift_mm=upper,max_indent_mm=float(lost.max()))
        return z,audit

    def mesh(self):
        z,solver=self.finish()
        geo=sheet(self.coords,self.floor,z-self.floor,threshold=.041)
        return geo,solver
