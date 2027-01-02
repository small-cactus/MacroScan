// Height of a rigid body held at a candidate orientation. A settled part may
// support later ones but never moves again. Only downward faces limit descent.
#include <algorithm>
#include <cmath>
#include <limits>
#include <vector>

namespace {
struct Point { double x,y,z; };
}

extern "C" int rest_height(const double* vertices, int nv, const int* tri, int nf,
                           const double* basis, int trials, const float* bed, int n,
                           double step, double* result, double* columns) {
    const double inf=std::numeric_limits<double>::infinity();
    try {
        std::vector<Point> points(nv);
        for(int k=0;k<trials;k++){
            const double *m=basis+k*12;
            bool valid=true;
            for(int i=0;i<nv;i++){
                const double *v=vertices+3*i;
                auto axis=[&](int row){
                    const double *a=m+4*row;
                    return v[0]*a[0]+v[1]*a[1]+v[2]*a[2]+a[3];
                };
                auto &p=points[i];
                p={axis(0)/step+n/2,axis(1)/step+n/2,axis(2)};
                if(p.x<0 || p.x>n-1 || p.y<0 || p.y>n-1) {valid=false;break;}
            }
            double height=-inf;
            for(int i=0;valid && i<nf;i++){
                const auto a=points[tri[3*i]], b=points[tri[3*i+1]], c=points[tri[3*i+2]];
                double u=b.x-a.x, v=b.y-a.y, w=c.x-a.x, t=c.y-a.y;
                double d=u*t-v*w;
                if(d>=-1e-10) continue;
                int x0=int(std::ceil(std::min({a.x,b.x,c.x})));
                int x1=int(std::floor(std::max({a.x,b.x,c.x})));
                int y0=int(std::ceil(std::min({a.y,b.y,c.y})));
                int y1=int(std::floor(std::max({a.y,b.y,c.y})));
                for(int y=y0;y<=y1;y++) for(int x=x0;x<=x1;x++){
                    double dx=x-a.x, dy=y-a.y;
                    double r=dx*t-dy*w, s=u*dy-v*dx;
                    if(r>0 || s>0 || r+s<d) continue;
                    float support=bed[y*n+x];
                    if(!std::isfinite(support)){valid=false;break;}
                    double z=a.z+((b.z-a.z)*r+(c.z-a.z)*s)/d;
                    height=std::max(height,support-z);
                    if(columns) columns[y*n+x]=std::max(columns[y*n+x],support-z);
                }
            }
            result[k]=valid && std::isfinite(height)? height:inf;
        }
    } catch (...) { return 1; }
    return 0;
}
