// Runs the github-script of close-issues.yml against a mocked GitHub API.
import { readFileSync } from "node:fs";

const workflow = readFileSync(new URL("../.github/workflows/close-issues.yml", import.meta.url), "utf8");
const lines = workflow.split("\n");
const start = lines.findIndex((line) => line.trim() === "script: |") + 1;
const indent = lines[start].match(/^ */)[0].length;
const rest = lines.slice(start);
const end = rest.findIndex((line) => line.trim() !== "" && !line.startsWith(" ".repeat(indent)));
const body = rest
  .slice(0, end === -1 ? undefined : end)
  .map((line) => line.slice(indent))
  .join("\n");
const AsyncFunction = (async () => {}).constructor;
const script = new AsyncFunction("github", "context", "core", body);

let failures = 0;
const check = (ok, name) => {
  console.log(`${ok ? "ok" : "FAIL"}: ${name}`);
  if (!ok) failures++;
};

const httpError = (status) => Object.assign(new Error(`HTTP ${status}`), { status });

async function run(prBody, issues) {
  const calls = [];
  const github = {
    rest: {
      issues: {
        get: async ({ issue_number }) => {
          const issue = issues[issue_number];
          if (issue instanceof Error) throw issue;
          return { data: issue };
        },
        update: async ({ issue_number }) => calls.push(`update #${issue_number}`),
        createComment: async ({ issue_number }) => calls.push(`comment #${issue_number}`),
      },
    },
  };
  const context = {
    repo: { owner: "owner", repo: "repo" },
    payload: { pull_request: { number: 99, body: prBody, base: { ref: "develop" } } },
  };
  let error;
  try {
    await script(github, context, { info: () => {} });
  } catch (e) {
    error = e;
  }
  return { calls, error };
}

let r = await run("Fixes #12", { 12: { state: "open" } });
check(!r.error && r.calls.join() === "update #12,comment #12", "open issue closed and commented");

r = await run("Closes #12", { 12: { state: "closed" } });
check(!r.error && r.calls.length === 0, "closed issue left alone");

r = await run("Renovate closes #353 once this is merged.", { 353: { state: "open", pull_request: {} } });
check(!r.error && r.calls.length === 0, "pull request number skipped in a public repository");

r = await run("Renovate closes #353 once this is merged. Fixes #12", { 353: httpError(403), 12: { state: "open" } });
check(!r.error && r.calls.join() === "update #12,comment #12", "pull request number skipped in a private repository");

r = await run("Fixes #12", { 12: httpError(500) });
check(r.error?.status === 500, "other API errors still fail the job");

r = await run("No keyword here", {});
check(!r.error && r.calls.length === 0, "body without closing keyword does nothing");

process.exit(failures === 0 ? 0 : 1);
