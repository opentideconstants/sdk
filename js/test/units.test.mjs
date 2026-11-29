import {test,before,after} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import * as sdk from '../dist/index.js';
import {materialize_typed_model} from '../dist/canonical.js';

const start=new Date(1798761600*1000),stop=new Date(1798848000*1000);
const times=[1798761600,1798783200,1798804800].map(t=>new Date(t*1000));
// CI uses the committed native vector release.
// OTC_UNITS_NATIVE_JSON provides JSONL + metadata.
const actualRelease=process.env.OTC_UNITS_NATIVE_JSON;
let file=actualRelease,directory;
before(()=>{
    if(actualRelease)return;
    directory=fs.mkdtempSync(path.join(os.tmpdir(),'otc-units-'));
    const {stations,...metadata}=JSON.parse(fs.readFileSync(new URL('../../tests/vectors/1.0/vectors-release.json',import.meta.url),'utf8'));
    const stem=`OTC_${metadata.release.datestamp}`;
    file=path.join(directory,`${stem}.jsonl`);
    fs.writeFileSync(file,stations.map(station=>JSON.stringify(station)+'\n').join(''));
    fs.writeFileSync(path.join(directory,`${stem}.meta.json`),JSON.stringify(metadata));
});
after(()=>{if(directory)fs.rmSync(directory,{recursive:true,force:true});});

const cases=actualRelease?[
    ['heights','OTC-e813b80c',{start,stop,stepS:600,datum:'zero'},'feet',{height:'height_m'}],
    ['heightsAt','OTC-e813b80c',{datum:'zero'},'feet',{height:'height_m'}],
    ['extremes','OTC-e813b80c',{start,stop,datum:'zero'},'feet',{height:'height_m'}],
    ['extremes','OTC-0031a9c4',{start,stop},'feet',{height:'height_m'}],
    ['currents','OTC-00bdf4b5',{start,stop,stepS:600,binNumber:14},'knots',{velocity_major:'velocity_major_ms',velocity_minor:'velocity_minor_ms',speed:'speed_ms'}],
    ['currentEvents','OTC-00bdf4b5',{start,stop,binNumber:14},'knots',{velocity:'velocity_ms'}],
]:[
    ['heights','OTC-V-SYNTHETIC-01',{start,stop,stepS:600,datum:'zero'},'feet',{height:'height_m'}],
    ['heightsAt','OTC-V-SYNTHETIC-01',{datum:'zero'},'feet',{height:'height_m'}],
    ['extremes','OTC-V-SYNTHETIC-01',{start,stop,datum:'zero'},'feet',{height:'height_m'}],
    ['currents','OTC-V-SYNTHETIC-10',{start,stop,stepS:600,binNumber:1},'knots',{velocity_major:'velocity_major_ms',velocity_minor:'velocity_minor_ms',speed:'speed_ms'}],
    ['currentEvents','OTC-V-SYNTHETIC-09',{start,stop,binNumber:1},'knots',{velocity:'velocity_ms'}],
];
const predict=(target,method,station,options)=>method==='heightsAt'?target.heightsAt(station,times,options):target[method](station,options);

