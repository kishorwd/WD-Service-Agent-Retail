// Runs Apex test classes through the Tooling API and prints results and coverage.
// Usage: node tools/run-apex-tests.mjs WDR_PhoneServiceTest [MoreTests...]
import { AuthInfo, Connection, StateAggregator } from '@salesforce/core';
const alias = process.env.SF_ORG_ALIAS ?? 'DecathlonAI';
const names = process.argv.slice(2);
const username = (await StateAggregator.getInstance()).aliases.getUsername(alias) ?? alias;
const conn = await Connection.create({ authInfo: await AuthInfo.create({ username }) });
const list = names.map((n) => `'${n.replace(/\W/g, '')}'`).join(',');
const classes = (await conn.tooling.query(`SELECT Id, Name, Status, IsValid FROM ApexClass WHERE Name IN (${list})`)).records;
console.log(classes.map((c) => `${c.Name} ${c.Status} valid:${c.IsValid}`).join('\n') || 'no such class');
const id = await conn.request({ method: 'POST', url: `${conn.tooling._baseUrl()}/runTestsAsynchronous`, body: JSON.stringify({ classids: classes.map((c) => c.Id).join(',') }), headers: { 'Content-Type': 'application/json' } });
console.log('run', id);
let run;
for (let i = 0; i < 100; i++) {
    await new Promise((r) => setTimeout(r, 3000));
    [run] = (await conn.tooling.query(`SELECT Status, MethodsEnqueued, MethodsCompleted, MethodsFailed, TestTime FROM ApexTestRunResult WHERE AsyncApexJobId = '${id}'`)).records;
    if (run && ['Completed', 'Failed', 'Aborted'].includes(run.Status)) break;
}
console.log(run ? `${run.Status}: ${run.MethodsCompleted} of ${run.MethodsEnqueued} run, ${run.MethodsFailed} failed, ${run.TestTime}ms` : 'no result yet');
const rows = (await conn.query(`SELECT MethodName, Outcome, Message, StackTrace FROM ApexTestResult WHERE AsyncApexJobId = '${id}' ORDER BY MethodName`)).records;
for (const r of rows) console.log(r.Outcome === 'Pass' ? `pass ${r.MethodName}` : `FAIL ${r.MethodName} | ${(r.Message ?? '').slice(0, 300)} | ${(r.StackTrace ?? '').split('\n')[0]}`);
const cover = (await conn.tooling.query("SELECT ApexClassOrTrigger.Name, NumLinesCovered, NumLinesUncovered FROM ApexCodeCoverageAggregate WHERE ApexClassOrTrigger.Name LIKE 'WDR_Phone%'")).records;
for (const c of cover) console.log(`coverage ${c.ApexClassOrTrigger.Name} ${Math.round((100 * c.NumLinesCovered) / Math.max(1, c.NumLinesCovered + c.NumLinesUncovered))}%`);
process.exit(rows.length && !rows.some((r) => r.Outcome !== 'Pass') ? 0 : 1);
