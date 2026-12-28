import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawn, spawnSync} from 'node:child_process';

const script = new URL('./validate-coverage-suite.mjs', import.meta.url).pathname;
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'osrm-coverage-'));
const suiteFile = path.join(temp, 'suite.json');
const routes = [
  {id:'urban',type:'urban',origin:'10.0000,50.0000',destination:'10.0100,50.0100'},
  {id:'rural',type:'rural',origin:'11.0000,51.0000',destination:'11.0200,51.0200'},
  {id:'intercity',type:'inter-settlement',origin:'12.0000,52.0000',destination:'12.0500,52.0500'}
];
const writeSuite = value => fs.writeFileSync(suiteFile, JSON.stringify(value));
const serverFor = handler => new Promise(resolve => {
  const server = http.createServer(handler);
  server.listen(0, '127.0.0.1', () => resolve({server,url:'http://127.0.0.1:'+server.address().port}));
});
const run = (url, env={}) => new Promise(resolve => {
  const child = spawn(process.execPath,[script,url,suiteFile],{env:{...process.env,...env}});
  let stdout='',stderr='';
  child.stdout.on('data',chunk=>stdout+=chunk);
  child.stderr.on('data',chunk=>stderr+=chunk);
  child.on('close',status=>resolve({status,stdout,stderr}));
});
test.after(()=>fs.rmSync(temp,{recursive:true,force:true}));

test('validates representative suite schema and minimum sample count', () => {
  writeSuite(routes);
  const ok = spawnSync(process.execPath,[script,'--validate-only',suiteFile],{encoding:'utf8'});
  assert.equal(ok.status,0,ok.stderr);
  writeSuite(routes.slice(0,2));
  const tooSmall = spawnSync(process.execPath,[script,'--validate-only',suiteFile],{encoding:'utf8'});
  assert.equal(tooSmall.status,2);
  writeSuite(routes.map((route,index)=>index===2?{...route,type:'rural'}:route));
  const missingCorridorType=spawnSync(process.execPath,[script,'--validate-only',suiteFile],{encoding:'utf8'});
  assert.equal(missingCorridorType.status,2);
  writeSuite({requiredTypes:['urban','rural','inter-settlement','edge'],routes});
  const missingEdge=spawnSync(process.execPath,[script,'--validate-only',suiteFile],{encoding:'utf8'});
  assert.equal(missingEdge.status,2);
});
test('rejects duplicate ids, duplicate pairs and invalid coordinates', () => {
  writeSuite([routes[0],{...routes[1],id:'urban'},routes[2]]);
  assert.equal(spawnSync(process.execPath,[script,'--validate-only',suiteFile]).status,2);
  writeSuite([routes[0],{...routes[0],id:'duplicate'},routes[2]]);
  assert.equal(spawnSync(process.execPath,[script,'--validate-only',suiteFile]).status,2);
  writeSuite([{...routes[0],origin:'181,95'},routes[1],routes[2]]);
  assert.equal(spawnSync(process.execPath,[script,'--validate-only',suiteFile]).status,2);
});
test('passes only when every representative route is valid and snaps close enough', async t => {
  writeSuite(routes);
  const mock = await serverFor((req,res) => {
    res.writeHead(200,{'content-type':'application/json'});
    res.end(JSON.stringify({code:'Ok',routes:[{distance:1000,duration:300,legs:[{steps:[{},{}]}]}],waypoints:[{distance:10},{distance:20}]}));
  });
  t.after(()=>mock.server.close());
  const result = await run(mock.url);
  assert.equal(result.status,0,result.stderr);
  const output = JSON.parse(result.stdout.trim().split('\n').at(-1));
  assert.equal(output.status,'passed');
  assert.equal(output.testCount,3);
  assert.deepEqual(output.requiredTypes,['urban','rural','inter-settlement']);
  assert.deepEqual(output.coveredTypes,['urban','inter-settlement','rural']);
});
test('rejects route gaps and distant endpoint snapping', async t => {
  writeSuite(routes);
  const noRoute = await serverFor((req,res) => {res.writeHead(200,{'content-type':'application/json'});res.end(JSON.stringify({code:'NoRoute',routes:[],waypoints:[]}));});
  t.after(()=>noRoute.server.close());
  assert.notEqual((await run(noRoute.url)).status,0);
  const farSnap = await serverFor((req,res) => {res.writeHead(200,{'content-type':'application/json'});res.end(JSON.stringify({code:'Ok',routes:[{distance:1000,duration:300,legs:[{steps:[{}]}]}],waypoints:[{distance:10},{distance:900}]}));});
  t.after(()=>farSnap.server.close());
  assert.notEqual((await run(farSnap.url)).status,0);
});