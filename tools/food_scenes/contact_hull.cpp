// Independent static check. A downward triangle is load bearing where its
// projection intersects an upward face of a different body and the vertical
// separation lies in [0, tolerance]. All five constraints are linear on XY.
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <vector>

namespace {
struct Point { double x,y,z; };
double area(Point a, Point b, Point p) {
    return (b.x-a.x)*(p.y-a.y)-(b.y-a.y)*(p.x-a.x);
}

struct Face {
    Point a,b,c;
    double xy, x0,x1,y0,y1,z0,z1;
    Face(Point u, Point v, Point w) : a(u),b(v),c(w),xy(area(a,b,c)),
        x0(std::min({a.x,b.x,c.x})),x1(std::max({a.x,b.x,c.x})),
        y0(std::min({a.y,b.y,c.y})),y1(std::max({a.y,b.y,c.y})),
        z0(std::min({a.z,b.z,c.z})),z1(std::max({a.z,b.z,c.z})) {}
    bool intersects(const Face& floor,double eps) const {
        return x0<=floor.x1 && x1>=floor.x0 && y0<=floor.y1 && y1>=floor.y0 &&
            z1+1.e-7>=floor.z0 && z0<=floor.z1+eps;
    }
};

struct Patch {
    std::array<Point,16> pts;
    int n;
    template<typename F> void clip(F distance) {
        if (!n) return;
        std::array<Point,16> out;
        int k=0;
        Point a=pts[n-1];
        double s=distance(a);
        for (int i=0;i<n;++i) {
            Point b=pts[i];
            double t=distance(b);
            if (k+2>int(out.size())) throw 1;
            if ((s<0)!=(t<0)) {
                double u=s/(s-t);
                out[k++]={a.x+(b.x-a.x)*u,a.y+(b.y-a.y)*u,a.z+(b.z-a.z)*u};
            }
            if (t>=0) out[k++]=b;
            a=b;
            s=t;
        }
        n=k;
        std::copy_n(out.begin(),k,pts.begin());
    }
    void intersect(const Face& upper,const Face& floor,double tolerance) {
        pts[0]=upper.a;
        pts[1]=upper.b;
        pts[2]=upper.c;
        n=3;
        clip([&](Point p){return area(floor.a,floor.b,p);});
        clip([&](Point p){return area(floor.b,floor.c,p);});
        clip([&](Point p){return area(floor.c,floor.a,p);});
        for (int j=0;j<n;++j) {
            Point& p=pts[j];
            p.z-=floor.a.z+((floor.b.z-floor.a.z)*area(floor.c,floor.a,p)
                         +(floor.c.z-floor.a.z)*area(floor.a,floor.b,p))/floor.xy;
        }
        clip([](Point p){return p.z+1.e-7;});
        clip([&](Point p){return tolerance-p.z;});
    }
};

// Keep only extreme points as the contact patches accumulate.
void hull(std::vector<Point>& p) {
    if (p.size()<2) return;
    std::sort(p.begin(),p.end(),[](Point a,Point b) {
        return a.x<b.x || (a.x==b.x && a.y<b.y);
    });
    p.erase(std::unique(p.begin(),p.end(),[](Point a,Point b){
        return a.x==b.x && a.y==b.y;
    }),p.end());
    if (p.size()<=2) return;
    std::vector<Point> h;
    for (int sign=0;sign<=1;++sign) {
        const size_t begin=h.size();
        for (Point q:p) {
            while (h.size()>=begin+2 && area(h[h.size()-2],h.back(),q)<=0) h.pop_back();
            h.push_back(q);
        }
        h.pop_back();
        std::reverse(p.begin(),p.end());
    }
    p.swap(h);
}

struct Load {
    double mass=0.,x=0.,y=0.;
    std::vector<Point> boundary;
    void add(Face f,double rho) {
        // The factor of 6 cancels when computing the first moment.
        double w=rho*(f.a.z*(f.b.x*f.c.y-f.b.y*f.c.x)+f.b.z*(f.c.x*f.a.y-f.c.y*f.a.x)
                      +f.c.z*(f.a.x*f.b.y-f.a.y*f.b.x));
        mass+=w;
        x+=(f.a.x+f.b.x+f.c.x)*w*.25;
        y+=(f.a.y+f.b.y+f.c.y)*w*.25;
    }
    void finish(double* out) {
        hull(boundary);
        for (auto& p:boundary) { p.x*=1.e-5; p.y*=1.e-5; }
        Point center={x/mass,y/mass,0.};
        out[0]=center.x;
        out[1]=center.y;
        out[2]=static_cast<double>(boundary.size());
        out[3]=-std::numeric_limits<double>::infinity();
        if (boundary.empty()) return;
        double best=std::numeric_limits<double>::infinity();
        bool inside=boundary.size()>=3;
        Point a=boundary.back();
        for(Point b:boundary) {
            if (area(a,b,center)<0) inside=false;
            double dx=b.x-a.x,dy=b.y-a.y;
            double length2=dx*dx+dy*dy;
            double t=length2 ? std::clamp(((center.x-a.x)*dx+(center.y-a.y)*dy)/length2,0.,1.) : 0.;
            best=std::min(best,std::hypot(center.x-a.x-dx*t,center.y-a.y-dy*t));
            a=b;
        }
        out[3]=inside ? best : -best;
    }
};

struct Index {
    static constexpr int N=290;
    std::vector<std::vector<int>> bins{size_t(N*N)};
    int cell(double x) const {return std::clamp(int((x+435.)/3.),0,N-1);}
    template<typename Fn> void visit(const Face& f,Fn use) {
        int x0=cell(f.x0),x1=cell(f.x1),y0=cell(f.y0),y1=cell(f.y1);
        for(int y=y0;y<=y1;++y) for(int x=x0;x<=x1;++x) use(bins[y*N+x]);
    }
};
}

