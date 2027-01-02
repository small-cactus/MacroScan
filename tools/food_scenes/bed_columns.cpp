// Independent orthographic column audit of occupied space and support.
// All input positions are in mm. Index zero is reserved for the vessel.
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <vector>
namespace {
struct Vec { double x, y, z; };
struct Hit { double z; int part, delta; };
double area(Vec a, Vec b, double x, double y) {
    // A fixed evaluation order on shared edges prevents tie inconsistencies.
    if (a.x>b.x || (a.x==b.x && a.y>b.y))
        return -((a.x-b.x)*(y-b.y)-(a.y-b.y)*(x-b.x));
    return (b.x-a.x)*(y-a.y)-(b.y-a.y)*(x-a.x);
}
bool inside(double q, Vec a, Vec b) {
    return q>0 || (q==0 && (a.y<b.y || (a.y==b.y && a.x>b.x)));
}
struct Grid {
    std::vector<std::vector<Hit>> rays;
    const int n;
    const double step;
    Grid(int n, double step) : rays(n*n),n(n),step(step) {}
    void add(Vec a, Vec b, Vec c, int part) {
        const double det=area(a,b,c.x,c.y);
        if (det==0) return;
        const int direction=det<0 ? 1 : -1;
        if (det<0) std::swap(a,b);
        // Off-center sample phase keeps regular rings off symmetry axes.
        const double u0=(.3734521-n/2)*step, v0=(.5913729-n/2)*step;
        const int x0=std::max(0,int(std::ceil((std::min({a.x,b.x,c.x})-u0)/step)));
        const int x1=std::min(n-1,int(std::floor((std::max({a.x,b.x,c.x})-u0)/step)));
        const int y0=std::max(0,int(std::ceil((std::min({a.y,b.y,c.y})-v0)/step)));
        const int y1=std::min(n-1,int(std::floor((std::max({a.y,b.y,c.y})-v0)/step)));
        for (int i=y0;i<=y1;++i) for (int j=x0;j<=x1;++j) {
            const double x=u0+step*j, y=v0+step*i;
            const double p=area(b,c,x,y), q=area(c,a,x,y), r=area(a,b,x,y);
            if (inside(p,b,c)&&inside(q,c,a)&&inside(r,a,b)) {
                double z=(p*a.z+q*b.z+r*c.z)/(p+q+r);
                rays[i*n+j].push_back({z,part,direction});
            }
        }
    }
};
}
// Output rows per part: sampled volume, nearest below clearance, volume
// shared with another part, and volume inside the vessel. Pairs are indexed
// by ingredient, upper triangle only. Volumes are returned in mm^3.
extern "C" int columns(const double *v, const int *tri, int nf, const int *id,
                       const int *owner, const int *food, int nc, int n, double step,
                       double *rows, double *pairs, double *stats,
                       double *bearing, const double *axes, int na, double tolerance) {
    try {
        Grid grid(n,step);
        auto point=[&](int i){return Vec{v[3*i],v[3*i+1],v[3*i+2]};};
        for (int k=0;k<nf;++k)
            grid.add(point(tri[k*3]),point(tri[k*3+1]),point(tri[k*3+2]),id[k]);
        std::vector<int> active;
        for (size_t ri=0;ri<grid.rays.size();++ri) {
            auto& ray=grid.rays[ri];
            if (ray.empty()) continue;
            const double x=(double(ri%n)+.3734521-n/2)*step;
            const double y=(double(ri/n)+.5913729-n/2)*step;
            std::sort(ray.begin(),ray.end(),[](Hit a, Hit b) {
                if (a.z!=b.z) return a.z<b.z;
                return a.delta<b.delta; // resolve a shared face by leaving first
            });
            double z=ray[0].z, last=-std::numeric_limits<double>::infinity();
            int below=-1, vessel=0;
            for (Hit h:ray) {
                const double dv=(h.z-z)*step*step;
                if (dv>0 && !active.empty()) {
                    stats[0]+=dv;
                    if (vessel>0) stats[1]+=dv;
                    for (size_t i=0;i<active.size();++i) {
                        const int a=active[i];
                        rows[4*a]+=dv;
                        double *moments=bearing+a*(3+na);
                        moments[0]+=x*dv;
                        moments[1]+=y*dv;
                        if (active.size()>1) rows[4*a+2]+=dv;
                        if (vessel>0) rows[4*a+3]+=dv;
                        for (size_t j=0;j<i;++j) {
                            int x=food[a], y=food[active[j]];
                            if (x>y) std::swap(x,y);
                            pairs[x*nc+y]+=dv;
                        }
                    }
                }
                z=h.z;
                if (!h.part) {
                    vessel+=h.delta;
                    if (vessel<0) return 2;
                } else if (h.delta>0) {
                    // Coatings can be separate ingredients but they cannot
                    // independently support the solid they are bonded to.
                    const int body=owner[h.part];
                    double &gap=rows[4*body+1];
                    bool external=vessel>0;
                    for (int i:active) if (owner[i]!=body) { external=true; break; }
                    double clearance=external?0.:
                        (below!=body?h.z-last:std::numeric_limits<double>::infinity());
                    gap=std::min(gap,clearance);
                    // Half-plane description of the convex support region.
                    // A single touching corner cannot support an overhang.
                    if (clearance<=tolerance) {
                        double *limits=bearing+body*(3+na);
                        limits[2]+=step*step;
                        for(int b=0;b<na;b++) limits[3+b]=std::max(limits[3+b],x*axes[2*b]+y*axes[2*b+1]);
                    }
                    active.push_back(h.part);
                } else {
                    auto it=std::find(active.begin(),active.end(),h.part);
                    if (it==active.end()) return 3;
                    active.erase(it);
                }
                if (h.delta<0) {last=h.z; below=owner[h.part];}
            }
            if (vessel || !active.empty()) return 4;
        }
        return 0;
    } catch (...) { return 1; }
}
