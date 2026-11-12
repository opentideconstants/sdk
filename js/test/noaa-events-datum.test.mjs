import {test,before,after} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {OpenTideConstants} from '../dist/index.js';

const stationId='OTC-P-0035',modelId=stationId+'/fes2022';
const offsetId=stationId+'/subordinate-offsets/OTC-P-0001';
const start=new Date('2027-01-01T00:00:00-08:00'),stop=new Date('2027-01-02T00:00:00-08:00');
const times=[start,new Date('2027-01-01T12:00:00-08:00')];
let directory,file;

before(()=>{
    const document=JSON.parse(fs.readFileSync(new URL('../../tests/noaa-events-datum.json',import.meta.url),'utf8'));
    directory=fs.mkdtempSync(path.join(os.tmpdir(),'otc-event-datum-'));
    file=path.join(directory,`OTC_${document.release.datestamp}.json`);
    fs.writeFileSync(file,JSON.stringify(document));
});
after(()=>{if(directory)fs.rmSync(directory,{recursive:true,force:true});});

async function withRelease(run) {
    const client=await OpenTideConstants.open({file,mode:'eager'});
    try { await run(client); }
    finally { client.close(); }
}

test('datum source discovery validates sets and release ownership', async () => {
    const client=await OpenTideConstants.open({file:new URL('../../tests/fixtures/predict/OTC_20991231.7.json',import.meta.url).pathname,mode:'eager'});
    const other=await OpenTideConstants.open({file:new URL('../../tests/fixtures/good/OTC_20991231.2.json',import.meta.url).pathname,mode:'eager'});
    try {
        const result=client.datumSources('OTC-P-0001');
        assert.equal(result.selected_set_id,'OTC-P-0001/noaa');
        assert.equal(result instanceof Promise,false);
        assert.equal(Object.isFrozen(result.alternative_paths),true);
        assert.throws(()=>client.datumSources('OTC-P-0001',{setId:'missing'}),error=>error.code==='invalid_argument');
        assert.throws(()=>client.datumSources(other.stations()[Symbol.iterator]().next().value),error=>error.code==='invalid_argument');
    } finally { client.close();other.close(); }
    assert.throws(()=>client.release.datumSources('OTC-P-0001'),error=>error.code==='io');
});

test('default events use NOAA offsets while explicit choices and continuous heights keep the model',()=>withRelease(async client=>{
    for(const api of [client,client.release]){
        const ordinary=await api.extremes(stationId,{start,stop});
        const explicit=await api.extremes(stationId,{start,stop,offsetId});
        assert.equal(ordinary.source,'noaa');
        assert.equal(ordinary.method,'folded_offsets');
        assert.equal(ordinary.reference_station_id,'OTC-P-0001');
        assert.equal(ordinary.offset_id,offsetId);
        assert.equal(ordinary.items.length,4);
        assert.deepEqual(ordinary.items,explicit.items);
        assert.deepEqual((await api.extremes(stationId,{start,stop,datum:'chart'})).items,explicit.items);

        const model=await api.extremes(stationId,{start,stop,setId:modelId});
        assert.equal(model.source,'fes2022');
        assert.equal(model.set_id,modelId);
        assert.equal(model.method,'harmonic');
        assert.equal(model.items.length,4);
        for(const profile of ['official','observed-best']){
            const selected=await api.extremes(stationId,{start,stop,profile});
            assert.equal(selected.set_id,modelId);
            assert.equal(selected.resolved_profile,profile);
            assert.deepEqual(selected.items,model.items);
        }

        const continuous=await api.heightsAt(stationId,times);
        assert.equal(continuous.set_id,modelId);
        assert.equal(continuous.source,'fes2022');
        assert.deepEqual(continuous.items,(await api.heightsAt(stationId,times,{setId:modelId})).items);
        const sampled=await api.heights(stationId,{start,stop,stepS:21600});
        assert.equal(sampled.set_id,modelId);
        assert.deepEqual(sampled.items,(await api.heights(stationId,{start,stop,stepS:21600,setId:modelId})).items);
        await assert.rejects(api.heightsAt(stationId,times,{datum:'chart'}),error=>error.code==='datum_unavailable');
        await assert.rejects(api.extremes(stationId,{start,stop,setId:modelId,offsetId}),error=>error.code==='invalid_argument');
    }
    assert.equal(client.requireStation(stationId).recommendedSet.set_id,modelId);
}));

