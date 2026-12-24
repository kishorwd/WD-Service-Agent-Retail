// Regenerates the interim employee-type copy of the voice agent from the service agent source.
// The interim copy runs as the calling user, so the gateway's preview mode works before the service agent's
// Einstein Agent User exists or before a publish. Behaviour, actions and instructions are identical.
// Usage (from the Salesforce project root):
//   node <gateway>/tools/sync-interim-agent.mjs [AgentApiName] [packageDir]
//   defaults: WD_Retail_Voice_Concierge  force-app/main/default
import fs from 'node:fs';
import path from 'node:path';

const name = process.argv[2] ?? process.env.AGENT_NAME ?? 'WD_Retail_Voice_Concierge';
const interimName = `${name}_Interim`;
const bundles = path.resolve(process.argv[3] ?? process.env.PACKAGE_DIR ?? path.join('force-app', 'main', 'default'), 'aiAuthoringBundles');
const source = fs.readFileSync(path.join(bundles, name, `${name}.agent`), 'utf8');
const interim = source
    .replace(/\naccess:\n    default_agent_user: "[^"]*"\n/, '\n')
    .replace(`developer_name: "${name}"`, `developer_name: "${interimName}"`)
    .replace(/agent_label: "([^"]*)"/, 'agent_label: "$1 (Interim)"')
    .replace('agent_type: "AgentforceServiceAgent"', 'agent_type: "AgentforceEmployeeAgent"')
    .replace(/description: "/, `description: "INTERIM employee-type copy of ${name}, used by the voice gateway preview mode. `);
if (interim === source || interim.includes('default_agent_user') || !interim.includes('AgentforceEmployeeAgent')) {
    throw new Error('Interim copy could not be generated; check the source config block.');
}
const dir = path.join(bundles, interimName);
fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(dir, `${interimName}.agent`), interim);
fs.copyFileSync(path.join(bundles, name, `${name}.bundle-meta.xml`), path.join(dir, `${interimName}.bundle-meta.xml`));
console.log('Wrote', path.join(dir, `${interimName}.agent`));
