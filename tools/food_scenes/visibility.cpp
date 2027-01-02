// Segment queries against the evaluated kitchen, in world metres. The
// endpoint is a source-view pinhole hit, reprojected into another camera.
#include <algorithm>
#include <cmath>
#include <limits>
#include <numeric>
#include <vector>
namespace {
struct P {
    double x,y,z;
    double operator[](int i) const {return i==0?x:i==1?y:z;}
    P operator-(P b) const {return {x-b.x,y-b.y,z-b.z};}
    double dot(P b) const {return x*b.x+y*b.y+z*b.z;}
    P cross(P b) const {return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x};}
};
struct Box {
    double lo[3]={1e30,1e30,1e30};
    double hi[3]={-1e30,-1e30,-1e30};
    int left=-1,right=-1,begin=0,end=0;
    void add(P p) {
        for(int k=0;k<3;k++){
            lo[k]=std::min(lo[k],p[k]);
            hi[k]=std::max(hi[k],p[k]);
        }
    }
    double entry(P a,P inverse,double start) const {
        double end=1.0005;
        for(int k=0;k<3;k++){
            double u=(lo[k]-a[k]-1e-8)*inverse[k],v=(hi[k]-a[k]+1e-8)*inverse[k];
            start=std::max(start,std::min(u,v));
            end=std::min(end,std::max(u,v));
        }
        return start>end ? 2.:start;
    }
};
struct Triangle {
    int v[3];
    unsigned short key;
    float mid[3];
};
struct Scene {
    std::vector<P> p;
    std::vector<Triangle> tri;
    std::vector<Box> boxes;
    Scene(const float* v,int nv,const int* f,int nf,const unsigned short* key):p(nv),tri(nf){
        for(int i=0;i<nv;i++)p[i]={v[3*i],v[3*i+1],v[3*i+2]};
        for(int i=0;i<nf;i++){
            Triangle &t=tri[i];
            t.key=key[i];
            for(int k=0;k<3;k++) t.v[k]=f[3*i+k];
            for(int k=0;k<3;k++)
                t.mid[k]=float((p[t.v[0]][k]+p[t.v[1]][k]+p[t.v[2]][k])/3.);
        }
        boxes.reserve(nf/3+1);
        build(0,nf);
    }
    int build(int begin,int end){
        Box b;
        for(int i=begin;i<end;i++)for(int k:tri[i].v)b.add(p[k]);
        int index=int(boxes.size());
        boxes.push_back(b);
        if(end-begin<=8){b.begin=begin;b.end=end;}
        else{
            int k=0;
            for(int j=1;j<3;j++) if(b.hi[k]-b.lo[k]<b.hi[j]-b.lo[j])k=j;
            int middle=begin+(end-begin)/2;
            std::nth_element(tri.begin()+begin,tri.begin()+middle,tri.begin()+end,
                             [k](const Triangle& a,const Triangle& b){return a.mid[k]<b.mid[k];});
            b.left=build(begin,middle);
            b.right=build(middle,end);
        }
        boxes[index]=b;
        return index;
    }
    void cast(int index,P o,P ray,P inv,double near,double& t,unsigned short& key) const {
        auto &b=boxes[index];
        if(b.left>=0){
            int a=b.left,c=b.right;
            double u=boxes[a].entry(o,inv,near),v=boxes[c].entry(o,inv,near);
            if(u>v){std::swap(u,v);std::swap(a,c);}
            if(u<=t)cast(a,o,ray,inv,near,t,key);
            if(v<=t)cast(c,o,ray,inv,near,t,key);
            return;
        }
        for(int i=b.begin;i<b.end;i++){
            const Triangle& f=tri[i];
            auto a=p[f.v[0]],e=p[f.v[1]]-a,q=p[f.v[2]]-a;
            auto n=ray.cross(q),m=o-a;
            double det=e.dot(n);
            if(std::abs(det)<1.e-20)continue;
            double u=n.dot(m)/det;
            if(u< -1.e-9 || u>1.000000001)continue;
            auto h=m.cross(e);
            double v=ray.dot(h)/det;
            if(v< -1.e-9 || u+v>1.000000001)continue;
            double dist=q.dot(h)/det;
            if(dist>=near && dist<t){t=dist;key=f.key;}
        }
    }
};
}
extern "C" void* visibility_create(const float* v,int nv,const int* f,int nf,const unsigned short* key){
    try {return new Scene(v,nv,f,nf,key);} catch(...){return nullptr;}
}
extern "C" void visibility_close(void* ptr){delete static_cast<Scene*>(ptr);}
extern "C" void visibility_cast(void* ptr,const double* origin,int n,const double* points,
                              const double* near,double* depth,unsigned short* idx){
    Scene& s=*static_cast<Scene*>(ptr);
    P o={origin[0],origin[1],origin[2]};
    for(int i=0;i<n;i++){
        P ray=P{points[3*i],points[3*i+1],points[3*i+2]}-o;
        auto inverse=[](double q){return q==0 ? 1.e35 : 1./q;};
        P inv={inverse(ray.x),inverse(ray.y),inverse(ray.z)};
        double t=1.0005;
        unsigned short id=0;
        s.cast(0,o,ray,inv,near[i],t,id);
        depth[i]=id ? t:0.;
        idx[i]=id;
    }
}
