"""Hand-shaped pizza. Geometry in mm, including all cuts and baked layers."""
from math import tau,pi,sin,cos
import numpy as np

from implicit import value_noise
from liquid import contour,deposit,film_on_triangles,glaze
from salad import basil,basil_mat
from shaders import Surface
from shapes import attribute,shader_attr,dish_bed,heights


def bread_material():
    s=Surface('oven crust','bf7843',.52,scatter=1.21)
    m=s.math
    cook=shader_attr(s,'bake')
    ridge=s.noise(14.4,5,.74)
    blister=s.noise(4.36,4,.48)
    dust=s.noise(1.15,4,.39,stretch=(1.,.79,1.3))
    crack=s.cells(3.55,edges=True)
    tear=s.ramp(crack,[(0.,.79),(.061,.26),(.09,.0)])
    pores0=s.cells(8.42)
    freckles=s.ramp(s.mix(pores0,dust,.247),[(.15,.88),(.213,.57),(.238,.11),(.31,0.)])
    temp=s.mix(s.mix(cook,ridge,.327),blister,.27)
    temp=m('ADD',temp,m('MULTIPLY',freckles,.268))
    toasted=s.ramp(temp,[(.14,'ffe7ba'),(.36,'ecbb7c'),(.445,'d28436'),(.548,'a35119'),
                         (.609,'633017'),(.657,'391c0d'),(.708,'1c0f09'),(.831,'0d0b09')])
    grain=s.ramp(dust,[(.29,'794421'),(.41,'bb8454'),(.536,'eecc90'),(.74,'fff0cd')])
    side=s.ramp(m('ABSOLUTE',s.axis('Z',True)),[(.03,.17),(.37,.0)])
    # Open pores in the sliced crumb. Keep the darker, blistered outer rim.
    pores=s.ramp(s.cells(2.5),[(.075,.94),(.213,.53),(.276,.018)])
    crumb=s.mix(grain,'663414',pores)
    cut=shader_attr(s,'cut')
    crumb=s.mix(crumb,'dfb26d',side)
    char=s.mix(toasted,grain,.082)
    flour=s.ramp(s.mix(dust,ridge,.68),[(.34,.0),(.57,.017),(.683,.25),(.738,.65)])
    char=s.mix(s.mix(char,'4d210e',m('MULTIPLY',tear,.15)),'f4dbb1',flour)
    s.set('Base Color',s.mix(char,crumb,cut))
    s.set('Roughness',s.ramp(ridge,[(.18,.68),(.69,.41)]))
    s.bump(blister,.91,.69).bump(dust,.43,.63).bump(freckles,.74,.75)
    s.bump(m('SUBTRACT',1.,m('MULTIPLY',pores,cut)),1.11,.68)
    return s.bump(m('SUBTRACT',1.,tear),.164,.29).mat


def tomato_material():
    s=Surface('roasted passata','a72a0a',.33,coat=.19,scatter=.73)
    fruit=s.noise(5.83,5,.6)
    pulp=s.noise(1.29,3,.42)
    color=s.ramp(fruit,[(.22,'461708'),(.385,'991e0e'),(.523,'bd2e0c'),(.729,'ff6815')])
    dots=s.ramp(pulp,[(.23,.78),(.353,.03),(.7,.0)])
    thick=s.noise(12.,4,.56)
    grain=s.ramp(s.mix(thick,fruit,.32),[(.26,.03),(.54,.21),(.68,.721)])
    color=s.mix(color,'e76b0c',grain)
    s.set('Base Color',s.mix(color,'55100a',dots))
    s.set('Roughness',s.ramp(pulp,[(.14,.133),(.73,.388)]))
    s.bump(fruit,1.31,.69).bump(pulp,.682,.61)
    return s.mat