// Owner combines bodies that carry a firmly attached coating. A support
// from another face of the same owner never counts as external.
extern "C" int contacts(const double* v,const int* triangles,int count,const int* owner,
                         const double* rho,const int* chosen,int slots,double tolerance,double* result) {
    try {
        auto point=[&](int k){return Point{v[k*3],v[k*3+1],v[k*3+2]};};
        auto face=[&](int k){
            const int* a=triangles+3*k;
            return Face(point(a[0]),point(a[1]),point(a[2]));
        };
        Index index;
        std::vector<Load> loads(slots);
        for(int i=0;i<count;++i) if(chosen[owner[i]]) {
            Face f=face(i);
            loads[owner[i]].add(f,rho[i]);
            if(f.xy< -1.e-12) index.visit(f,[&](auto& bin){bin.push_back(i);});
        }
        std::vector<int> last(count,-1);
        for(int j=0;j<count;++j) {
            Face floor=face(j);
            if(floor.xy<=1.e-12) continue;
            index.visit(floor,[&](const auto& bin){
                for(int i:bin) {
                    if(last[i]==j || owner[i]==owner[j]) continue;
                    last[i]=j;
                    Face upper=face(i);
                    if(!upper.intersects(floor,tolerance)) continue;
                    Patch patch;
                    patch.intersect(upper,floor,tolerance);
                    if(patch.n) {
                        auto& points=loads[owner[i]].boundary;
                        // Merge equivalent vertices from adjacent facets. Keep
                        // hull coordinates in 10 nm units so the orientation
                        // determinants are exact integers within the 420 mm
                        // bound, including nearly parallel knife cuts.
                        for(int k=0;k<patch.n;++k) {
                            patch.pts[k].x=std::round(patch.pts[k].x*1.e5);
                            patch.pts[k].y=std::round(patch.pts[k].y*1.e5);
                        }
                        points.insert(points.end(),patch.pts.begin(),patch.pts.begin()+patch.n);
                        if (points.size()>8192) hull(points);
                    }
                }
            });
        }
        for(int i=1;i<slots;++i) if(chosen[i]) {
            if(!(loads[i].mass>0.)) return 1;
            loads[i].finish(result+4*i);
        }
        return 0;
    } catch(...) {return 2;}
}