test('source datum discovery preserves original values, metadata, scope and immutability',()=>withRelease(async client=>{
    const station=client.requireStation(stationId),source=station.raw.source_records[0];
    const result=client.datumSources(station);
    assert.deepEqual(client.release.datumSources(station),result);
    assert.equal(result.selected_set_id,modelId);
    assert.deepEqual(result.prediction_binding,{chart_datum:null,status:'unbound',limitations:['model_zero_not_bound_to_chart_datum']});
    assert.equal(client.datums(station).chart_datum,null);
    assert.deepEqual(result.declarations.reduce((counts,value)=>({...counts,[value.scope]:counts[value.scope]+1}),{station:0,set:0,offset:0}),{station:6,set:1,offset:2});

    const candidates=source.retained_datums.map((candidate,index)=>{
        const declaration=result.declarations.find(value=>value.field_path===`$["source_records"][0]["retained_datums"][${index}]`);
        assert.equal(declaration.scope,'station');
        assert.equal(declaration.set_id,null);
        assert.strictEqual(declaration.candidate,candidate);
        assert.strictEqual(declaration.provenance,source.provenance);
        for(const key of ['source','source_record_id','source_version','disposition','licence_id','published_set_ids'])assert.deepEqual(declaration[key],source[key]);
        return declaration.candidate;
    });
    assert.deepEqual(candidates.map(value=>value.units),['m','hours','unknown','hours']);
    assert.equal(candidates[0].values.msl,1.12);
    assert.equal(candidates[0].frame,'synthetic_station_datum');
    assert.equal(candidates[1].values.hwi,2);
    assert.equal(candidates[2].values.datum,3);
    assert.deepEqual(candidates[1],candidates[3]);
    assert.notStrictEqual(candidates[1],candidates[3]);

    const label=result.declarations.find(value=>value.field_path==='$["source_records"][0]["original_metadata"]["DATUM INFORMATION"]');
    assert.equal(label.candidate,'Synthetic Station Datum');
    const embedded=result.declarations.find(value=>value.field_path==='$["source_records"][0]["original_metadata"]["harmonic_models_json"]::json[0]["datum"]');
    assert.equal(embedded.scope,'station');
    assert.equal(embedded.set_id,null);
    assert.deepEqual(embedded.candidate,JSON.parse(source.original_metadata.harmonic_models_json)[0].datum);

    assert.equal(Object.isFrozen(result),true);
    assert.equal(Object.isFrozen(result.declarations),true);
    assert.equal(Object.isFrozen(candidates[0].values),true);
    assert.throws(()=>{candidates[0].values.msl=99;},TypeError);
    const selected=client.datumSources(station,{setId:modelId});
    assert.equal(selected.declarations.some(value=>value.scope==='offset'),false);
    assert.deepEqual(selected.declarations.filter(value=>value.scope==='station'),result.declarations.filter(value=>value.scope==='station'));
    assert.deepEqual(selected.alternative_paths,result.alternative_paths);
}));

test('stored offset routes preserve their own datum and source attribution',()=>withRelease(async client=>{
    const station=client.requireStation(stationId),result=client.datumSources(station);
    const wrapper=station.raw.subordinate_offset_alternatives[0];
    assert.deepEqual(result.alternative_paths.map(value=>[value.kind,value.set_id,value.offset_id]),[
        ['set',modelId,null],['offset',null,offsetId],['offset',null,wrapper.offset_id],
    ]);
    const primary=result.declarations.find(value=>value.field_path==='$["subordinate_offsets"]["datum"]');
    assert.strictEqual(primary.candidate,station.raw.subordinate_offsets.datum);
    assert.equal(primary.source,null);
    assert.equal(primary.provenance,null);

    const stored=result.alternative_paths[2];
    assert.strictEqual(stored.datum,wrapper.offsets.datum);
    assert.equal(stored.chart_datum,'mllw');
    assert.equal(stored.datum.named.mllw,0);
    assert.equal(stored.datum.named.msl,0.95);
    const declaration=result.declarations.find(value=>value.field_path==='$["subordinate_offset_alternatives"][0]["offsets"]["datum"]');
    assert.equal(declaration.scope,'offset');
    assert.equal(declaration.set_id,null);
    assert.strictEqual(declaration.candidate,wrapper.offsets.datum);
    assert.strictEqual(declaration.provenance,wrapper.offsets.provenance);
    for(const key of ['source','source_record_id','source_version','licence_id'])assert.equal(declaration[key],wrapper.offsets[key]);
    assert.ok(stored.qualifications.some(value=>value.field_path==='$["subordinate_offset_alternatives"][0]["offsets"]["qc_status"]'&&value.value==='flagged'));
    assert.ok(stored.qualifications.some(value=>value.field_path==='$["subordinate_offset_alternatives"][0]["offsets"]["qc_flags"]'&&value.value===wrapper.offsets.qc_flags));
}));

test('datum alternatives include unavailable and flagged sets without changing selection',()=>withRelease(async client=>{
    const station=client.requireStation('OTC-P-0042');
    const result=client.datumSources(station);
    assert.equal(result.selected_set_id,'OTC-P-0042/gesla-fit');
    assert.deepEqual(result.alternative_paths.map(value=>value.set_id),station.raw.constant_sets.map(value=>value.set_id));
    const unavailable=result.alternative_paths.find(value=>value.set_id==='OTC-P-0042/noaa-a-noc');
    assert.ok(unavailable.qualifications.some(value=>value.value==='no_constants'));
    const flagged=client.datumSources(station,{setId:'OTC-P-0042/noaa-b-flagged'});
    assert.equal(flagged.prediction_binding.status,'bound');
    assert.equal(flagged.prediction_binding.chart_datum,'mllw');
    assert.ok(flagged.alternative_paths.some(value=>value.set_id==='OTC-P-0042/noaa-c-ok'));
    await assert.rejects(client.extremes(station,{start,stop,setId:unavailable.set_id}),error=>error.code==='no_constants');
}));
