"""PBR surface recipes in real spatial units. No source photos or image planes."""
import bpy


def color(h):
    def linear(x):
        return x/12.92 if x < .04045 else ((x+.055)/1.055)**2.4
    return tuple(linear(int(h[i:i+2],16)/255) for i in (0,2,4))+(1.,)


class Surface:
    def __init__(self, name, base, rough=.44, *, metal=0., coat=0., scatter=0., transmission=0.):
        self.mat = bpy.data.materials.new(name)
        self.mat.use_nodes = True
        self.tree = self.mat.node_tree
        self.p = self.tree.nodes.get('Principled BSDF')
        self.coord = self.node("TexCoord").outputs['Object']
        self.set("Base Color",color(base))
        self.set("Roughness",rough)
        self.set("Metallic",metal)
        self.set("Coat Weight",coat)
        self.set("Transmission Weight",transmission)
        self.set("IOR",1.47 if not scatter else 1.38)
        if scatter:
            self.set("Subsurface Weight",.31)
            self.set("Subsurface Scale",scatter/1000)
            self.set("Subsurface Radius",(1.,.55,.32))

    def node(self, kind):
        return self.tree.nodes.new("ShaderNode"+kind)

    def set(self, name, value):
        if isinstance(value,bpy.types.NodeSocket):
            self.tree.links.new(value,self.p.inputs[name])
        else:
            self.p.inputs[name].default_value=value
        return self

    def math(self, operation, *values):
        m=self.node("Math")
        m.operation=operation
        for index,value in enumerate(values):
            if isinstance(value,bpy.types.NodeSocket):
                self.tree.links.new(value,m.inputs[index])
            else:
                m.inputs[index].default_value=value
        return m.outputs[0]

    def cells(self, spacing_mm, *, edges=False):
        node=self.node('TexVoronoi')
        node.feature='DISTANCE_TO_EDGE' if edges else 'F1'
        self.tree.links.new(self.coord,node.inputs['Vector'])
        node.inputs['Scale'].default_value=1000./spacing_mm
        return node.outputs['Distance']

    def axis(self, which, generated=False):
        separate = self.node('SeparateXYZ')
        self.tree.links.new(self.node('TexCoord').outputs['Generated'] if generated else self.coord,separate.inputs[0])
        return separate.outputs[which]

    def noise(self, scale_mm, detail=5., warp=.14, stretch=(1,1,1), random=True):
        scale = self.node('VectorMath')
        scale.operation = 'MULTIPLY'
        scale.inputs[1].default_value = tuple(1000./(scale_mm*s) for s in stretch)
        self.tree.links.new(self.coord,scale.inputs[0])
        n = self.node('TexNoise')
        n.inputs['Scale'].default_value = 1.
        n.inputs['Roughness'].default_value = .59
        n.inputs['Detail'].default_value = detail
        n.inputs['Distortion'].default_value = warp
        self.tree.links.new(scale.outputs[0],n.inputs["Vector"])
        if random:
            n.noise_dimensions='4D'
            self.tree.links.new(self.node('ObjectInfo').outputs['Random'],n.inputs['W'])
        return n.outputs["Fac"]

    def ramp(self, source, stops):
        r = self.node("ValToRGB")
        self.tree.links.new(source,r.inputs[0])
        el = r.color_ramp.elements
        el.remove(el[1])
        for i,(t,c) in enumerate(stops):
            e = el[0] if i==0 else el.new(t)
            e.position=t
            e.color=color(c) if isinstance(c,str) else (c,c,c,1.)
        return r.outputs[0]

    def mix(self, a, b, factor, mode='MIX'):
        m = self.node("MixRGB")
        m.blend_type=mode
        for i,v in enumerate((factor,a,b)):
            if isinstance(v,bpy.types.NodeSocket):
                self.tree.links.new(v,m.inputs[i])
            else:
                m.inputs[i].default_value=color(v) if isinstance(v,str) else v
        return m.outputs[0]

    def transmit_shadows(self, rgb, *, translucent=0.):
        """Attenuate direct light without a refractive caustic path.

        Camera and indirect paths still see the full refractive BSDF. Use
        only on thin layers or clear materials, with linear transmittance.
        """
        path=self.node('LightPath')
        direct=self.node('BsdfTransparent')
        direct.inputs['Color'].default_value=(*rgb,1.)
        mixed=self.node('MixShader')
        self.tree.links.new(path.outputs['Is Shadow Ray'],mixed.inputs[0])
        closure=self.p.outputs[0]
        if translucent:
            # Starchy kernels have a diffuse transmitted component in
            # addition to their subsurface and specular response.
            thin=self.node('BsdfTranslucent')
            self.tree.links.new(self.p.inputs['Base Color'].links[0].from_socket,thin.inputs['Color'])
            link=self.node('MixShader')
            link.inputs[0].default_value=translucent
            self.tree.links.new(closure,link.inputs[1])
            self.tree.links.new(thin.outputs[0],link.inputs[2])
            closure=link.outputs[0]
            self.mat['diffuse_transmission_fraction']=float(translucent)
        self.tree.links.new(closure,mixed.inputs[1])
        self.tree.links.new(direct.outputs[0],mixed.inputs[2])
        self.tree.links.new(mixed.outputs[0],self.tree.nodes.get('Material Output').inputs['Surface'])
        return self

    def bump(self, height, distance_mm, strength=.45):
        bump = self.node("Bump")
        bump.inputs['Strength'].default_value = strength
        bump.inputs['Distance'].default_value = distance_mm*.001
        self.tree.links.new(height,bump.inputs["Height"])
        if self.p.inputs["Normal"].is_linked:
            self.tree.links.new(self.p.inputs["Normal"].links[0].from_socket,bump.inputs["Normal"])
        return self.set('Normal',bump.outputs[0])


