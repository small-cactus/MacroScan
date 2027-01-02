"""Conservative dressing patches attached to individual curled leaves."""
import numpy as np

from gravity import raster,solid
from implicit import value_noise
from layers import balance,support_plane
from liquid import contour,deposit,film_on_triangles
from shaders import Surface
from shapes import attribute,shader_attr

DRESSINGS={
    'caesar':('Caesar dressing',169055,.976,('c9b883','f0e7c5','fffef3'),.089),
    'ranch':('Ranch',173592,1.014,('dfd6b2','f3ebd2','fffef1'),.106),
    'italian':('Italian dressing',171019,.994,('99590b','bd8a13','f9d872'),.723)
}


def dressing_material(kind):
    name,_,_,palette,clear=DRESSINGS[kind]
    m=Surface(name,palette[1],.219,scatter=.419,coat=.244)
    thickness=shader_attr(m,'wet_mm')
    grain=m.noise(1.446,4,.3)
    oil=m.noise(3.26,3,.48)
    herb=m.ramp(m.cells(3.33),[(.042,.918),(.093,.716),(.129,0.)])
    dairy=m.ramp(m.mix(oil,grain,.638),list(zip((.229,.5,.782),palette)))
    pigment=m.ramp(grain,[(.21,'242005'),(.38,'495117'),(.763,'492312')])
    m.set('Base Color',m.mix(dairy,pigment,herb))
    m.set('Roughness',m.ramp(oil,[(.32,.138),(.696,.317)]))
    m.set('Coat Roughness',.13).set('Coat IOR',1.351).set('IOR',1.374)
    m.bump(grain,.076,.391).bump(herb,.218,.59)
    # A thin emulsion has a scattered component and an attenuated
    # straight-through path. The lower boundary meets wet plant tissue.
    path=m.node('NewGeometry')
    tint=m.node('BsdfTransparent')
    rgb=(.951,.952,.806,1.) if kind!='italian' else (.928,.899,.516,1.)
    tint.inputs['Color'].default_value=rgb
    factor=m.math('MULTIPLY',m.math('EXPONENT',m.math('MULTIPLY',thickness,np.log(clear)*2.64)),
                  m.math('SUBTRACT',1.,herb))
    def blend(f,a,b):
        gate=m.node('MixShader')
        for i,val in enumerate([f,a,b]): m.tree.links.new(val,gate.inputs[i])
        return gate.outputs[0]
    face=blend(factor,m.p.outputs[0],tint.outputs[0])
    bsdf=blend(path.outputs['Backfacing'],face,m.node('BsdfTransparent').outputs[0])
    m.tree.links.new(bsdf,m.tree.nodes.get('Material Output').inputs['Surface'])
    return m.mat


def volume_mm3(v,f):
    a,b,c=v[f].transpose(1,0,2)
    return float(np.einsum('ij,ij->',a,np.cross(b,c))/6.)


def coat(r,leaf,triangles,load):
    """Flow in a triangular dual mesh. Preserve the dose across contouring."""
    n=len(leaf)//2
    v=leaf[n:]
    f=np.asarray(triangles,dtype=np.int32)
    top=f[(f>=n).all(axis=1)]-n
    if not np.isfinite(load) or load<=0: raise ValueError('Invalid film dose')
    fields=value_noise(v,r.uniform(10.,20.),r)+.412*value_noise(v,4.242,r)
    patch=np.clip(.227+.722*fields,.0,1.)**1.65
    # Wet the raised ridges less heavily. Leave dry areas between deposits.
    h=(patch+.022)*load/.216
    h,areas=film_on_triangles(v[:,:2],top,v[:,2],h,int(r.integers(5,15)))
    dose=float(h@areas)
    threshold=min(.075,.327*h.max())
    layer,faces=contour(np.column_stack([v[:,:2],v[:,2]+.008,h]),top,threshold)
    faces=np.ascontiguousarray(faces,np.int32)
    # Reintegrate the film after clipping. The same X,Y vertices and
    # triangulation above and below allow an exact vertical rescale.
    m=len(layer)//2
    base=layer[:m,2]
    layer[m:,2]=base+(layer[m:,2]-base)*dose/volume_mm3(layer,faces)
    return layer,faces,dose


def rest(bed,leaf,shell,densities):
    """Rebalance the leaf under the combined mass. No relative slip."""
    bodies=[solid(mesh) for mesh in (leaf,shell)]
    weights=[rho*volume_mm3(v,f) for (v,f,c),rho in zip(bodies,densities)]
    center=np.average([body[2][:2] for body in bodies],axis=0,weights=weights)
    v,f,_=bodies[0]
    plane=support_plane(bed,v,f,center,.68)
    def transform(p):
        out=p.copy()
        out[:,2]+=(p[:,:2]-center)@plane[:2]+plane[2]+.032
        return out
    return transform(v),transform(bodies[1][0])


def cast(bed,geo):
    v,f=geo
    stamp=raster((np.ascontiguousarray(v),np.ascontiguousarray(f,np.int32),None),np.eye(3),bed.step)
    bed.land(stamp.y+bed.mid,stamp.x+bed.mid,stamp,0.)


class Tossed:
    """Serve successive handfuls using the same ingredient and material IDs."""
    def __init__(self,s,kind):
        self.r=np.random.default_rng([s.seed,720913])
        self.kind=kind
        self.food=s.ingredient(*DRESSINGS[kind][:3])
        self.material=dressing_material(kind)
        self.load=self.r.uniform(.129,.312)
        self.chance=self.r.uniform(.6,.929)
        self.records=[]
        self.materials={}
        self.leaves={}

    def put(self,s,bed,name,xyz,faces,mat,food,**values):
        v=balance(bed,np.column_stack(xyz),faces)
        covered=self.r.random()<self.chance or not self.records
        if covered:
            shell,facets,dose=coat(self.r,v,faces,self.load*self.r.uniform(.67,1.271))
            rho=[s.entries[i]['density_g_cc'] for i in (food,self.food)]
            v,shell=rest(bed,(v,faces),(shell,facets),rho)
        ob=s.mesh(name,(v,faces),mat,food=food)
        for key,array in values.items(): attribute(ob,key,array)
        cast(bed,(v,faces))
        if covered:
            drizzle=deposit(s,self.kind,(shell,facets.tolist()),self.material,self.food)
            n=len(shell)//2
            attribute(drizzle,'wet_mm',np.tile(shell[n:,2]-shell[:n,2],2))
            self.records.append(dict(leaf=ob.pass_index,coat=drizzle.pass_index,dose_cc=dose*.001))
            cast(bed,(shell,facets))

    def describe(self):
        return dict(method='tossed_v1',kind=self.kind,food=self.food,patches=self.records,
                    load_mm=self.load,leaf_ingredients=self.leaves)
