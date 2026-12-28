#!/usr/bin/env node
import fs from 'node:fs';
const fail = message => { throw new Error(message); };
const read = file => { if (!fs.existsSync(file) || fs.lstatSync(file).isSymbolicLink() || !fs.statSync(file).isFile()) fail('Report must be an existing regular file: ' + file); try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { fail('Invalid JSON report: ' + file); } };
const [baselinePath,candidatePath] = process.argv.slice(2);
if (!baselinePath || !candidatePath || process.argv.length !== 4) { console.error('Usage: compare-coverage-reports.mjs BASELINE_MANIFEST CANDIDATE_COVERAGE_REPORT'); process.exit(2); }
try {
 const baseManifest=read(baselinePath), baseline=baseManifest.coverageTest || baseManifest, candidate=read(candidatePath);
 if (baseline.status!=='passed' || candidate.status!=='passed' || !Array.isArray(baseline.results) || !Array.isArray(candidate.results) || baseline.results.length<3 || candidate.results.length<3) fail('Both reports must contain at least 3 passing route results.');
 if (!Array.isArray(baseline.requiredTypes) || !Array.isArray(candidate.requiredTypes) ||
     !['urban','rural','inter-settlement'].every(type => baseline.requiredTypes.includes(type) && candidate.requiredTypes.includes(type)) ||
     baseline.requiredTypes.slice().sort().join(',') !== candidate.requiredTypes.slice().sort().join(',')) fail('Baseline and candidate must satisfy the same required corridor types.');
 if (baseline.results.some(route => typeof route.type !== 'string') || candidate.results.some(route => typeof route.type !== 'string')) fail('Every compared route must declare its corridor type.');
 const maxDistance=Number(process.env.OSRM_MAX_DISTANCE_CHANGE_PERCENT ?? 30), maxDuration=Number(process.env.OSRM_MAX_DURATION_CHANGE_PERCENT ?? 60);
 if (![maxDistance,maxDuration].every(Number.isFinite) || maxDistance<0 || maxDuration<0) fail('Regression thresholds must be finite non-negative percentages.');
 const oldById=new Map(baseline.results.map(x=>[x.id,x])), newById=new Map(candidate.results.map(x=>[x.id,x]));
 if (oldById.size!==baseline.results.length || newById.size!==candidate.results.length || oldById.size!==newById.size) fail('Baseline and candidate must contain the same unique route IDs.');
 const comparisons=[];
 for (const [id,old] of oldById) { const next=newById.get(id); if(!next) fail('Candidate lost required route: '+id); if(old.origin!==next.origin || old.destination!==next.destination) fail('Route coordinates changed for '+id); if(old.type!==next.type) fail('Corridor type changed for '+id); for(const key of ['distanceMeters','durationSeconds']) if(!Number.isFinite(old[key]) || old[key]<=0 || !Number.isFinite(next[key]) || next[key]<=0) fail('Invalid '+key+' for '+id); const d=Math.abs((next.distanceMeters-old.distanceMeters)/old.distanceMeters)*100, t=Math.abs((next.durationSeconds-old.durationSeconds)/old.durationSeconds)*100; if(d>maxDistance) fail(id+': distance changed by '+d.toFixed(1)+'% (limit '+maxDistance+'%).'); if(t>maxDuration) fail(id+': duration changed by '+t.toFixed(1)+'% (limit '+maxDuration+'%).'); comparisons.push({id,baselineDistanceMeters:old.distanceMeters,candidateDistanceMeters:next.distanceMeters,distanceChangePercent:Number(d.toFixed(2)),baselineDurationSeconds:old.durationSeconds,candidateDurationSeconds:next.durationSeconds,durationChangePercent:Number(t.toFixed(2))}); }
 console.log(JSON.stringify({status:'passed',comparedAt:new Date().toISOString(),routeCount:comparisons.length,thresholds:{distanceChangePercent:maxDistance,durationChangePercent:maxDuration},comparisons}));
} catch(error) { console.error(error.message || String(error)); process.exit(1); }