def mottled(name, palette, size, pores, relief, rough=.44, *, stretch=(1,1,1), **kw):
    s=Surface(name,palette[0],rough,**kw)
    col=s.ramp(s.noise(size,stretch=stretch),list(zip(
        [.29+i*.42/(len(palette)-1) for i in range(len(palette))],palette)))
    grain=s.noise(pores,detail=3,stretch=stretch)
    s.set('Base Color',s.mix(col,grain,.09,'MULTIPLY'))
    s.set('Roughness',s.ramp(grain,[(.25,max(.03,rough-.14)),(.75,min(.96,rough+.14))]))
    return s.bump(grain,relief).mat


def material_passes(view_layer):
    """Radiometrically independent PBR channels for the sharp pinhole pass."""
    # Record the physical first interface, including clear films. Mixing
    # transparent closures into this pass could instead return the plate.
    for m in bpy.data.materials:
        if not m.use_nodes: continue
        tree=m.node_tree
        bsdf=tree.nodes.get('Principled BSDF')
        output=tree.nodes.get('Material Output')
        if bsdf and output:
            # RGB already saw any custom closures. Direct the readout
            # through the first surface even for a mixed clear emulsion.
            tree.links.new(bsdf.outputs[0],output.inputs['Surface'])
    for name, kind, socket in (('Base','COLOR','Base Color'), ('Rough','VALUE','Roughness'),
                                ('Metal','VALUE','Metallic'), ('Coat','VALUE','Coat Weight'),
                                ('PassIOR','VALUE','IOR'), ('PassTransmit','VALUE','Transmission Weight'),
                                ('Scatter','VALUE','Subsurface Weight'), ('ScatterScale','VALUE','Subsurface Scale'),
                                ('Facet','COLOR','True Normal'), ('Smooth','COLOR','Normal'),
                                ('Relief','COLOR','Normal'), ('Location','COLOR','Position')):
        aov=view_layer.aovs.add()
        aov.name=name
        aov.type=kind
        for mat in bpy.data.materials:
            if not mat.use_nodes: continue
            tree=mat.node_tree
            bsdf=tree.nodes.get("Principled BSDF")
            if not bsdf: continue
            output=tree.nodes.new("ShaderNodeOutputAOV")
            output.aov_name=name
            dest=output.inputs['Color' if kind=='COLOR' else 'Value']
            if name in ('Facet','Smooth','Relief','Location'):
                # True face, interpolated surface and material normal can
                # differ. Export all three in the same world coordinate system.
                if name=='Relief' and bsdf.inputs['Normal'].is_linked:
                    origin=bsdf.inputs['Normal'].links[0].from_socket
                else:
                    origin=tree.nodes.new("ShaderNodeNewGeometry").outputs[socket]
                tree.links.new(origin,dest)
                continue
            source=bsdf.inputs[socket]
            if source.is_linked:
                tree.links.new(source.links[0].from_socket,dest)
            else:
                dest.default_value=source.default_value