for(const mode of ['eager','stream'])test(`actual units, defaults, forwarding and localization (${mode})`,async()=>{
    const client=await sdk.OpenTideConstants.open({file,mode});
    try {
        for(const [method,station,options,units,mapping] of cases){
            const defaultUnits=units==='feet'?'meters':'m/s',divisor=units==='feet'?0.3048:1852/3600;
            const si=await predict(client,method,station,options);
            const explicitSI=await predict(client.release,method,station,{...options,units:defaultUnits});
            assert.deepEqual(explicitSI,si);
            assert.equal(si.units,defaultUnits);
            const selected=await predict(client,method,station,{...options,units});
            const direct=await predict(client.release,method,station,{...options,units});
            assert.deepEqual(direct,selected);
            assert.equal(selected.units,units);
            assert.ok(selected.items.length>0);
            if(station==='OTC-0031a9c4')assert.equal(selected.reference_station_id,'OTC-d77f0463');
            const localized=selected.toLocal('America/New_York');
            assert.equal(localized.units,units);
            selected.items.forEach((item,i)=>{
                assert.equal(item.units,units);
                assert.equal(si.items[i].units,defaultUnits);
                const {units:ignored,...siFields}=si.items[i];
                const {units:selectedUnits,...selectedFields}=item;
                assert.deepEqual(selectedFields,siFields);
                for(const [value,siField] of Object.entries(mapping)){
                    assert.equal(item[value],item[siField]/divisor);
                    assert.equal(si.items[i][value],si.items[i][siField]);
                    assert.equal(localized.items[i][value],item[value]);
                    assert.throws(()=>{item[value]=0;},TypeError);
                }
                assert.equal(localized.items[i].units,units);
                const legacy=new item.constructor(siFields);
                assert.equal(legacy.units,defaultUnits);
                const copy=new item.constructor({...item});
                for(const value of Object.keys(mapping))assert.equal(copy[value],item[value]);
                const model_type=item.constructor.name;
                const native=materialize_typed_model({}, {model_type,fields:[],native_result_fields:{model_type,fields:{...item}}}, {}, model_type).model;
                assert.equal(native.units,units);
                for(const value of Object.keys(mapping))assert.equal(native[value],item[value]);
            });
            const {units:ignored,...legacyFields}=si;
            assert.equal(new si.constructor(legacyFields).units,defaultUnits);
            const copy=new selected.constructor({...selected});
            assert.equal(copy.units,units);
            const model_type=selected.constructor.name;
            const native=materialize_typed_model({}, {model_type,fields:[],native_result_fields:{model_type,fields:{...selected}}}, {}, model_type).model;
            assert.deepEqual(native,selected);
            await assert.rejects(predict(client,method,station,{...options,units:'furlongs'}),e=>e.code==='invalid_argument');
        }
    } finally {client.close();}
});

test('strict attribution follows the admitted reference prediction', async () => {
    const fixture = JSON.parse(fs.readFileSync(new URL('../../conformance/fixtures/predict/OTC_20991231.7.json', import.meta.url), 'utf8'));
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'otc-strict-attribution-'));
    try {
        for (const alternate of [false, true]) {
            const doc = structuredClone(fixture);
            doc.stations = doc.stations.filter(s => ['OTC-P-0001', 'OTC-P-0035'].includes(s.station_id));
            const reference = doc.stations.find(s => s.station_id === 'OTC-P-0001');
            const source = reference.constant_sets.find(s => s.set_id === 'OTC-P-0001/noaa');
            source.fallback = {reason: 'licence_reading', basis: 'Synthetic policy control'};
            reference.constant_sets = [source];
            const subordinate = doc.stations.find(s => s.station_id === 'OTC-P-0035');
            subordinate.subordinate_offsets.licence_id = 'kartverket';
            if (alternate) {
                const later = structuredClone(source);
                later.set_id = 'OTC-P-0001/noaa-z'; later.licence_id = 'gesla-derived'; delete later.fallback;
                reference.constant_sets.push(later);
            }
            const file = path.join(dir, 'OTC_20991231.7.jsonl');
            const {stations, ...meta} = doc;
            fs.writeFileSync(file, stations.map(s => JSON.stringify(s)).join('\n') + '\n');
            fs.writeFileSync(file.replace(/jsonl$/, 'meta.json'), JSON.stringify(meta));
            for (const basis of ['strict', 'as_published_upstream']) {
                const client = await sdk.OpenTideConstants.open({file, mode: 'stream', commercialOnly: true, commercialBasis: basis});
                try {
                    const options = {start: new Date('2027-01-01T08:00:00Z'), stop: new Date('2027-01-02T08:00:00Z')};
                    const station = client.release.requireStation('OTC-P-0035');
                    const attribution = client.release.attribution([station]);
                    if (basis === 'strict' && !alternate) {
                        await assert.rejects(client.release.extremes(station, options), e => e.code === 'reference_unavailable');
                        assert.doesNotMatch(attribution, /Example Ocean Service|Example Mapping Authority/);
                    } else {
                        const result = await client.release.extremes(station, options);
                        assert.equal(result.set_id, basis === 'strict' ? 'OTC-P-0001/noaa-z' : 'OTC-P-0001/noaa');
                        assert.match(attribution, /Example Mapping Authority/);
                        assert.match(attribution, basis === 'strict' ? /Example Gauge Agency/ : /Example Ocean Service/);
                        if (basis === 'strict') assert.doesNotMatch(attribution, /Example Ocean Service/);
                    }
                } finally { client.close(); }
            }
        }
    } finally { fs.rmSync(dir, {recursive: true, force: true}); }
});
