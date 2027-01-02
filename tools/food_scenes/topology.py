"""Quality gate for folds missed by oriented-edge and volume tests."""
import numpy as np


def self_intersections(points,triangles):
    """Find crossings between disjoint triangles of one closed solid.

    Adjacent triangles share their edges by design. Exclude pairs that share
    a vertex, and use mm for the broad and narrow phase triangle queries.
    """
    import bpy  # Registers mathutils when Python runs outside Blender.
    from mathutils.bvhtree import BVHTree
    f=np.asarray(triangles)
    accel=BVHTree.FromPolygons(points,f,all_triangles=True)
    pairs=np.asarray(accel.overlap(accel),dtype=np.int32).reshape(-1,2)
    pairs=pairs[pairs[:,0]<pairs[:,1]]
    a,b=f[pairs].transpose(1,0,2)
    return pairs[~np.any(a[:,:,None]==b[:,None,:],axis=(1,2))]
