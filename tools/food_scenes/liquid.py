"""Height-field approximation for gravity-driven sauces on solid food."""
import numpy as np
import cv2
from shaders import Surface


def flow(support,initial,steps,mobility=.91,tension=.034,pinning=.04):
    """Conservative face fluxes with cubic mobility and contact-line pinning.

    The step and coefficients are dimensionless. Bound flow to a fraction of
    the available column per face. Dry edges of the domain have no outflux.
    """
    h=initial.astype('f').copy()
    z=support.astype('f')
    if not (np.isfinite(z).all() and np.isfinite(h).all() and h.min()>=0.): raise ValueError('Bad layer')
    for _ in range(steps):
        total=z+h
        # Curvature of a smooth interface can drive flow even on a flat plate.
        head=total-tension*cv2.Laplacian(total,cv2.CV_32F)
        h3=h*h*h
        speed=.16*mobility*h3/(.34+h3)
        cap=h*.23
        for f,a in ((np.s_[:,1:],np.s_[:,:-1]),(np.s_[1:,:],np.s_[:-1,:])):
            delta=head[a]-head[f]
            out=np.minimum(cap[a],speed[a]*np.maximum(0.,delta-pinning))
            out-=np.minimum(cap[f],speed[f]*np.maximum(0.,-delta-pinning))
            h[a]-=out
            h[f]+=out
    return h