def cheese_material(fresh):
    s=Surface('melted curd','f5c768',.26,scatter=1.69,coat=.25)
    pools=s.noise(18.,4,.96)
    fat=s.noise(8.3,5,.34)
    bubble=s.noise(2.67,3,.53)
    cook=shader_attr(s,'bake')
    cream=s.ramp(pools,[(.23,'e69b3c'),(.39,'f4c967'),(.549,'ffe8ac'),(.63,'fff3cc'),(.76,'ffecc2')])
    if fresh: cream=s.mix(cream,'fff9f1',.53)
    # Areas where the cheese has inflated and dried brown first.
    hot=s.mix(s.mix(cook,fat,.25),bubble,.19)
    char=s.ramp(hot,[(.35,'d98930'),(.586,'bb5b16'),(.673,'732705'),(.79,'36180d')])
    brown=s.ramp(hot,[(.416,.0),(.511,.127),(.589,.68),(.722,1.)])
    grease=shader_attr(s,'grease')
    gold=s.mix(cream,'fc770c',s.math('MULTIPLY',grease,.586))
    separation=s.noise(4.46,5,.83)
    curds=s.ramp(s.mix(pools,separation,.27),[(.368,.17),(.418,.013),(.543,.098),(.66,.68)])
    gold=s.mix(gold,'f2870a',s.math('MULTIPLY',curds,.386))
    s.set('Base Color',s.mix(gold,char,brown))
    s.set('Roughness',s.ramp(s.mix(fat,hot,.43),[(.27,.124),(.456,.23),(.61,.373)]))
    s.set('Coat Roughness',.148)
    s.bump(fat,.69,.51).bump(bubble,.486,.61).bump(separation,.406,.636)
    return s.bump(s.noise(.69,3),.138,.58).mat


def pepperoni_material():
    s=Surface('roasted pepperoni','a52c11',.28,scatter=.72,coat=.3)
    n=s.noise(6.41,5,.8)
    b=s.noise(1.07,3,.51)
    meat=s.ramp(n,[(.26,'6b0f06'),(.39,'bc240c'),(.558,'dd400f'),(.7,'ff7329')])
    white=s.ramp(b,[(.576,.0),(.66,.51),(.791,.85)])
    edge=shader_attr(s,'edge')
    meat=s.mix(s.mix(meat,'f48d4b',white),'461408',edge)
    s.set('Base Color',meat)
    s.set('Roughness',s.ramp(n,[(.236,.377),(.56,.162),(.8,.29)]))
    s.bump(n,.57,.72).bump(b,.369,.77)
    return s.mat


def sector(lo,hi,n):
    """Triangular patch of a circular sector. Both sides share the triangulation."""
    i,j=np.tril_indices(n+1)
    radius=i/n
    angle=lo+(hi-lo)*np.divide(j,i,out=np.full(len(i),.5),where=i>0)
    faces=[]
    for i in range(n):
        a=i*(i+1)//2
        b=a+i+1
        for j in range(i+1):
            faces.append((a+j,b+j,b+j+1))
            if j<i: faces.append((a+j,b+j+1,a+j+1))
    return radius,angle,np.asarray(faces,np.int32)


def oven_noise(x,y,r):
    """Shared field in uncut coordinates. Include the same two padding
    points so the noise grid and phase agree across all cut edges.
    """
    pts=np.column_stack((x,y,np.zeros_like(x)))
    pts=np.vstack((pts,[[-212.,-212.,0.],[212.,212.,0.]]))
    return lambda scale:value_noise(pts,scale,r)[:-2]


def circles(r,radius,rim,fresh,single,angle):
    """Toppings laid out on an uncut pizza. The cutter comes afterwards."""
    if single:
        # Generate the full area of a larger pie, keeping one slice.
        sites=[(radius*.536*cos(angle),radius*.536*sin(angle),r.uniform(13.,17.))]
    else:
        sites=[]
    mean=17.87 if fresh else r.uniform(11.4,15.36)
    count=round(r.uniform(.44 if fresh else .28,.63 if fresh else .52)*(radius/mean)**2)
    for _ in range(270):
        if len(sites)>=count: break
        size=mean*r.uniform(.78,1.174)
        a=r.uniform(-pi,pi)
        d=max(1.,radius-rim*.934-size)*np.sqrt(r.random())
        x,y=d*cos(a),d*sin(a)
        if all((x-i)**2+(y-j)**2>((size+b)*(.76 if fresh else .934))**2 for i,j,b in sites):
            sites.append((x,y,size))
    return sites


