// Checks that core words an agent's log (`agentLogWords`, src/agent-words.ts) as fixtures/agent-log.json has it, which the
// apps' own words are held to as well (AgentLogWordsTests in the Kit), and that the file has every kind of entry and
// every action in it.
import { readFileSync } from "node:fs";
import { agentLogWords } from "../src/agent-words.ts";
import { AGENT_LOG_KINDS } from "../src/agents.ts";

const cases = JSON.parse(readFileSync(new URL("../fixtures/agent-log.json", import.meta.url), "utf8"));
const problems = cases
  .filter(({ entry, words }) => agentLogWords(entry) !== words)
  .map(({ entry, words }) => `${entry.id}: core says "${agentLogWords(entry)}", the file "${words}"`);

for (const kind of AGENT_LOG_KINDS) if (!cases.some(({ entry }) => entry.kind === kind)) problems.push(`No entry of kind ${kind}`);
const source = readFileSync(new URL("../src/domain.ts", import.meta.url), "utf8");
const union = source.slice(source.indexOf("export type ActionInput ="), source.indexOf(";\n\n", source.indexOf("export type ActionInput =")));
const kinds = [...union.matchAll(/kind: "([a-z_]+)"/g)].map(([, kind]) => kind);
if (kinds.length < 15) problems.push(`Found only ${kinds.length} kinds of action in src/domain.ts`);
for (const action of kinds) {
  for (const kind of ["acted", "proposed"]) {
    if (!cases.some(({ entry }) => entry.kind === kind && entry.words?.split(":")[0] === action)) problems.push(`No ${kind} entry for ${action}`);
  }
}

if (problems.length) {
  console.error(problems.join("\n"));
  process.exit(1);
}
console.log(`An agent's log is worded as fixtures/agent-log.json has it (${cases.length} entries).`);
