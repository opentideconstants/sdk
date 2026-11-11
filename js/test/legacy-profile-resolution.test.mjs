import {test} from 'node:test';
import assert from 'node:assert/strict';
import {OpenTideConstants} from '../dist/index.js';

test('legacy profile binds the recommended set when setId is explicit',async()=>{
    const client=await OpenTideConstants.open({file:new URL('../../tests/fixtures/predict/OTC_20991231.7.json',import.meta.url).pathname,mode:'eager'});
    const station='OTC-P-0001', recommended=station+'/noaa', other=station+'/gesla-fit';
    const time=new Date('2025-08-01T12:00:00Z');
    try {
        for(const api of [client,client.release]) {
            for(const profile of ['official','observed-best']) {
                await assert.rejects(api.heightsAt(station,[time],{profile,setId:other}),e=>e.code==='invalid_argument');
                const matching=await api.heightsAt(station,[time],{profile,setId:recommended});
                assert.equal(matching.set_id,recommended);
                assert.equal(matching.resolved_profile,profile);
                assert.ok(Math.abs(matching.items[0].height_m-(-0.16489041268528704))<1e-12);
            }
            const explicit=await api.heightsAt(station,[time],{setId:other});
            assert.equal(explicit.set_id,other);assert.equal(explicit.resolved_profile,null);
            assert.ok(Math.abs(explicit.items[0].height_m-0.1175512225758546)<1e-12);
            const implicit=await api.heightsAt(station,[time],{});
            assert.equal(implicit.set_id,recommended);assert.equal(implicit.resolved_profile,'observed-best');
            assert.ok(Math.abs(implicit.items[0].height_m-(-0.16489041268528704))<1e-12);
            const official=await api.heightsAt(station,[time],{profile:'official'});
            assert.equal(official.set_id,recommended);assert.equal(official.resolved_profile,'official');
            assert.ok(Math.abs(official.items[0].height_m-(-0.16489041268528704))<1e-12);
        }
    } finally {client.close();}
});
