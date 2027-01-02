"""Quasi-static draping of food layers in millimetres."""
import cv2
import numpy as np

from shapes import bilinear


def drape(bed,x,y,*,slope=.55,bend=1.5,clearance=.063):
    """Upper obstacle over the footprint of a soft slice or leaf.

    A front grows outward and downwards from all support points at a
    limiting slope. Its envelope approximates the lowest configuration
    with that slope. Smooth bends, retain the contact constraint and sample
    this same field at both faces. Distances use the 8-neighbour grid.
    """
    if not (slope>0 and bend>=0): raise ValueError('Invalid drape parameters')
    step=bed.step
    i,j=x/step+bed.mid,y/step+bed.mid
    q=np.column_stack((i,j))
    pad=5
    a,b=np.floor(q.min(axis=0)).astype(int)-pad
    c,d=np.ceil(q.max(axis=0)).astype(int)+pad+1
    if min(a,b)<0 or max(c,d)>len(bed.z): raise ValueError('Out of bounds')
    support=bed.z[b:d,a:c].copy()
    hull=cv2.convexHull(np.rint(q-[a,b]).astype(np.int32))
    mask=cv2.fillConvexPoly(np.zeros_like(support,'uint8'),hull,1)
    footprint=cv2.dilate(mask,np.ones((3,3),'uint8'))>0
    if not np.isfinite(support[footprint]).all(): raise ValueError('Unsupported layer')
    floor=support[footprint].min()
    support[~footprint]=floor
    # Account for finite grid spacing beside near-vertical cut edges.
    barrier=cv2.dilate(support,np.ones((3,3),'uint8'))
    cost=step*slope
    cross=cv2.getStructuringElement(cv2.MORPH_CROSS,(3,3))
    corners=np.array([[1,0,1],[0,1,0],[1,0,1]],'uint8')
    z=barrier
    iterations=int(min(max(z.shape),1.+np.ptp(z)/cost))
    for it in range(iterations):
        front=np.maximum(cv2.dilate(z,cross)-cost,cv2.dilate(z,corners)-cost*1.41421356)
        new=np.maximum(z,front)
        if it%10==8 and np.array_equal(z,new): break
        z=new
    if bend:
        # Restrict the smoothed surface to the feasible side of the obstacle.
        z=np.maximum(cv2.GaussianBlur(z,(0,0),bend/step),z)
    return bilinear(z,i-a,j-b)+clearance


def drape_implicit(bed,field,points,center,**settings):
    """Warp an implicit solid by translating vertical grid lines in Z.

    Each tetrahedron in the mesher has a triangular XY projection with
    the same lower-left to upper-right diagonal. Barycentric interpolation
    on that triangle is affine within the tetrahedron. It preserves volume
    and cannot fold even a very narrow marching-tetrahedra sliver through
    its neighbor. Sampling the bed independently at cut vertices can.
    """
    xy=(points[:,:2]-field.lo[:2])/field.step
    ij=np.floor(xy).astype(int)
    d=xy-ij
    side=np.where((d[:,0]>=d[:,1])[:,None],(1,0),(0,1))
    nodes=np.vstack((ij,ij+side,ij+1))
    stride=len(field.coords[1])
    packed,idx=np.unique(nodes[:,0]*stride+nodes[:,1],return_inverse=True)
    nx,ny=np.divmod(packed,stride)
    x=nx*field.step+field.lo[0]+center[0]
    y=ny*field.step+field.lo[1]+center[1]
    z=drape(bed,x,y,**settings)
    low,mid,high=z[idx].reshape(3,-1)
    return low+(mid-low)*d.max(1)+(high-mid)*d.min(1)


def lower(bed,xyz,faces,clearance=.032):
    """After elastic bending remove clearance due solely to the
    dilated footprint. Check every covered column under every face.
    """
    from gravity import kernel
    v=np.asarray(xyz,dtype=np.float64,order='C')
    f=np.asarray(faces,dtype=np.int32,order='C')
    if (v.ndim!=2 or v.shape[1]!=3 or not np.isfinite(v).all() or f.ndim!=2
            or f.shape[1]!=3 or f.min()<0 or f.max()>=len(v)):
        raise ValueError('Expected a finite triangular surface')
    transform=np.eye(3,4)[None]
    result=np.zeros(1)
    code=kernel()(v,len(v),f,len(f),transform,1,bed.z,len(bed.z),bed.step,result)
    if code or not np.isfinite(result[0]): raise ValueError('No lower face support')
    new=v.copy()
    new[:,2]+=result[0]+clearance
    return new