def smooth(t):
    z=np.clip(t,0.,1.)
    return z*z*(3.-2.*z)


def round_cut(s,xy,f,low,thickness,mask,food,material,name):
    h=thickness*mask
    if np.max(h)<=.15: return None
    layer=contour(np.column_stack((xy,low,h)),f,.109)
    return deposit(s,name,layer,material,food),layer


def bake(s,bed,radius,center,lo,hi,heat,thickness,rim,phase,materials,ids,fresh,seed,sites):
    r=np.random.default_rng(seed)
    n=int(radius*1.16)
    q,t,f=sector(lo,hi,n)
    spread=(.029*np.sin(3*t+phase[0])+.021*np.cos(4*t+phase[1])+
            .011*np.sin(11*t+phase[2])+.005*np.sin(17*t+phase[3]))
    # Short-range distortion near the two cuts. Move the internal
    # rays by the same angle to retain a monotone angular coordinate.
    t=t+.0022*np.sin(21*q+phase[1])+.0018*np.sin(66*q+phase[2])
    radial=radius*(1.+spread)*q
    u,v=radial*np.cos(t),radial*np.sin(t)
    x,y=u+center[0],v+center[1]
    noise=oven_noise(u,v,r)
    mm=(1.-q)*radius
    width=rim*(1.+.127*np.sin(8*t+phase[3])+.061*noise(15.))
    width=np.clip(width,11.,26.)
    foot=heights(bed,x,y)
    air=np.clip(noise(13.),-1.98,1.97)
    peel=np.clip(noise(4.3),-1.63,1.76)
    puff=np.maximum(0.,.70*air+.25*peel-.231)
    # Gas expansion in the rim. The underside turns up at the edge.
    bell=(1.-smooth((mm/width-.36)/.84))*(.83+.17*smooth(mm/7.))
    lip=np.sqrt(np.clip(1.-(np.maximum(0.,1.-mm/7.))**2,0.,1.))
    flour=(.097+.074*noise(12.)+.026*peel).clip(.0,.36)
    under=foot+flour+.054+(2.37+np.maximum(0,air))*(1.-lip)
    center_height=np.maximum(3.81,thickness*(1.+.085*noise(29.)+.039*air+.021*peel))
    rise=bell*(r.uniform(6.82,10.21)+puff*2.97+1.79*air)+.52*puff
    upper=under+(.34+.66*lip)*(center_height+rise)
    crust,sauce,cheese=materials[:3]
    bread_id,sauce_id,cheese_id=ids[:3]
    toast=(.113+.071*air+.053*peel+heat+
           (.335+heat*.44+puff*.232)*bell+.146*noise(4.42)).clip(.02,1.)
    sides=(np.minimum(t-lo,hi-t)*radial<.584).astype('f')
    # Split the outside bite of the crust as a closed, independently
    # weighable volume. The common face has zero volume.
    cut=round(n*(1.-.709*rim/radius))
    margin=cut*(cut+1)//2
    body=np.arange(len(x))<(cut+1)*(cut+2)//2
    band=np.arange(len(x))>=margin
    for name,index,facets in (('baked dough',body,f[:cut*cut]),('outer crust',band,f[cut*cut:]-margin)):
        columns=np.column_stack((x,y,under,upper-under))[index]
        shell=contour(columns,facets,.01)
        dough=deposit(s,name,shell,crust,bread_id)
        attribute(dough,'bake',np.r_[np.clip(.35+.148*air[index],0.,1.),toast[index]])
        attribute(dough,'cut',np.tile(sides[index],2))
        bed.cast(shell)
    # The three layers of a slice meet on the same triangles. Positive
    # films are clipped between vertices. Cheese can break into islands.
    field=mm-width*.876+1.823*noise(8.)+.94*peel
    coverage=smooth(.5+.213*field)
    tomato=np.clip(1.51+.29*noise(9.)+.146*noise(3.1),.42,2.361)*coverage
    top=contour(np.column_stack((x,y,upper+.008,tomato)),f,.063)
    deposit(s,'pizza sauce',top,sauce,sauce_id)
    bed.cast(top)
    curd=noise(12.4)
    fine=noise(6.2)
    melt=noise(2.94)
    if fresh:
        # Uneven pools of fresh curd melt into each other across cuts.
        field0=np.minimum.reduce([np.hypot(u-a,v-b)/size for a,b,size in sites])
        ratio=field0+.213*curd+.107*fine+.04*melt
        hat=np.maximum(0.,1.-ratio**2)
        height=(3.41+.329*curd+.25*melt)*np.sqrt(hat)
        heat0=-.011
    else:
        chunks=.683*curd+.529*fine+.28*melt
        height=np.clip(2.47+chunks,-.1,4.84)*smooth(1.52+1.24*chunks)
        heat0=.036
    bubbles=np.maximum(0.,.44*fine+.49*melt-.278)
    height=np.clip(height*(1.+.322*bubbles),0.,6.21)
    height*=smooth(.268*(field-.39+2.78*curd+2.1*fine))*smooth(3.*(tomato-.29))
    z=upper+tomato+.016
    cap=round_cut(s,np.column_stack((x,y)),f,z,height,1.,cheese_id,cheese,'melted mozzarella')
    if cap:
        melted,layer=cap
        p=layer[0][:len(layer[0])//2]
        thick=layer[0][len(p):,2]-p[:,2]
        brown=.283+heat0+heat*.74+.193*(thick/(1.897 if not fresh else 2.554)-1.)
        hot=brown+.186*value_noise(p,3.7,r)+.198*value_noise(p,6.43,r)
        attribute(melted,'bake',np.r_[hot*.68,hot].clip(.03,1.))
        bed.cast(layer)
        grease=np.zeros(len(p))
        if not fresh:
            for a,b,size in sites:
                dist=np.hypot(p[:,0]-center[0]-a,p[:,1]-center[1]-b)
                grease=np.maximum(grease,smooth((size+7.4-dist)/9.))
        attribute(melted,'grease',np.tile(grease,2))
    if fresh:
        # A small amount of olive oil initially follows the spoon in a
        # loose spiral. The triangular stencil redistributes it into dips.
        spiral=.5+.5*np.sin(3*t+phase[2]+radius*q*.197+.49*curd)
        initial=(.04+.291*spiral**4)*smooth(field/6.)*np.clip(1.+curd*.61,.11,1.94)
        xy=np.column_stack((x,y))
        floor=z+height+.014
        film,area=film_on_triangles(xy,f,floor,initial,24)
        slick=contour(np.column_stack((xy,floor,film)),f,.039)
        oil=Surface('drizzled olive oil','fce16a',.113,transmission=1.)
        oil.set('IOR',1.466).bump(oil.noise(3.,3),.077,.51)
        ob=glaze(s,'olive oil',slick,oil,ids[3],(.066,.129,1.512))
        s.parts[ob.pass_index]['coating']['poured_cc']=float(initial@area*.001)
        bed.cast(slick)
    elif len(ids)>3:
        # Sample on the same triangular mesh. A cut through one round
        # produces complementary pieces even across two different servings.
        z=z+height+.014
        for j,(a,b,size) in enumerate(sites):
            dist=np.hypot(u-a,v-b)/size
            if dist.min()>1.036: continue
            phi=np.arctan2(v-b,u-a)
            rad=dist*(1.+.027*np.sin(5.*phi+j)+.024*np.cos(3.*phi+j))
            wave=.813+.177*np.sin(4*phi+j)
            lift=np.minimum(rad,1.)**4*wave*.96
            cut=round_cut(s,np.column_stack((x,y)),f,z+lift,
                         1.91+.176*peel+.139*fine,smooth((1.021-rad)*12.),ids[3],materials[3],'pepperoni')
            if cut:
                ob,pep=cut
                pts=pep[0][:len(pep[0])//2]
                d=np.hypot(pts[:,0]-center[0]-a,pts[:,1]-center[1]-b)/size
                attribute(ob,'edge',np.tile(smooth((d-.73)/.41)*.72,2))
                bed.cast(pep)
                z+=np.where(rad<1.03,(1.91+.176*peel+.139*fine)*smooth((1.021-rad)*12.)+lift+.014,0.)
    return float(upper.max())


def pizza(s,base,kind):
    r=s.rng
    bed=dish_bed(kind,base,step=.36)
    fresh=s.menu=='margherita'
    single=s.menu=='slice'
    spicy=s.menu in ('pepperoni','slice')
    recipe={168896:100.,174158:r.uniform(58.,72.),173468:r.uniform(1.62,2.38),
            175043:r.uniform(.34,1.36),171413:r.uniform(.69,4.32)}
    evaporation=r.uniform(13.66,24.11)
    baked=s.mixture('Baked pizza dough',recipe,r.uniform(.363,.489),water_loss=evaporation)
    sauce=s.ingredient('Pizza sauce',172880,r.uniform(.984,1.062))
    cheese=s.ingredient('Mozzarella',170845 if fresh else 170846,r.uniform(.873,1.042))
    ids=(baked,sauce,cheese)
    materials=(bread_material(),tomato_material(),cheese_material(fresh))
    heat=r.uniform(-.058,.157)
    thickness=r.uniform(5.03,8.463)
    rim=r.uniform(14.2,21.15)
    phase=r.uniform(-pi,pi,4)
    count=8 if single else int(r.choice([6,8],p=[.76,.24]))
    radius=(r.uniform(124,148) if kind=='board' else r.uniform(132.,171.)) if single else (
        r.uniform(79.,89.) if kind=='board' else r.uniform(93.,109.))
    start=r.uniform(-pi,pi)
    cuts=start+np.linspace(0.,tau,count+1)
    cuts[1:-1]+=r.uniform(-.056,.056,count-1)
    number=1 if single else count-int(r.choice([0,1,2,3],p=[.55,.23,.17,.05]))
    slices=[]
    seed=int(r.integers(1<<42))
    mid=float(cuts[:2].mean())
    sites=circles(r,radius,rim,fresh,single,mid) if spicy or fresh else []
    if fresh: ids=(*ids,s.ingredient('Olive oil',171413,.911))
    if spicy:
        meat=s.ingredient('Pepperoni',174575,r.uniform(.879,1.036))
        materials=(*materials,pepperoni_material())
        ids=(*ids,meat)
    height=0.
    def now(): return len(s.parts)+1
    groups=[]
    for i in range(number):
        lo,hi=cuts[i:i+2]
        mid=(lo+hi)*.5
        unit=np.array([cos(mid),sin(mid)])
        center=unit*(-radius*.56 if single else r.uniform(.66,2.13))
        groups.append(dict(id=i+1,pieces=[],angle_rad=hi-lo))
        first=now()
        z=bake(s,bed,radius,center,lo,hi,heat,thickness,rim,phase,materials,ids,fresh,seed,sites)
        groups[i]['pieces'].extend(range(first,now()))
        groups[i]['rim']=first+1
        height=max(height,z)
        slices.append((lo,hi,center))
    if fresh:
        leaf=s.ingredient('Fresh basil',172232,.918)
        mat=basil_mat()
        for i in r.choice(number,size=r.integers(max(2,number//2-1),number+1),replace=False):
            lo,hi,center=slices[i]
            dist=r.uniform(.21,.64)
            az=lo+(hi-lo)*r.uniform(.3,.71)
            xy=center+radius*dist*np.array([cos(az),sin(az)])
            groups[i]['pieces'].append(now())
            basil(s,bed,xy,r.uniform(-pi,pi),r.uniform(10.27,18.11),leaf,mat)
    for row in groups:
        row['grams']=sum(s.parts[j]['volume_cc']*s.entries[s.parts[j]['ingredient']]['density_g_cc']
                         for j in row['pieces'])
        row['rim_g']=s.parts[row['rim']]['volume_cc']*s.entries[baked]['density_g_cc']
    s.solver=dict(engine='layered bake',menu=s.menu,radius_mm=radius,whole_count=count,
                  served_count=number,rim_mm=rim,bake_index=heat,slices=groups)
    return (height+base)*.5+2.3
