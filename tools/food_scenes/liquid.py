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


def film_on_triangles(xy,faces,z,h,steps):
    """Redistribute a thin coating with a finite-volume triangular stencil.

    Use one third of each projected triangle to weight its vertices.
    Clamped flux moves volume, not height, across a shared dual edge.
    No water leaves a cut edge. Units for spatial coordinates are mm.
    """
    xy,faces=np.asarray(xy,dtype=float),np.asarray(faces,dtype=np.int32)
    z,h=np.asarray(z,dtype=float),np.array(h,dtype=float,copy=True)
    if (xy.shape!=(len(h),2) or z.shape!=h.shape or not len(faces) or faces.ndim!=2 or
            faces.shape[1]!=3 or faces.min()<0 or faces.max()>=len(h) or np.min(h)<0 or
            not np.isfinite(h).all() or not np.isfinite(z).all()):
        raise ValueError('Invalid film')
    p,q,t=xy[faces].transpose(1,0,2)
    area=np.cross(q-p,t-p)*.5
    share=np.bincount(faces.ravel(),weights=np.repeat(area/3.,3),minlength=len(h))
    if not (np.all(area>0.) and np.all(share>0.) and np.isfinite(share).all()):
        raise ValueError('Folded or isolated wet triangles')
    edges=faces[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
    a,b=np.unique(np.sort(edges,axis=1),axis=0).T
    conductance=np.minimum(share[a],share[b])/np.maximum(.21,np.sum((xy[a]-xy[b])**2,axis=1))
    volume0=h@share
    for _ in range(steps):
        head=z+h
        slope=head[a]-head[b]
        src=np.where(slope>=0,a,b)
        dst=np.where(slope>=0,b,a)
        h3=h[src]**3
        rate=.166*conductance*h3/(.036+h3)*np.maximum(0.,np.abs(slope)-.015)
        out=np.bincount(src,weights=rate,minlength=len(h))
        fraction=np.minimum(1.,.43*share*h/np.maximum(1.e-12,out))
        credited=np.bincount(dst,weights=rate*fraction[src],minlength=len(h))
        h+=(credited-out*fraction)/share
    if not np.isclose(volume0,h@share,rtol=1.e-11) or not np.all(h>=0.):
        raise ValueError('Film does not conserve volume')
    return h,share


def drain_edges(bed,h,limit):
    """Move film away from steps too steep for a single height field.

    At a discontinuity the liquid can run off a cut face. Move the small
    remainder to the lowest neighboring admissible site in a sequence
    of widening rings. Preserve total volume, including dry holes.
    """
    width=np.ones((3,3),'uint8')
    safe=(cv2.dilate(bed,width)-cv2.erode(bed,width)<=limit)&(bed<145.)
    safe=cv2.morphologyEx(safe.astype("uint8"),cv2.MORPH_OPEN,np.ones((5,5),"uint8"))>0
    y,x=np.where((h>0)&~safe)
    if not safe.any(): raise ValueError('No stable location for dressing')
    out=h.copy()
    out[y,x]=0.
    for radius in (2,5,12,24,46):
        if not len(y): break
        dy,dx=np.mgrid[-radius:radius+1,-radius:radius+1].reshape(2,-1)
        # Uniform column area. A small distance cost avoids moving a
        # patch of stationary film unnecessarily far across the plate.
        penalty=.16*np.hypot(dx,dy)
        left=[]
        for i in range(0,len(y),768):
            rows,cols=y[i:i+768],x[i:i+768]
            yy=np.clip(rows[:,None]+dy,0,h.shape[0]-1)
            xx=np.clip(cols[:,None]+dx,0,h.shape[1]-1)
            dest=np.where(safe[yy,xx],bed[yy,xx]+penalty,np.inf)
            best=dest.argmin(1)
            ok=np.isfinite(dest.min(1))
            idx=np.flatnonzero(ok)
            np.add.at(out,(yy[idx,best[idx]],xx[idx,best[idx]]),h[rows[idx],cols[idx]])
            left.extend(i+np.flatnonzero(~ok))
        if not left: break
        y,x=y[left],x[left]
    else:
        raise ValueError('Could not drain the edge of a pour')
    # Flux entering a low site may temporarily raise that column by more
    # than the thickness of the food. Let it spread over the local terrace.
    barrier=np.where(safe,bed,bed.max()+500.)
    out=flow(barrier,out,64,mobility=1.31,tension=0.,pinning=.017)
    return out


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
    return contour(nodes,tris,threshold)


def contour(nodes,tris,threshold):
    """Close a positive thickness field over a triangulated surface.
    Columns are x, y, floor z and thickness in mm. Triangles face up.
    """
    h=nodes[:,3]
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
        # Keep the two crossing points on adjacent edges distinct even
        # after float32 conversion to scene metres. Otherwise an equality
        # or a very close sample folds an entire vertical contour triangle.
        # The possible lateral displacement is at most 0.1% of one edge.
        t=np.clip((threshold-h[u])/(h[v]-h[u]),.001,.999)
        added=nodes[u]+(nodes[v]-nodes[u])*t[:,None]
        added[:,3]=threshold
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


def deposit(s,name,geo,mat,food):
    """Finish a film in contact with food or crockery.

    Keep the closure wall flat shaded. At a steep rim, interpolating
    the wall normals onto the top of an almost flat pool can turn a
    fraction of a mm of oil into a visibly dark 1-2 mm lens.
    """
    ob=s.mesh(name,geo,mat,food=food)
    n=len(geo[0])//2
    triangles=np.asarray(geo[1])
    smooth=(triangles.max(1)<n)|(triangles.min(1)>=n)
    ob.data.polygons.foreach_set('use_smooth',smooth)
    ob.data.update()
    return ob


def glaze(s,name,geo,material,food,attenuation):
    """Thin wetted-coating approximation with a matched lower interface.

    Retain the film shape and refractive index. Neglect the sub-millimetre
    displacement of transmitted rays and the second specular interface
    against the food. Use one surface reflection, one path-length filter
    per transit, and straight-through rays at the base of the film.
    """
    from shapes import attribute, shader_attr
    ob=deposit(s,name,geo,material.mat,food)
    half=len(geo[0])//2
    thickness=geo[0][half:,2]-geo[0][:half,2]
    attribute(ob,'thickness_mm',np.tile(thickness,2))
    m=material
    link=m.tree.links.new
    geometry=m.node('NewGeometry')
    spec=m.node('BsdfAnisotropic')
    fresnel=m.node('Fresnel')
    ior=m.p.inputs['IOR'].default_value
    fresnel.inputs['IOR'].default_value=ior
    for key in ('Roughness','Normal'):
        source=m.p.inputs[key]
        if source.is_linked:
            socket=source.links[0].from_socket
            link(socket,spec.inputs[key])
            if key=='Normal': link(socket,fresnel.inputs[key])
        elif key=='Roughness':
            spec.inputs[key].default_value=source.default_value
    # Snell's law gives the internal path length t/cos(theta_t).
    dot=m.node('VectorMath')
    dot.operation='DOT_PRODUCT'
    link(geometry.outputs['Normal'],dot.inputs[0])
    link(geometry.outputs['Incoming'],dot.inputs[1])
    cos_i=dot.outputs['Value']
    internal=m.math('ADD',1.-1./ior**2,m.math('MULTIPLY',1./ior**2,m.math('MULTIPLY',cos_i,cos_i)))
    distance=m.math('DIVIDE',shader_attr(m,'thickness_mm'),m.math('SQRT',internal))
    beer=m.node('CombineXYZ')
    for i,k in enumerate(attenuation):
        link(m.math('EXPONENT',m.math('MULTIPLY',distance,-k)),beer.inputs[i])
    filtered=m.node('BsdfTransparent')
    link(beer.outputs[0],filtered.inputs['Color'])
    m.set('Base Color',beer.outputs[0])
    def mix(a,b,weight):
        node=m.node('MixShader')
        for index,value in enumerate([weight,a,b]):
            link(value,node.inputs[index])
        return node.outputs[0]
    front=mix(filtered.outputs[0],spec.outputs[0],fresnel.outputs[0])
    result=mix(front,m.node('BsdfTransparent').outputs[0],geometry.outputs['Backfacing'])
    link(result,m.tree.nodes.get('Material Output').inputs['Surface'])
    m.mat['wet_coating_per_mm']=list(attenuation)
    getattr(s,'parent',s).parts[ob.pass_index]['coating']=dict(
        model='single_interface',attenuation_rgb_per_mm=list(attenuation),
        thickness_mm=[float(np.min(thickness)),float(np.max(thickness))],ior=float(ior))
    return ob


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
    mat=Surface("maple",'f6dea8',.156,transmission=1.)
    mat.set('IOR',1.46).bump(mat.noise(7.,detail=3),.128)
    syrup=s.ingredient("Maple syrup",169661,1.326)
    glaze(s,'syrup',geo,mat,syrup,(.123,.398,.937))
    bed.cast(geo)
    return dict(method='thin film',pattern=pattern,step_mm=step,iterations=iters,initial_cc=volume,
                simulated_cc=float(film.sum()*step**2*.001),meshed_cc=s.entries[syrup]['volume_cc'])
