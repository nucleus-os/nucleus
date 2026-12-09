// Export the run's artifact store credentials to the job's later steps.
const fs = require("node:fs");

const token = process.env.ACTIONS_RUNTIME_TOKEN;
const service = process.env.ACTIONS_RESULTS_URL;
if (!token || !service) {
  console.log("::error::The runner gave this action no ACTIONS_RUNTIME_TOKEN or ACTIONS_RESULTS_URL");
  process.exit(1);
}
console.log(`::add-mask::${token}`);
fs.appendFileSync(process.env.GITHUB_ENV, `ACTIONS_RUNTIME_TOKEN=${token}\nACTIONS_RESULTS_URL=${service}\n`);
