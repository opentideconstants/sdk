import inventory from './production-facts.json' with { type: 'json' };
import { UnsupportedConstituentError, UnsupportedError } from '../errors.js';

interface Satellite { weight:number; phase_degrees:number; perigee:number; node:number; solar_perigee:number }
interface Fact { angular_weights?:Record<string,number>; factor_powers?:Record<string,number>; harmonic_satellites?:Satellite[] }
const facts:Record<string,Fact> = inventory.facts;
const rad=Math.PI/180, degrees=180/Math.PI;
const sin=(x:number)=>Math.sin(x*rad), cos=(x:number)=>Math.cos(x*rad);
const atan=(y:number,x:number)=>Math.atan2(y,x)*degrees;
export function perigee(seconds:number):number {const t=(seconds+2209032000)/3155760000;return 334+19/60+40.87/3600+(3960+392515.94/3600)*t-37.24/3600*t*t-0.045/3600*t*t*t;}

/** Source-specific corrections evaluated independently at a UTC noon or year midpoint. */
export function corrections(seconds:number,names:readonly string[]): Map<string,readonly [number,number,number]> {
    const t=(seconds+2209032000)/3155760000;
    const p=perigee(seconds);
    const p1=281+13/60+15/3600+6189.03/3600*t+1.63/3600*t*t+0.012/3600*t*t*t;
    const node=259+10/60+57.12/3600-(1800+482912.63/3600)*t+7.58/3600*t*t+0.008/3600*t*t*t;
    const w=23+27/60+8.26/3600,j=5+8/60+43.3546/3600;
    const inclination=Math.acos(cos(w)*cos(j)-sin(w)*sin(j)*cos(node))*degrees;
    const nu=Math.asin(sin(j)*sin(node)/sin(inclination))*degrees;
    const xi=node-atan(sin(w)*sin(node)/sin(inclination),cos(node)*cos(nu)+sin(node)*sin(nu)*cos(w));
    const pp=p-xi, q=atan(0.483*sin(pp),cos(pp));
    const r=atan(sin(2*pp),1/(6*Math.tan(inclination*rad/2)**2)-cos(2*pp));
    const np=atan(sin(2*inclination)*sin(nu),sin(2*inclination)*cos(nu)+0.3347);
    const npp=atan(sin(inclination)**2*sin(2*nu),sin(inclination)**2*cos(2*nu)+0.0727);
    const s=sin(inclination),c=cos(inclination/2),h=sin(inclination/2),tan=Math.tan(inclination*rad/2);
    const f75=s*c*c/0.38,f78=c**4/0.9154;
    const factors:Record<string,number>={'73':(2/3-s*s)/0.5021,'74':s*s/0.1578,'75':f75,'76':sin(2*inclination)/0.7214,'77':s*h*h/0.0164,'78':f78,'79':s*s/0.1565,'144':(1-10*h*h+15*h**4)*c*c/0.5873,'149':c**6/0.8758,'206':f75*Math.sqrt(2.31+1.435*cos(2*pp)),'215':f78*Math.sqrt(1-12*tan*tan*cos(2*pp)+36*tan**4),'227':Math.sqrt(0.8965*sin(2*inclination)**2+0.6001*sin(2*inclination)*cos(nu)+0.1006),'235':Math.sqrt(19.0444*s**4+2.7702*s*s*cos(2*nu)+0.0981)};
    const angles:Record<string,number>={nu,xi,nu_prime:np,twice_nu_double_prime:npp,q,r,perigee_minus_xi_minus_q:pp-q};
    const out=new Map<string,readonly [number,number,number]>();
    for(const name of names){
        const fact=facts[name]; if(!fact)throw new UnsupportedConstituentError(`unsupported daily constituent ${name}`,{constituent:name});
        let factor=1,phase=0;
        if(fact.harmonic_satellites){let re=1,im=0;for(const sat of fact.harmonic_satellites){const a=sat.phase_degrees+sat.perigee*p+sat.node*node+sat.solar_perigee*p1;re+=sat.weight*cos(a);im+=sat.weight*sin(a);}factor=Math.hypot(re,im);phase=atan(im,re);}
        else {for(const [key,power] of Object.entries(fact.factor_powers??{})){if(!(key in factors))throw new UnsupportedError(`unknown daily factor ${key}`);factor*=factors[key]**power;}for(const [key,weight] of Object.entries(fact.angular_weights??{})){if(!(key in angles))throw new UnsupportedError(`unknown daily angle ${key}`);phase+=weight*angles[key];}}
        out.set(name,[factor,phase,fact.angular_weights?.['q']??0]);
    }
    return out;
}
