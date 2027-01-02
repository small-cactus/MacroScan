// Exact signed tetrahedra clipped to pinhole pixel pyramids.
// Work entirely in the camera's right-handed frame in millimetres.
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace {
struct V {
    double x,y,z;
    V operator+(V b) const { return {x+b.x,y+b.y,z+b.z}; }
    V operator-(V b) const { return {x-b.x,y-b.y,z-b.z}; }
    V operator*(double f) const { return {x*f,y*f,z*f}; }
};

struct Polygon {
    // A triangle cut by a convex image rectangle has at most seven vertices.
    // Extra room for coincident boundaries when clipping again by rows.
    V v[18];
    int n=0;
    template<class Plane> int clip(const Polygon &source, Plane d) {
        n=0;
        if(source.n<3) return 0;
        V a=source.v[source.n-1];
        double s=d(a);
        for(int i=0;i<source.n;++i) {
            V b=source.v[i];
            double t=d(b);
            if((s<0 && t>0) || (s>0 && t<0)) v[n++]=a+(b-a)*(s/(s-t));
            if(t>=0) v[n++]=b;
            a=b; s=t;
        }
        return n>=3;
    }
    // (u,v,1/Z) is affine on a projected triangle. Recover the determinant
    // of the three actual camera points with perspective-correct weights.
    double volume6() const {
        const V a=v[0];
        double sum=0.;
        for(int i=1;i<n-1;++i) {
            V b=v[i], c=v[i+1];
            double twiceArea=(b.x-a.x)*(c.y-a.y)-(c.x-a.x)*(b.y-a.y);
            sum+=twiceArea/(a.z*b.z*c.z);
        }
        return sum;
    }
};

void raster(V a,V b,V c, double* out, int w, int h, double scale) {
    Polygon p{{a,b,c},3},q;
    // Clip homogeneous coordinates before division so even incidental food
    // behind the lens or partially out of frame has the correct contribution.
    if(!q.clip(p,[](V v){return v.x;}) ||
       !p.clip(q,[w](V v){return w*v.z-v.x;}) ||
       !q.clip(p,[](V v){return v.y;}) ||
       !p.clip(q,[h](V v){return h*v.z-v.y;})) return;
    double top=h,bottom=0.;
    for(int i=0;i<p.n;++i) {
        V &v=p.v[i];
        if(v.z<=0.) return;
        v={v.x/v.z,v.y/v.z,1./v.z};
        top=std::min(top,v.y);
        bottom=std::max(bottom,v.y);
    }
    const int y0=std::max(0,int(floor(top))), y1=std::min(h,int(ceil(bottom)));
    for(int y=y0;y<y1;++y) {
        Polygon row;
        if(!q.clip(p,[y](V v){return v.y-y;}) ||
           !row.clip(q,[y](V v){return y+1-v.y;})) continue;
        double left=w,right=0.;
        for(int i=0;i<row.n;++i) {
            left=std::min(left,row.v[i].x);
            right=std::max(right,row.v[i].x);
        }
        const int x0=std::max(0,int(floor(left))),x1=std::min(w,int(ceil(right)));
        for(int x=x0;x<x1;++x) {
            Polygon pixel;
            if(q.clip(row,[x](V v){return v.x-x;}) &&
               pixel.clip(q,[x](V v){return x+1-v.x;}))
                out[y*w+x]+=pixel.volume6()*scale;
        }
    }
}
}

extern "C" void project_mm3(const double* points, const int32_t* faces, int nt,
                             double* out,int width,int height,double fx,double fy,
                             double cx,double cy) {
    const auto projected=[=](int j) {
        const double* p=points+3*j;
        return V{fx*p[0]+cx*p[2],fy*p[1]+cy*p[2],p[2]};
    };
    const double scale=1./(6*fx*fy);
    for(int i=0;i<nt;++i) {
        const int32_t* f=faces+3*i;
        raster(projected(f[0]),projected(f[1]),projected(f[2]),out,width,height,scale);
    }
}
