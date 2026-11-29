// Synchronous SHA-256 follows the SDK's existing Swift SHA256 implementation.
const K = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2];
export function historicalSha256(input: Uint8Array): string {
    const len=input.length,padded=Math.ceil((len+9)/64)*64,data=new Uint8Array(padded);data.set(input);data[len]=0x80;
    const view=new DataView(data.buffer),bits=len*8;view.setUint32(padded-8,Math.floor(bits/0x100000000),false);view.setUint32(padded-4,bits>>>0,false);
    const h=[0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19],w=new Uint32Array(64),r=(x:number,n:number)=>(x>>>n)|(x<<(32-n));
    for(let pos=0;pos<padded;pos+=64){
        for(let i=0;i<16;i++)w[i]=view.getUint32(pos+i*4,false);
        for(let i=16;i<64;i++){const x=w[i-15]!,y=w[i-2]!;w[i]=(w[i-16]!+(r(x,7)^r(x,18)^(x>>>3))+w[i-7]!+(r(y,17)^r(y,19)^(y>>>10)))>>>0;}
        let [a,b,c,d,e,f,g,z]=h as [number,number,number,number,number,number,number,number];
        for(let i=0;i<64;i++){const t=(z+(r(e,6)^r(e,11)^r(e,25))+((e&f)^((~e)&g))+K[i]!+w[i]!)>>>0,u=((r(a,2)^r(a,13)^r(a,22))+((a&b)^(a&c)^(b&c)))>>>0;z=g;g=f;f=e;e=(d+t)>>>0;d=c;c=b;b=a;a=(t+u)>>>0;}
        [a,b,c,d,e,f,g,z].forEach((v,i)=>{h[i]=(h[i]!+v)>>>0;});
    }
    return h.map(v=>v.toString(16).padStart(8,'0')).join('');
}
export function historicalBytes(value: unknown): Uint8Array {
    const output:number[]=[],encoder=new TextEncoder();
    const u32=(v:number)=>{if(!Number.isSafeInteger(v)||v<0||v>0xffffffff)throw new Error('invalid length');output.push((v>>>24)&255,(v>>>16)&255,(v>>>8)&255,v&255);};
    const visit=(v:unknown):void=>{
        if(v===null){output.push(90);return;}
        if(typeof v==='boolean'){output.push(v?84:70);return;}
        if(typeof v==='number'){if(!Number.isFinite(v))throw new Error('nonfinite');output.push(78);const bytes=new Uint8Array(8);new DataView(bytes.buffer).setFloat64(0,v===0?0:v,false);output.push(...bytes);return;}
        if(typeof v==='string'){for(let i=0;i<v.length;i++){const c=v.charCodeAt(i);if(c>=0xd800&&c<=0xdbff){const d=v.charCodeAt(++i);if(!(d>=0xdc00&&d<=0xdfff))throw new Error('invalid unicode');}else if(c>=0xdc00&&c<=0xdfff)throw new Error('invalid unicode');}const bytes=encoder.encode(v);output.push(83);u32(bytes.length);for(const b of bytes)output.push(b);return;}
        if(Array.isArray(v)){output.push(65);u32(v.length);v.forEach(visit);return;}
        if(v&&typeof v==='object'){const o=v as Record<string,unknown>;const keys=Object.keys(o).sort((a,b)=>{const x=encoder.encode(a),y=encoder.encode(b);for(let i=0;i<Math.min(x.length,y.length);i++)if(x[i]!==y[i])return x[i]!-y[i]!;return x.length-y.length;});output.push(79);u32(keys.length);for(const key of keys){visit(key);visit(o[key]);}return;}
        throw new Error('invalid json');
    };
    visit(value);return new Uint8Array(output);
}
export function historicalProjection(value: Record<string, unknown>): Uint8Array {
    const pick=(v:unknown,keys:string[])=>{if(!v||typeof v!=='object'||Array.isArray(v))throw new Error('missing object');const o=v as Record<string,unknown>,out:Record<string,unknown>={};for(const k of keys){if(!Object.hasOwn(o,k))throw new Error('missing field');out[k]=o[k];}return out;};
    const top=pick(value,['offset_id','source','source_type','source_version','source_record_id','qc_status','reference_station_id','height_adjusted_type','time_offset_high_min','time_offset_low_min','height_offset_high','height_offset_low','datum']);
    top['vintage']=pick(value['vintage'],['publication_year','source_lifecycle','current_validity','current_accuracy','removal_events']);
    const provenance=pick(value['provenance'],['source_manifest_sha256','book','annual_table_row','printed_page','pdf_page','raw_row_text']);
    const raw=value['provenance'] as Record<string,unknown>;
    provenance['id_crosswalk']=pick(raw['id_crosswalk'],['legacy_id','status','modern_alias_verified']);
    provenance['reference_binding']=pick(raw['reference_binding'],['noaa_id','station_id','mapping_status']);
    top['provenance']=provenance;
    const domain=new TextEncoder().encode('OTC-HISTORICAL-FIXED-V1\0'),bytes=historicalBytes(top),out=new Uint8Array(domain.length+bytes.length);out.set(domain);out.set(bytes,domain.length);return out;
}
