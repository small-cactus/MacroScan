// Rasterize a closed lasso at the same pixel centers as the visibility pass.
// Half-open intervals give neighboring polygons exactly one shared edge.
function regionMask(w,h,points) {
  const mask=new Uint8Array(w*h)
  for(let y=0;y<h;y++) {
    const cuts=[], cy=y+.5
    for(let i=0,j=points.length-1;i<points.length;j=i++) {
      const [x0,y0]=points[j], [x1,y1]=points[i]
      if((y0>cy)!==(y1>cy)) cuts.push(x0+(x1-x0)*(cy-y0)/(y1-y0))
    }
    cuts.sort((a,b)=>a-b)
    for(let j=0;j+1<cuts.length;j+=2) {
      const x0=Math.max(0,Math.ceil(cuts[j]-.5)), x1=Math.min(w,Math.ceil(cuts[j+1]-.5))
      if(x0<x1) mask.fill(1,y*w+x0,y*w+x1)
    }
  }
  return mask
}

async function unpack(value,Type) {
  const s=atob(value), zipped=new Uint8Array(s.length)
  for(let i=0;i<s.length;i++) zipped[i]=s.charCodeAt(i)
  const stream=new Blob([zipped]).stream().pipeThrough(new DecompressionStream('deflate'))
  const raw=new Uint8Array(await new Response(stream).arrayBuffer())
  const step=Type.BYTES_PER_ELEMENT, n=raw.length/step
  if(!Number.isInteger(n)) throw Error('Invalid array length')
  const bytes=new Uint8Array(raw.length)
  const reverse=new Uint8Array(new Uint16Array([1]).buffer)[0]!==1
  for(let b=0;b<step;b++) {
    const k=reverse?step-b-1:b
    for(let i=0;i<n;i++) bytes[i*step+k]=raw[b*n+i]
  }
  return new Type(bytes.buffer)
}

async function inflate(row) {
  const [obj,pixels,ptr,g]=await Promise.all([unpack(row.obj,Uint16Array),
    unpack(row.pixels,Int32Array),unpack(row.ptr,Uint32Array),unpack(row.g,Float32Array)])
  for(let i=1;i<pixels.length;i++) pixels[i]+=pixels[i-1]
  return {obj,pixels,ptr,g}
}

function filterPieces(data,units,leave){
  const allowed=data.key.map(k=>!data.items[k].target)
  for(const u of data.portions) {
    if(!units.has(u.id)) continue
    for(const id of u.parts) allowed[id-1]=true
    for(const name of leave) for(const id of u.removable[name]||[]) allowed[id-1]=false
  }
  return allowed
}

// Contributions are volumes, never inferred from visible pixel area.
// "Covered" means that the center ray hits another food piece first.
function measure(data,raw,mask,key,part,mode,allow=null) {
  const {obj,pixels,ptr,g}=raw
  const sum=new Float64Array(data.items.length), hidden=new Float64Array(sum.length)
  const pieces=new Float64Array(data.key.length), map=new Float32Array(obj.length)
  let grams=0, protein=0, kcal=0, covered=0
  for(let j=0;j<pieces.length;j++) {
    if(allow&&!allow[j]) continue
    const k=data.key[j], item=data.items[k]
    const chosen=(key<0?item.target:k===key)&&(part<0||part===j)
    const scale=mode==='protein'?item.per_100g.protein_g*.01:1
    let m=0,b=0
    for(let i=ptr[j];i<ptr[j+1];i++) {
      const p=pixels[i]
      if(mask&&!mask[p]) continue
      const v=g[i], behind=obj[p]>0&&obj[p]<=pieces.length&&obj[p]!==j+1
      m+=v
      if(behind) b+=v
      if(chosen&&(mode!=='covered'||behind)) map[p]+=scale*v
    }
    // Whole-unit nutrition includes the part beyond the camera crop. Only
    // in-frame contributions can count as covered or appear on the heatmap.
    if(allow&&!mask&&key<0&&item.target) m=data.total[j]
    pieces[j]=m
    sum[k]+=m
    hidden[k]+=b
    if(chosen) {
      grams+=m
      covered+=b
      protein+=m*item.per_100g.protein_g*.01
      kcal+=m*item.per_100g.kcal*.01
    }
  }
  return {sum,hidden,pieces,map,grams,protein,kcal,covered}
}