def sheet(coords,z,h,threshold=.064):
    """Contour a triangulated liquid surface at a wet/dry threshold.

    Each split edge gets one shared vertex on the contour. Top, bottom and
    side triangles close each component and preserve dry holes in a spill.
    """
    n=len(coords)
    h=h.ravel()
    xy=np.stack(np.meshgrid(coords,coords),axis=-1).reshape(-1,2)
    nodes=np.column_stack((xy,z.ravel(),h))
    cells=np.arange(n*n).reshape(n,n)[:-1,:-1].reshape(-1,1)
    tris=np.vstack((cells+[0,1,n+1],cells+[0,n+1,n])).astype(np.int32)
    wet=h[tris]>threshold
    count=wet.sum(axis=1)
    surface=[tris[count==3]]
    # Rotate the lone inside/outside vertex to index 0.
    split=[]
    for m in (1,2):
        rings=tris[count==m]
        idx=np.argmax(wet[count==m]==(m==1),axis=1)
        split.append(np.take_along_axis(rings,(idx[:,None]+np.arange(3))%3,axis=1))
    fringe=np.vstack(split)
    if len(fringe):
        edge=fringe[:,[[0,1],[0,2]]].reshape(-1,2)
        edges,remap=np.unique(np.sort(edge,axis=1),axis=0,return_inverse=True)
        u,v=edges.T
        t=(threshold-h[u])/(h[v]-h[u])
        added=nodes[u]+(nodes[v]-nodes[u])*t[:,None]
        # Avoid zero-sized triangles at the exact equality threshold.
        k=len(nodes)+remap.reshape(-1,2)
        nodes=np.vstack((nodes,added))
        outside,inside=split
        surface.append(np.column_stack((outside[:,0],k[:len(outside)])))
        a,b=k[len(outside):].T
        surface.append(np.column_stack((a,inside[:,1],inside[:,2])))
        surface.append(np.column_stack((a,inside[:,2],b)))
    vs,faces=np.unique(np.vstack(surface),return_inverse=True)
    top=faces.reshape(-1,3)
    # Match each undirected edge. Only the external contour has degree 1.
    segs=top[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
    _,index,num=np.unique(np.sort(segs,axis=1),axis=0,return_index=True,return_counts=True)
    i,j=segs[index[num==1]].T
    k=len(vs)
    wall=np.vstack((np.stack((i,j,j+k),1),np.stack((i,j+k,i+k),1)))
    faces=np.vstack((top[:,::-1],top+k,wall))
    bottom=nodes[vs,:3]
    upper=bottom.copy()
    upper[:,2]+=nodes[vs,3]
    return np.vstack((bottom,upper)),faces.tolist()


def pour(s,bed,center,radius):
    """Pour a curved trail of syrup. Mass labels always use the final solid."""
    r=s.rng
    coords=bed.coords[::2]
    z=bed.z[::2,::2].copy()
    z[~np.isfinite(z)]=120.
    step=2*bed.step
    initial=np.zeros_like(z)
    a=r.uniform(-np.pi,np.pi)
    pattern=r.choice(['pool','trail','zigzag'])
    # Movement of a hand pouring toward the stack. A slower section of
    # the path deposits more fluid. Pressure varies along the path.
    t=np.linspace(0.,1.,500)
    if pattern=='zigzag':
        x=radius*np.sin(r.uniform(4,7)*np.pi*t)*r.uniform(.65,1.16)*(.81+.24*np.sin(3.4*t))
        y=radius*(t-.52)*1.38
    elif pattern=='pool':
        spiral=t*r.uniform(6.8,13.)
        x=radius*np.cos(spiral)*t*r.uniform(.68,1.23)
        y=radius*np.sin(spiral)*t*r.uniform(.64,1.34)
    else:
        x=radius*(t-.46)*r.uniform(1.62,2.43)
        y=radius*(np.sin(t*r.uniform(5.,12.))*.38+.27*np.cos(3*t))
    u=(np.cos(a)*x-np.sin(a)*y+center[0]+r.uniform(-14.,14.))/step
    v=(np.sin(a)*x+np.cos(a)*y+center[1]+r.uniform(-14.,14.))/step
    p=np.stack([u,v],-1).round().astype('i')+len(coords)//2
    rate=np.interp(t,np.linspace(0,1,13),r.uniform(.41,1.5,13))
    for (x,y),d in zip(p,rate):
        if 0<x<initial.shape[1] and 0<y<initial.shape[0]:
            initial[y,x]+=d
    initial=cv2.GaussianBlur(initial,(0,0),r.uniform(4.,9.)/step)
    initial[np.hypot(*np.meshgrid(coords,coords))>113.]=0.
    volume=r.uniform(7.,15.)
    initial*=volume*1000/(initial.sum()*step**2)
    iters=int(r.integers(195,294))
    film=flow(z,initial,iters,mobility=r.uniform(.73,1.14),pinning=.027)
    if abs(float(film.sum()/initial.sum())-1.)>.000015: raise ValueError('Fluid did not conserve volume')
    geo=sheet(coords,z.astype(float)+.028,film.astype(float))
    mat=Surface("maple",'f6dea8',.149,transmission=.959,coat=.048)
    mat.set('IOR',1.46).bump(mat.noise(7.,detail=3),.128)
    absorption=mat.node('VolumeAbsorption')
    absorption.inputs['Color'].default_value=(.74,.452,.117,1.)
    absorption.inputs['Density'].default_value=418.
    mat.tree.links.new(absorption.outputs[0],mat.tree.nodes.get('Material Output').inputs['Volume'])
    # Straight-through shadow transport approximates otherwise noisy
    # refractive caustics. Path-traced camera rays still see real refraction.
    path=mat.node('LightPath')
    direct=mat.node('BsdfTransparent')
    direct.inputs['Color'].default_value=(.86,.77,.59,1.)
    mixed=mat.node('MixShader')
    mat.tree.links.new(path.outputs['Is Shadow Ray'],mixed.inputs[0])
    mat.tree.links.new(mat.p.outputs[0],mixed.inputs[1])
    mat.tree.links.new(direct.outputs[0],mixed.inputs[2])
    mat.tree.links.new(mixed.outputs[0],mat.tree.nodes.get('Material Output').inputs['Surface'])
    syrup=s.ingredient("Maple syrup",169661,1.326)
    s.mesh('syrup',geo,mat.mat,food=syrup)
    bed.cast(geo)
    return dict(method='thin film',pattern=pattern,step_mm=step,iterations=iters,initial_cc=volume,
                simulated_cc=float(film.sum()*step**2*.001),meshed_cc=s.entries[syrup]['volume_cc'])
